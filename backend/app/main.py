from __future__ import annotations

import base64
import binascii
import hashlib
import hmac
import json
import os
import secrets
import smtplib
import sqlite3
import time
from contextlib import asynccontextmanager, contextmanager
from datetime import date, timedelta
from email.message import EmailMessage
from pathlib import Path
from typing import Any

from dotenv import load_dotenv
from fastapi import Depends, FastAPI, Header, HTTPException, Query, Request, Response
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, EmailStr, Field, field_validator

APP_DIR = Path(__file__).resolve().parent.parent
load_dotenv(APP_DIR / ".env")
DB_PATH = Path(os.getenv("DAYWELL_DB", str(APP_DIR / "daywell.db"))).expanduser()
SECRET = os.getenv("DAYWELL_SECRET", "")
ENVIRONMENT = os.getenv("APP_ENV", "development").lower()
if len(SECRET) < 32:
    raise RuntimeError("Set DAYWELL_SECRET to a random value with at least 32 characters in backend/.env")

@asynccontextmanager
async def lifespan(_: FastAPI):
    init_db()
    yield


app = FastAPI(title="Daywell API", version="0.2.0", lifespan=lifespan)
allowed_origins = [x.strip() for x in os.getenv("DAYWELL_CORS_ORIGINS", "").split(",") if x.strip()]
app.add_middleware(
    CORSMiddleware,
    allow_origin_regex=r"https?://(localhost|127\.0\.0\.1|10\.0\.2\.2)(:\d+)?",
    allow_origins=allowed_origins,
    allow_credentials=True,
    allow_methods=["GET", "POST", "PUT", "DELETE", "OPTIONS"],
    allow_headers=["Authorization", "Content-Type"],
)


@app.middleware("http")
async def limit_request_size(request: Request, call_next):
    try:
        length = int(request.headers.get("content-length", "0"))
    except ValueError:
        return JSONResponse({"detail": "Invalid content length"}, status_code=400)
    if length > 1_048_576:
        return JSONResponse({"detail": "Request body is too large"}, status_code=413)
    return await call_next(request)


@contextmanager
def db():
    DB_PATH.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(DB_PATH, timeout=15)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys=ON")
    conn.execute("PRAGMA journal_mode=WAL")
    try:
        yield conn
        conn.commit()
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()


def init_db() -> None:
    with db() as con:
        con.executescript("""
        CREATE TABLE IF NOT EXISTS users (
            id TEXT PRIMARY KEY,
            email TEXT NOT NULL UNIQUE COLLATE NOCASE,
            password_hash TEXT NOT NULL,
            email_verified INTEGER NOT NULL DEFAULT 1,
            created_at INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS planner_items (
            id TEXT NOT NULL,
            user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
            kind TEXT NOT NULL CHECK(kind IN ('task','routine','alarm','event','preferences')),
            payload TEXT NOT NULL,
            updated_at INTEGER NOT NULL,
            PRIMARY KEY(user_id, id)
        );
        CREATE INDEX IF NOT EXISTS planner_items_user_kind ON planner_items(user_id, kind);
        CREATE TABLE IF NOT EXISTS sessions (
            id TEXT PRIMARY KEY,
            user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
            expires_at INTEGER NOT NULL,
            revoked_at INTEGER
        );
        CREATE INDEX IF NOT EXISTS sessions_user_idx ON sessions(user_id);
        CREATE TABLE IF NOT EXISTS auth_tokens (
            id TEXT PRIMARY KEY,
            user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
            purpose TEXT NOT NULL CHECK(purpose IN ('verify','reset')),
            token_hash TEXT NOT NULL,
            expires_at INTEGER NOT NULL,
            used_at INTEGER
        );
        CREATE INDEX IF NOT EXISTS auth_tokens_lookup ON auth_tokens(purpose, token_hash, expires_at);
        CREATE TABLE IF NOT EXISTS auth_throttles (
            bucket TEXT PRIMARY KEY,
            window_started INTEGER NOT NULL,
            attempts INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS pending_dependency_prompts (
            user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
            routine_id TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            PRIMARY KEY(user_id,routine_id)
        );
        """)
        # Migrate existing local development databases without invalidating their accounts.
        columns = {row["name"] for row in con.execute("PRAGMA table_info(users)")}
        if "email_verified" not in columns:
            con.execute("ALTER TABLE users ADD COLUMN email_verified INTEGER NOT NULL DEFAULT 1")


