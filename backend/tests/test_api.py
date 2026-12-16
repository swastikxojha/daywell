from __future__ import annotations

import asyncio

import httpx
import pytest

from app import main


class ApiTestClient:
    def request(self, method: str, path: str, **kwargs):
        async def send():
            transport = httpx.ASGITransport(app=main.app)
            async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
                return await client.request(method, path, **kwargs)
        return asyncio.run(send())

    def get(self, path: str, **kwargs): return self.request("GET", path, **kwargs)
    def post(self, path: str, **kwargs): return self.request("POST", path, **kwargs)
    def put(self, path: str, **kwargs): return self.request("PUT", path, **kwargs)
    def delete(self, path: str, **kwargs): return self.request("DELETE", path, **kwargs)


@pytest.fixture()
def client(tmp_path, monkeypatch):
    monkeypatch.setattr(main, "DB_PATH", tmp_path / "test.db")
    main.init_db()
    yield ApiTestClient()


def create_account(client: ApiTestClient, email: str):
    response = client.post("/auth/register", json={"email": email, "password": "correct horse battery"})
    assert response.status_code == 201, response.text
    code = response.json()["development_code"]
    verified = client.post("/auth/verify-email", json={"email": email, "code": code})
    assert verified.status_code == 200, verified.text
    return verified.json()["access_token"]


def test_health_and_authentication_required(client):
    assert client.get("/health").json() == {"status": "ok", "service": "daywell-api"}
    assert client.get("/items").status_code == 401


def test_verification_login_and_session_revocation(client):
    email = "sample@example.com"
    created = client.post("/auth/register", json={"email": email, "password": "correct horse battery"})
    assert created.status_code == 201
    assert client.post("/auth/login", json={"email": email, "password": "correct horse battery"}).status_code == 403
    verified = client.post("/auth/verify-email", json={"email": email, "code": created.json()["development_code"]})
    assert verified.status_code == 200
    token = verified.json()["access_token"]
    headers = {"Authorization": f"Bearer {token}"}
    assert client.get("/auth/me", headers=headers).json()["email"] == email
    assert client.post("/auth/logout", headers=headers).status_code == 204
    assert client.get("/auth/me", headers=headers).status_code == 401


def test_resend_verification_replaces_old_code_and_duplicate_signup_is_rejected(client):
    email = "resend@example.com"
    first = client.post("/auth/register", json={"email": email, "password": "correct horse battery"})
    assert first.status_code == 201
    assert client.post("/auth/register", json={"email": email, "password": "correct horse battery"}).status_code == 409
    resent = client.post("/auth/resend-verification", json={"email": email})
    assert resent.status_code == 200
    assert client.post("/auth/verify-email", json={"email": email, "code": first.json()["development_code"]}).status_code == 400
    assert client.post("/auth/verify-email", json={"email": email, "code": resent.json()["development_code"]}).status_code == 200


def test_login_throttle_and_bad_token(client):
    for _ in range(8):
        assert client.post("/auth/login", json={"email": "nobody@example.com", "password": "correct horse battery"}).status_code == 401
    assert client.post("/auth/login", json={"email": "nobody@example.com", "password": "correct horse battery"}).status_code == 429
    assert client.get("/auth/me", headers={"Authorization": "Bearer tampered.token"}).status_code == 401


def test_item_crud_is_user_scoped_and_conflicts_are_reported(client):
    first = create_account(client, "first@example.com")
    second = create_account(client, "second@example.com")
    h1, h2 = {"Authorization": f"Bearer {first}"}, {"Authorization": f"Bearer {second}"}
    item = {"id": "task-1", "kind": "task", "payload": {"title": "Read", "done": False}}
    created = client.put("/items/task-1", headers=h1, json=item)
    assert created.status_code == 200
    version = created.json()["updatedAt"]
    changed = {**item, "baseUpdatedAt": version, "payload": {"title": "Read chapter 2", "done": True}}
    updated = client.put("/items/task-1", headers=h1, json=changed)
    assert updated.status_code == 200
    stale = client.put("/items/task-1", headers=h1, json={**changed, "payload": {"title": "Old edit"}})
    assert stale.status_code == 409
    assert stale.json()["detail"]["current"]["payload"]["title"] == "Read chapter 2"
    assert client.get("/items", headers=h2).json()["items"] == []
    assert client.get("/items", headers=h1).json()["items"][0]["payload"]["done"] is True
    assert client.delete("/items/task-1", headers=h1).status_code == 204
    assert client.get("/items", headers=h1).json()["items"] == []


