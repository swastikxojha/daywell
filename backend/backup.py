from __future__ import annotations

import os
from datetime import datetime, timezone
from pathlib import Path
import sqlite3

from dotenv import load_dotenv

ROOT = Path(__file__).resolve().parent
load_dotenv(ROOT / ".env")
source = Path(os.getenv("DAYWELL_DB", str(ROOT / "daywell.db"))).expanduser()
destination_dir = ROOT / "backups"
destination_dir.mkdir(parents=True, exist_ok=True)
stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
destination = destination_dir / f"daywell-{stamp}.db"

with sqlite3.connect(f"file:{source.resolve()}?mode=ro", uri=True) as source_db:
    with sqlite3.connect(destination) as backup_db:
        source_db.backup(backup_db)

print(destination)