class Credentials(BaseModel):
    email: EmailStr
    password: str = Field(min_length=10, max_length=256)


class EmailAddress(BaseModel):
    email: EmailStr


class VerifyCode(BaseModel):
    email: EmailStr
    code: str = Field(pattern=r"^\d{6}$")


class ResetPassword(VerifyCode):
    new_password: str = Field(min_length=10, max_length=256)


class DeleteAccount(BaseModel):
    password: str = Field(min_length=10, max_length=256)


class MissedRoutineChoice(BaseModel):
    choice: str = Field(pattern="^(keep|pause)$")


class PlannerItem(BaseModel):
    id: str = Field(min_length=1, max_length=120)
    kind: str = Field(pattern="^(task|routine|alarm|event|preferences)$")
    payload: dict[str, Any]
    baseUpdatedAt: int | None = None

    @field_validator("payload")
    @classmethod
    def payload_size(cls, value: dict[str, Any]) -> dict[str, Any]:
        if len(json.dumps(value, ensure_ascii=False)) > 256_000:
            raise ValueError("Planner items must be smaller than 256 KB")
        return value


class Session(BaseModel):
    user_id: str
    session_id: str


def password_hash(password: str, salt: bytes | None = None) -> str:
    salt = salt or secrets.token_bytes(16)
    key = hashlib.pbkdf2_hmac("sha256", password.encode(), salt, 310_000)
    return base64.urlsafe_b64encode(salt + key).decode()


def password_matches(password: str, encoded: str) -> bool:
    try:
        raw = base64.urlsafe_b64decode(encoded.encode())
        if len(raw) != 48:
            return False
        actual = hashlib.pbkdf2_hmac("sha256", password.encode(), raw[:16], 310_000)
        return hmac.compare_digest(raw[16:], actual)
    except (ValueError, TypeError):
        return False


DUMMY_PASSWORD_HASH = password_hash("not-a-valid-user-password", b"\0" * 16)


def _encoded(value: bytes) -> str:
    return base64.urlsafe_b64encode(value).decode().rstrip("=")


def token_for(user_id: str, session_id: str, expires_at: int) -> str:
    body = _encoded(json.dumps({"sub": user_id, "sid": session_id, "exp": expires_at}, separators=(",", ":")).encode())
    signature = _encoded(hmac.new(SECRET.encode(), body.encode(), hashlib.sha256).digest())
    return f"{body}.{signature}"


def _parse_token(authorization: str | None) -> Session:
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(401, "Sign in to continue")
    try:
        body, signature = authorization[7:].split(".", 1)
        expected = _encoded(hmac.new(SECRET.encode(), body.encode(), hashlib.sha256).digest())
        if not hmac.compare_digest(signature, expected):
            raise ValueError("bad signature")
        claims = json.loads(base64.urlsafe_b64decode(body + "=" * (-len(body) % 4)))
        if int(claims["exp"]) < int(time.time()):
            raise ValueError("expired")
        return Session(user_id=str(claims["sub"]), session_id=str(claims["sid"]))
    except (ValueError, KeyError, TypeError, json.JSONDecodeError, binascii.Error):
        raise HTTPException(401, "Your session expired. Sign in again.")


def current_session(authorization: str | None = Header(default=None)) -> Session:
    session = _parse_token(authorization)
    now = int(time.time())
    with db() as con:
        con.execute("DELETE FROM auth_throttles WHERE window_started<?", (now - 86400,))
        active = con.execute("SELECT 1 FROM sessions WHERE id=? AND user_id=? AND expires_at>? AND revoked_at IS NULL", (session.session_id, session.user_id, now)).fetchone()
    if not active:
        raise HTTPException(401, "This session is no longer active. Sign in again.")
    return session


def auth_result(user_id: str, email: str) -> dict[str, str]:
    session_id = secrets.token_urlsafe(24)
    expires = int(time.time()) + 60 * 60 * 24 * 30
    with db() as con:
        con.execute("DELETE FROM sessions WHERE expires_at<? OR revoked_at<?", (int(time.time()) - 86400, int(time.time()) - 86400))
        con.execute("INSERT INTO sessions(id,user_id,expires_at) VALUES(?,?,?)", (session_id, user_id, expires))
    return {"access_token": token_for(user_id, session_id, expires), "token_type": "bearer", "email": email}