def test_password_reset_revokes_existing_sessions(client):
    email = "reset@example.com"
    token = create_account(client, email)
    requested = client.post("/auth/password-reset/request", json={"email": email})
    assert requested.status_code == 200
    reset = client.post("/auth/password-reset/confirm", json={"email": email, "code": requested.json()["development_code"], "new_password": "a different strong password"})
    assert reset.status_code == 200
    assert client.get("/auth/me", headers={"Authorization": f"Bearer {token}"}).status_code == 401
    assert client.post("/auth/login", json={"email": email, "password": "a different strong password"}).status_code == 200


def test_export_and_account_deletion(client):
    email = "delete@example.com"
    token = create_account(client, email)
    headers = {"Authorization": f"Bearer {token}"}
    client.put("/items/task", headers=headers, json={"id": "task", "kind": "task", "payload": {"title": "Export me"}})
    exported = client.get("/account/export", headers=headers)
    assert exported.status_code == 200
    assert exported.json()["items"][0]["payload"]["title"] == "Export me"
    assert client.request("DELETE", "/account", headers=headers, json={"password": "wrong password 123"}).status_code == 401
    assert client.request("DELETE", "/account", headers=headers, json={"password": "correct horse battery"}).status_code == 204
    assert client.get("/auth/me", headers=headers).status_code == 401


def test_missed_interval_and_multi_dependency_occurrences(client):
    token = create_account(client, "routine@example.com")
    headers = {"Authorization": f"Bearer {token}"}
    today = "2026-12-16"
    client.put("/items/wash-a", headers=headers, json={"id": "wash-a", "kind": "routine", "payload": {"title": "Wash A", "scheduleMode": "interval", "startDate": today, "intervalDays": 2, "dependencyIds": [], "history": ["2026-12-10:done"]}})
    client.put("/items/wash-b", headers=headers, json={"id": "wash-b", "kind": "routine", "payload": {"title": "Wash B", "scheduleMode": "interval", "startDate": today, "intervalDays": 2, "dependencyIds": [], "history": ["2026-12-12:done"]}})
    client.put("/items/oil", headers=headers, json={"id": "oil", "kind": "routine", "payload": {"title": "Oil hair", "scheduleMode": "dependency", "afterCount": 2, "dependencyIds": ["wash-a", "wash-b"], "history": []}})
    client.put("/items/mask", headers=headers, json={"id": "mask", "kind": "routine", "payload": {"title": "Hair mask", "scheduleMode": "dependency", "afterCount": 1, "dependencyIds": ["oil"], "history": []}})
    client.put("/items/interval", headers=headers, json={"id": "interval", "kind": "routine", "payload": {"title": "Stretch", "scheduleMode": "interval", "startDate": "2026-12-10", "intervalDays": 2, "history": []}})
    result = client.get(f"/items?today={today}", headers=headers)
    assert set(result.json()["newlyMissed"]) == {"oil", "interval"}
    assert result.json()["pendingPrompts"] == ["oil"]
    rows = {item["id"]: item for item in result.json()["items"]}
    assert "2026-12-12:missed" in rows["oil"]["payload"]["history"]
    assert "2026-12-14:missed" in rows["interval"]["payload"]["history"]
    repeated = client.get(f"/items?today={today}", headers=headers)
    assert repeated.json()["newlyMissed"] == []
    assert repeated.json()["pendingPrompts"] == ["oil"]
    oil_prompt = client.post("/routines/oil/resolve-missed", headers=headers, json={"choice": "pause"})
    assert oil_prompt.status_code == 200
    assert oil_prompt.json()["affected"][0]["id"] == "mask"
    assert oil_prompt.json()["affected"][0]["payload"]["paused"] is True
    after_choice = client.get(f"/items?today={today}", headers=headers).json()
    assert after_choice["pendingPrompts"] == []