def rate_limit(request: Request, action: str, identity: str, limit: int = 8, window_seconds: int = 900) -> None:
    client_ip = request.client.host if request.client else "unknown"
    bucket = hashlib.sha256(f"{action}:{client_ip}:{identity.lower()}".encode()).hexdigest()
    now = int(time.time())
    with db() as con:
        row = con.execute("SELECT window_started,attempts FROM auth_throttles WHERE bucket=?", (bucket,)).fetchone()
        if row and now - row["window_started"] < window_seconds and row["attempts"] >= limit:
            raise HTTPException(429, "Too many attempts. Wait a little and try again.")
        if not row or now - row["window_started"] >= window_seconds:
            con.execute("INSERT INTO auth_throttles(bucket,window_started,attempts) VALUES(?,?,1) ON CONFLICT(bucket) DO UPDATE SET window_started=excluded.window_started,attempts=1", (bucket, now))
        else:
            con.execute("UPDATE auth_throttles SET attempts=attempts+1 WHERE bucket=?", (bucket,))


def _send_email(to: str, subject: str, body: str) -> bool:
    host = os.getenv("SMTP_HOST")
    if not host:
        return False
    message = EmailMessage()
    message["Subject"] = subject
    message["From"] = os.getenv("SMTP_FROM", os.getenv("SMTP_USER", "daywell@localhost"))
    message["To"] = to
    message.set_content(body)
    with smtplib.SMTP(host, int(os.getenv("SMTP_PORT", "587")), timeout=15) as server:
        if os.getenv("SMTP_STARTTLS", "true").lower() == "true":
            server.starttls()
        username = os.getenv("SMTP_USER")
        if username:
            server.login(username, os.getenv("SMTP_PASSWORD", ""))
        server.send_message(message)
    return True


def issue_code(user_id: str, email: str, purpose: str) -> str:
    code = f"{secrets.randbelow(1_000_000):06d}"
    expires = int(time.time()) + (20 * 60 if purpose == "verify" else 30 * 60)
    digest = hashlib.sha256(f"{purpose}:{code}".encode()).hexdigest()
    with db() as con:
        con.execute("DELETE FROM auth_tokens WHERE expires_at<? OR used_at IS NOT NULL", (int(time.time()),))
        con.execute("DELETE FROM auth_tokens WHERE user_id=? AND purpose=? AND used_at IS NULL", (user_id, purpose))
        con.execute("INSERT INTO auth_tokens(id,user_id,purpose,token_hash,expires_at) VALUES(?,?,?,?,?)", (secrets.token_urlsafe(18), user_id, purpose, digest, expires))
    verb = "verify your email" if purpose == "verify" else "reset your password"
    validity = "20 minutes" if purpose == "verify" else "30 minutes"
    try:
        delivered = _send_email(email, f"Daywell {verb}", f"Your Daywell code is {code}. It expires in {validity}. If you did not request this, ignore this message.")
    except (OSError, smtplib.SMTPException) as exc:
        raise HTTPException(503, "Email delivery is temporarily unavailable. Try again later.") from exc
    if not delivered and ENVIRONMENT == "production":
        raise HTTPException(503, "Email delivery is not configured")
    return code if not delivered else ""


def consume_code(email: str, code: str, purpose: str) -> sqlite3.Row:
    digest = hashlib.sha256(f"{purpose}:{code}".encode()).hexdigest()
    now = int(time.time())
    with db() as con:
        row = con.execute("""SELECT t.id,t.user_id,u.email FROM auth_tokens t JOIN users u ON u.id=t.user_id
            WHERE u.email=? AND t.purpose=? AND t.token_hash=? AND t.used_at IS NULL AND t.expires_at>?""", (email.lower(), purpose, digest, now)).fetchone()
        if not row:
            raise HTTPException(400, "That code is invalid or expired")
        con.execute("UPDATE auth_tokens SET used_at=? WHERE id=?", (now, row["id"]))
    return row


@app.get("/health")
def health() -> dict[str, str]:
    try:
        with db() as con:
            con.execute("SELECT 1").fetchone()
        return {"status": "ok", "service": "daywell-api"}
    except sqlite3.Error as exc:
        raise HTTPException(503, "Database unavailable") from exc


@app.post("/auth/register", status_code=201)
def register(data: Credentials, request: Request) -> dict[str, Any]:
    email = str(data.email).strip().lower()
    rate_limit(request, "register", email, limit=4, window_seconds=3600)
    user_id = secrets.token_urlsafe(18)
    try:
        with db() as con:
            con.execute("INSERT INTO users(id,email,password_hash,email_verified,created_at) VALUES(?,?,?,?,?)", (user_id, email, password_hash(data.password), 0, int(time.time())))
    except sqlite3.IntegrityError:
        raise HTTPException(409, "An account with that email already exists")
    code = issue_code(user_id, email, "verify")
    result: dict[str, Any] = {"message": "Check your email for a verification code", "email": email}
    if code:
        result["development_code"] = code
    return result


@app.post("/auth/verify-email")
def verify_email(data: VerifyCode, request: Request) -> dict[str, str]:
    email = str(data.email).strip().lower()
    rate_limit(request, "verify", email, limit=8)
    token = consume_code(email, data.code, "verify")
    with db() as con:
        con.execute("UPDATE users SET email_verified=1 WHERE id=?", (token["user_id"],))
    return auth_result(token["user_id"], email)


@app.post("/auth/resend-verification")
def resend_verification(data: EmailAddress, request: Request) -> dict[str, Any]:
    email = str(data.email).strip().lower()
    rate_limit(request, "resend", email, limit=5, window_seconds=3600)
    with db() as con:
        user = con.execute("SELECT id,email_verified FROM users WHERE email=?", (email,)).fetchone()
    response: dict[str, Any] = {"message": "If the account needs verification, a code has been sent"}
    if user and not user["email_verified"]:
        code = issue_code(user["id"], email, "verify")
        if code:
            response["development_code"] = code
    return response


@app.post("/auth/login")
def login(data: Credentials, request: Request) -> dict[str, str]:
    email = str(data.email).strip().lower()
    rate_limit(request, "login", email, limit=8)
    with db() as con:
        user = con.execute("SELECT id,email,password_hash,email_verified FROM users WHERE email=?", (email,)).fetchone()
    valid_password = password_matches(data.password, user["password_hash"] if user else DUMMY_PASSWORD_HASH)
    if not user or not valid_password:
        raise HTTPException(401, "Email or password is incorrect")
    if not user["email_verified"]:
        raise HTTPException(403, "Verify your email before signing in")
    return auth_result(user["id"], user["email"])


@app.post("/auth/password-reset/request")
def request_password_reset(data: EmailAddress, request: Request) -> dict[str, Any]:
    email = str(data.email).strip().lower()
    rate_limit(request, "reset", email, limit=5, window_seconds=3600)
    with db() as con:
        user = con.execute("SELECT id FROM users WHERE email=? AND email_verified=1", (email,)).fetchone()
    result: dict[str, Any] = {"message": "If an account exists, a reset code has been sent"}
    if user:
        code = issue_code(user["id"], email, "reset")
        if code:
            result["development_code"] = code
    return result


@app.post("/auth/password-reset/confirm")
def confirm_password_reset(data: ResetPassword, request: Request) -> dict[str, str]:
    email = str(data.email).strip().lower()
    rate_limit(request, "reset_confirm", email, limit=8)
    token = consume_code(email, data.code, "reset")
    with db() as con:
        con.execute("UPDATE users SET password_hash=? WHERE id=?", (password_hash(data.new_password), token["user_id"]))
        con.execute("UPDATE sessions SET revoked_at=? WHERE user_id=? AND revoked_at IS NULL", (int(time.time()), token["user_id"]))
    return {"message": "Password updated. Sign in with your new password."}


@app.post("/auth/logout", status_code=204)
def logout(session: Session = Depends(current_session)) -> Response:
    with db() as con:
        con.execute("UPDATE sessions SET revoked_at=? WHERE id=? AND user_id=?", (int(time.time()), session.session_id, session.user_id))
    return Response(status_code=204)


@app.get("/auth/me")
def me(session: Session = Depends(current_session)) -> dict[str, str]:
    with db() as con:
        user = con.execute("SELECT email FROM users WHERE id=?", (session.user_id,)).fetchone()
    if not user:
        raise HTTPException(401, "Account no longer exists")
    return {"id": session.user_id, "email": user["email"]}