def test_routine_cycle_and_dependent_deletion_are_rejected(client):
    token = create_account(client, "cycle@example.com")
    headers = {"Authorization": f"Bearer {token}"}
    first_payload = {"title": "First", "scheduleMode": "interval", "startDate": "2026-12-16", "intervalDays": 2, "dependencyIds": [], "history": []}
    first = client.put("/items/first", headers=headers, json={"id": "first", "kind": "routine", "payload": first_payload}).json()
    second_payload = {"title": "Second", "scheduleMode": "dependency", "afterCount": 1, "dependencyIds": ["first"], "history": []}
    second = client.put("/items/second", headers=headers, json={"id": "second", "kind": "routine", "payload": second_payload})
    assert second.status_code == 200
    cycle_payload = {"title": "First", "scheduleMode": "dependency", "afterCount": 1, "dependencyIds": ["second"], "history": []}
    cycle = client.put("/items/first", headers=headers, json={"id": "first", "kind": "routine", "payload": cycle_payload, "baseUpdatedAt": first["updatedAt"]})
    assert cycle.status_code == 422
    type_change = client.put("/items/first", headers=headers, json={"id": "first", "kind": "task", "payload": {"title": "First"}, "baseUpdatedAt": first["updatedAt"]})
    assert type_change.status_code == 409
    delete = client.delete(f"/items/first?baseUpdatedAt={first['updatedAt']}", headers=headers)
    assert delete.status_code == 409
    assert delete.json()["detail"]["dependents"] == ["Second"]


def test_manual_missed_occurrence_creates_a_resolvable_prompt(client):
    token = create_account(client, "manual-missed@example.com")
    headers = {"Authorization": f"Bearer {token}"}
    source = client.put("/items/source", headers=headers, json={"id": "source", "kind": "routine", "payload": {"title": "Wash", "scheduleMode": "interval", "intervalDays": 2, "startDate": "2026-12-16", "history": []}}).json()
    client.put("/items/child", headers=headers, json={"id": "child", "kind": "routine", "payload": {"title": "Oil", "scheduleMode": "dependency", "afterCount": 1, "dependencyIds": ["source"], "history": []}})
    update = client.put("/items/source", headers=headers, json={"id": "source", "kind": "routine", "baseUpdatedAt": source["updatedAt"], "payload": {"title": "Wash", "scheduleMode": "interval", "intervalDays": 2, "startDate": "2026-12-16", "history": ["2026-12-16:missed"]}})
    assert update.status_code == 200
    assert client.get("/items?today=2026-12-16", headers=headers).json()["pendingPrompts"] == ["source"]
    assert client.post("/routines/source/resolve-missed", headers=headers, json={"choice": "pause"}).json()["affected"][0]["payload"]["paused"] is True


def test_invalid_verification_code_and_item_kind_are_rejected(client):
    response = client.post("/auth/register", json={"email": "bad@example.com", "password": "correct horse battery"})
    assert client.post("/auth/verify-email", json={"email": "bad@example.com", "code": "000000"}).status_code == 400
    assert response.status_code == 201
    token = create_account(client, "another@example.com")
    bad_item = client.put("/items/nope", headers={"Authorization": f"Bearer {token}"}, json={"id": "nope", "kind": "bad", "payload": {}})
    assert bad_item.status_code == 422
    oversized = client.put("/items/huge", headers={"Authorization": f"Bearer {token}"}, json={"id": "huge", "kind": "task", "payload": {"note": "x" * 260_000}})
    assert oversized.status_code == 422
    too_large = client.post("/auth/password-reset/request", content=b"x" * 1_050_000, headers={"Content-Type": "application/json"})
    assert too_large.status_code == 413