def _mark_overdue_routines(user_id: str, today: date) -> list[str]:
    newly_missed: list[str] = []
    with db() as con:
        rows = con.execute("SELECT id,payload FROM planner_items WHERE user_id=? AND kind='routine'", (user_id,)).fetchall()
        routines = {row["id"]: json.loads(row["payload"]) for row in rows}
        for routine_id, payload in routines.items():
            if payload.get("paused") is True:
                continue
            history = list(payload.get("history", []))
            recorded_days = {entry.split(":", 1)[0] for entry in history if ":" in entry}
            due_days: set[date] = set()
            try:
                if payload.get("scheduleMode", "interval") == "dependency":
                    sources = set(payload.get("dependencyIds", []))
                    completions: list[date] = []
                    for source_id in sources:
                        source = routines.get(source_id)
                        if source:
                            completions.extend(date.fromisoformat(entry.split(":", 1)[0]) for entry in source.get("history", []) if entry.endswith(":done"))
                    completions.sort()
                    count = max(1, int(payload.get("afterCount", 1)))
                    due_days = {completions[index - 1] for index in range(count, len(completions) + 1, count)}
                else:
                    start = date.fromisoformat(payload.get("startDate", payload.get("date", today.isoformat())))
                    interval = max(1, int(payload.get("intervalDays", 3)))
                    first = start
                    cutoff = today - timedelta(days=366)
                    if first < cutoff:
                        first = cutoff + timedelta(days=((start - cutoff).days % interval))
                    current = first
                    while current < today:
                        if (current - start).days % interval == 0:
                            due_days.add(current)
                        current += timedelta(days=1)
            except (ValueError, TypeError):
                continue
            changed = False
            for due_day in sorted(due_days):
                day_key = due_day.isoformat()
                if due_day < today and day_key not in recorded_days:
                    history.append(f"{day_key}:missed")
                    recorded_days.add(day_key)
                    newly_missed.append(routine_id)
                    changed = True
            if changed:
                payload["history"] = history
                con.execute("UPDATE planner_items SET payload=?,updated_at=? WHERE user_id=? AND id=?", (json.dumps(payload, separators=(",", ":"), ensure_ascii=False), int(time.time() * 1000), user_id, routine_id))
                has_dependents = any(routine_id in candidate.get("dependencyIds", []) for key, candidate in routines.items() if key != routine_id)
                if has_dependents:
                    con.execute("INSERT OR IGNORE INTO pending_dependency_prompts(user_id,routine_id,created_at) VALUES(?,?,?)", (user_id, routine_id, int(time.time())))
    return newly_missed


@app.get("/items")
def list_items(session: Session = Depends(current_session), today: date = Query(default_factory=date.today)) -> dict[str, Any]:
    newly_missed = _mark_overdue_routines(session.user_id, today)
    with db() as con:
        rows = con.execute("SELECT id,kind,payload,updated_at FROM planner_items WHERE user_id=? ORDER BY updated_at DESC", (session.user_id,)).fetchall()
        prompts = con.execute("SELECT routine_id FROM pending_dependency_prompts WHERE user_id=? ORDER BY created_at", (session.user_id,)).fetchall()
    return {"items": [{"id": r["id"], "kind": r["kind"], "payload": json.loads(r["payload"]), "updatedAt": r["updated_at"]} for r in rows], "pendingPrompts": [row["routine_id"] for row in prompts], "newlyMissed": list(dict.fromkeys(newly_missed))}


@app.post("/items", status_code=201)
def create_item(item: PlannerItem, session: Session = Depends(current_session)) -> dict[str, Any]:
    return save_item(item, session.user_id)


@app.put("/items/{item_id}")
def update_item(item_id: str, item: PlannerItem, session: Session = Depends(current_session)) -> dict[str, Any]:
    if item_id != item.id:
        raise HTTPException(400, "Item id in URL does not match request")
    return save_item(item, session.user_id)


def save_item(item: PlannerItem, user_id: str) -> dict[str, Any]:
    now = int(time.time() * 1000)
    payload = json.dumps(item.payload, separators=(",", ":"), ensure_ascii=False)
    with db() as con:
        con.execute("BEGIN IMMEDIATE")
        existing = con.execute("SELECT kind,payload,updated_at FROM planner_items WHERE user_id=? AND id=?", (user_id, item.id)).fetchone()
        if existing and item.baseUpdatedAt is not None and existing["updated_at"] != item.baseUpdatedAt:
            current = con.execute("SELECT id,kind,payload,updated_at FROM planner_items WHERE user_id=? AND id=?", (user_id, item.id)).fetchone()
            raise HTTPException(409, {"message": "This item changed on another device", "current": {"id": current["id"], "kind": current["kind"], "payload": json.loads(current["payload"]), "updatedAt": current["updated_at"]}})
        if existing and item.baseUpdatedAt is None:
            raise HTTPException(409, "Refresh this item before editing it")
        if existing and existing["kind"] == "routine" and item.kind != "routine":
            dependent_rows = con.execute("SELECT payload FROM planner_items WHERE user_id=? AND kind='routine' AND id<>?", (user_id, item.id)).fetchall()
            if any(item.id in json.loads(row["payload"]).get("dependencyIds", []) for row in dependent_rows):
                raise HTTPException(409, "Other routines depend on this one")
        if item.kind == "routine":
            _validate_routine_dependencies(con, user_id, item)
        updated_at = max(now, existing["updated_at"] + 1 if existing else now)
        con.execute("""INSERT INTO planner_items(id,user_id,kind,payload,updated_at) VALUES(?,?,?,?,?)
            ON CONFLICT(user_id,id) DO UPDATE SET kind=excluded.kind,payload=excluded.payload,updated_at=excluded.updated_at""", (item.id, user_id, item.kind, payload, updated_at))
        if item.kind == "routine":
            old_history = set(json.loads(existing["payload"]).get("history", [])) if existing and existing["kind"] == "routine" else set()
            new_missed = [entry for entry in item.payload.get("history", []) if entry.endswith(":missed") and entry not in old_history]
            if new_missed:
                dependent_rows = con.execute("SELECT payload FROM planner_items WHERE user_id=? AND kind='routine' AND id<>?", (user_id, item.id)).fetchall()
                if any(item.id in json.loads(row["payload"]).get("dependencyIds", []) for row in dependent_rows):
                    con.execute("INSERT OR IGNORE INTO pending_dependency_prompts(user_id,routine_id,created_at) VALUES(?,?,?)", (user_id, item.id, int(time.time())))
    return {"id": item.id, "kind": item.kind, "payload": item.payload, "updatedAt": updated_at}


@app.post("/routines/{routine_id}/resolve-missed")
def resolve_missed_routine(routine_id: str, data: MissedRoutineChoice, session: Session = Depends(current_session)) -> dict[str, Any]:
    with db() as con:
        dependent_rows = con.execute("SELECT id,payload,updated_at FROM planner_items WHERE user_id=? AND kind='routine' AND id<>?", (session.user_id, routine_id)).fetchall()
        affected = []
        for row in dependent_rows:
            payload = json.loads(row["payload"])
            if routine_id not in payload.get("dependencyIds", []):
                continue
            if data.choice == "pause":
                payload["paused"] = True
                updated_at = max(int(time.time() * 1000), row["updated_at"] + 1)
                con.execute("UPDATE planner_items SET payload=?,updated_at=? WHERE user_id=? AND id=?", (json.dumps(payload, separators=(",", ":"), ensure_ascii=False), updated_at, session.user_id, row["id"]))
            else:
                updated_at = row["updated_at"]
            affected.append({"id": row["id"], "payload": payload, "updatedAt": updated_at})
        con.execute("DELETE FROM pending_dependency_prompts WHERE user_id=? AND routine_id=?", (session.user_id, routine_id))
    return {"resolved": data.choice, "affected": affected}


def _validate_routine_dependencies(con: sqlite3.Connection, user_id: str, item: PlannerItem) -> None:
    payload = item.payload
    mode = payload.get("scheduleMode", "interval")
    if mode not in {"interval", "dependency"}:
        raise HTTPException(422, "Unknown routine schedule rule")
    field = "intervalDays" if mode == "interval" else "afterCount"
    try:
        count = int(payload.get(field, 3 if field == "intervalDays" else 1))
    except (TypeError, ValueError):
        count = 0
    if count < 1 or count > 365:
        raise HTTPException(422, f"{field} must be between 1 and 365")
    dependencies = payload.get("dependencyIds", [])
    if not isinstance(dependencies, list) or any(not isinstance(value, str) for value in dependencies):
        raise HTTPException(422, "Routine dependencies must be a list of routine ids")
    if len(set(dependencies)) != len(dependencies):
        raise HTTPException(422, "A routine cannot list the same dependency more than once")
    if mode == "dependency" and not dependencies:
        raise HTTPException(422, "Choose at least one linked routine")
    if item.id in dependencies:
        raise HTTPException(422, "A routine cannot depend on itself")
    rows = con.execute("SELECT id,payload FROM planner_items WHERE user_id=? AND kind='routine'", (user_id,)).fetchall()
    graph = {}
    for row in rows:
        source = json.loads(row["payload"])
        graph[row["id"]] = list(source.get("dependencyIds", [])) if source.get("scheduleMode") == "dependency" else []
    graph[item.id] = dependencies if mode == "dependency" else []
    missing = [dependency for dependency in dependencies if dependency not in graph]
    if missing:
        raise HTTPException(422, "Every linked routine must exist on this account")
    visiting: set[str] = set()
    visited: set[str] = set()

    def visit(routine_id: str) -> None:
        if routine_id in visiting:
            raise HTTPException(422, "Routine dependencies cannot contain a cycle")
        if routine_id in visited:
            return
        visiting.add(routine_id)
        for dependency in graph.get(routine_id, []):
            visit(dependency)
        visiting.remove(routine_id)
        visited.add(routine_id)

    for routine_id in graph:
        visit(routine_id)


@app.delete("/items/{item_id}", status_code=204)
def delete_item(item_id: str, session: Session = Depends(current_session), baseUpdatedAt: int | None = Query(default=None)) -> Response:
    with db() as con:
        con.execute("BEGIN IMMEDIATE")
        current = con.execute("SELECT id,kind,payload,updated_at FROM planner_items WHERE user_id=? AND id=?", (session.user_id, item_id)).fetchone()
        if current and baseUpdatedAt is not None and current["updated_at"] != baseUpdatedAt:
            raise HTTPException(409, {"message": "This item changed on another device", "current": {"id": current["id"], "kind": current["kind"], "payload": json.loads(current["payload"]), "updatedAt": current["updated_at"]}})
        if current and current["kind"] == "routine":
            dependent_rows = con.execute("SELECT id,payload FROM planner_items WHERE user_id=? AND kind='routine' AND id<>?", (session.user_id, item_id)).fetchall()
            dependent_names = [json.loads(row["payload"]).get("title", "Routine") for row in dependent_rows if item_id in json.loads(row["payload"]).get("dependencyIds", [])]
            if dependent_names:
                raise HTTPException(409, {"message": "Other routines depend on this one", "dependents": dependent_names})
        con.execute("DELETE FROM planner_items WHERE user_id=? AND id=?", (session.user_id, item_id))
    return Response(status_code=204)


@app.get("/account/export")
def export_account(session: Session = Depends(current_session)) -> dict[str, Any]:
    with db() as con:
        user = con.execute("SELECT email,created_at FROM users WHERE id=?", (session.user_id,)).fetchone()
        rows = con.execute("SELECT id,kind,payload,updated_at FROM planner_items WHERE user_id=? ORDER BY updated_at", (session.user_id,)).fetchall()
    return {"account": {"email": user["email"], "createdAt": user["created_at"]}, "items": [{"id": r["id"], "kind": r["kind"], "payload": json.loads(r["payload"]), "updatedAt": r["updated_at"]} for r in rows]}


@app.delete("/account", status_code=204)
def delete_account(data: DeleteAccount, session: Session = Depends(current_session)) -> Response:
    with db() as con:
        user = con.execute("SELECT password_hash FROM users WHERE id=?", (session.user_id,)).fetchone()
        if not user or not password_matches(data.password, user["password_hash"]):
            raise HTTPException(401, "Password is incorrect")
        con.execute("DELETE FROM users WHERE id=?", (session.user_id,))
    return Response(status_code=204)


WEB_DIR_VALUE = os.getenv("DAYWELL_WEB_DIR")
if WEB_DIR_VALUE and Path(WEB_DIR_VALUE).is_dir():
    app.mount("/", StaticFiles(directory=WEB_DIR_VALUE, html=True), name="web")
