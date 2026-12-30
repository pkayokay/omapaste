#!/usr/bin/env python3
# SQLite history for the Quattro omapaste plugin (list / save / migrate).
# One-command install safe: stdlib only (no pip).

from __future__ import annotations

import json
import os
import sqlite3
import sys
import time

SCHEMA = """
CREATE TABLE IF NOT EXISTS clips (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  type TEXT NOT NULL,
  hash TEXT NOT NULL,
  text TEXT,
  path TEXT,
  mime TEXT,
  kind TEXT,
  keep TEXT,
  keep_until REAL,
  ts REAL NOT NULL,
  board TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS idx_clips_ts ON clips(ts DESC);
"""


def default_db_path() -> str:
  state = os.environ.get("XDG_STATE_HOME") or os.path.join(
    os.path.expanduser("~"), ".local", "state"
  )
  return os.path.join(state, "omapaste", "history.sqlite")


def stamp_path(db: str) -> str:
  return db + ".stamp"


def picker_guard_path(db: str) -> str:
  return os.path.join(os.path.dirname(os.path.abspath(db)), "qml-picker-image")


def managed_image_dir(db: str) -> str:
  return os.path.realpath(
    os.path.join(os.path.dirname(os.path.abspath(db)), "qml-images")
  )


def is_managed_image(path: str, img_dir: str) -> bool:
  p = str(path or "")
  if not p or ".." in p:
    return False
  try:
    real = os.path.realpath(p)
  except OSError:
    return False
  return real.startswith(img_dir + os.sep)


def read_picker_guard(db: str) -> str:
  try:
    with open(picker_guard_path(db), encoding="utf-8") as f:
      return f.read().strip()
  except OSError:
    return ""


def referenced_image_paths(conn: sqlite3.Connection) -> set[str]:
  rows = conn.execute(
    "SELECT DISTINCT path FROM clips WHERE type = 'image' AND path IS NOT NULL AND path != ''"
  ).fetchall()
  return {str(r[0]) for r in rows}


def unlink_orphaned_images(
  db: str, candidates: set[str], still_referenced: set[str]
) -> None:
  if not candidates:
    return
  guard = read_picker_guard(db)
  img_dir = managed_image_dir(db)
  for path in candidates:
    if path in still_referenced or (guard and path == guard):
      continue
    if is_managed_image(path, img_dir) and os.path.isfile(path) and not os.path.islink(path):
      try:
        os.unlink(path)
      except OSError:
        pass


def json_legacy_path(db: str) -> str:
  return os.path.join(os.path.dirname(db), "qml-history.json")


def connect(db: str) -> sqlite3.Connection:
  parent = os.path.dirname(db)
  if parent:
    os.makedirs(parent, mode=0o700, exist_ok=True)
  conn = sqlite3.connect(db, timeout=5.0)
  conn.row_factory = sqlite3.Row
  conn.execute("PRAGMA busy_timeout=5000")
  mode = str(conn.execute("PRAGMA journal_mode").fetchone()[0] or "").lower()
  if mode != "wal":
    try:
      conn.execute("PRAGMA journal_mode=WAL")
    except sqlite3.OperationalError:
      pass
  conn.execute("PRAGMA synchronous=NORMAL")
  conn.executescript(SCHEMA)
  cols = {
    row["name"]
    for row in conn.execute("PRAGMA table_info(clips)").fetchall()
  }
  has_legacy_idx = conn.execute(
    "SELECT 1 FROM sqlite_master WHERE type='index' AND name='idx_clips_hash'"
  ).fetchone() is not None
  has_board_idx = conn.execute(
    "SELECT 1 FROM sqlite_master WHERE type='index' AND name='idx_clips_board_hash'"
  ).fetchone() is not None
  if "board" not in cols or has_legacy_idx or not has_board_idx:
    conn.isolation_level = None
    try:
      conn.execute("BEGIN IMMEDIATE")
      cols = {
        row["name"]
        for row in conn.execute("PRAGMA table_info(clips)").fetchall()
      }
      if "board" not in cols:
        conn.execute("ALTER TABLE clips ADD COLUMN board TEXT NOT NULL DEFAULT ''")
      conn.execute("DROP INDEX IF EXISTS idx_clips_hash")
      conn.execute(
        "CREATE INDEX IF NOT EXISTS idx_clips_board_ts ON clips(board, ts DESC)"
      )
      conn.execute(
        "CREATE UNIQUE INDEX IF NOT EXISTS idx_clips_board_hash ON clips(board, hash) WHERE hash != ''"
      )
      conn.execute("COMMIT")
    except Exception:
      conn.execute("ROLLBACK")
      raise
    finally:
      conn.isolation_level = ""
  try:
    os.chmod(db, 0o600)
  except OSError:
    pass
  return conn


def bump_stamp(db: str) -> None:
  path = stamp_path(db)
  with open(path, "w", encoding="utf-8") as f:
    f.write(f"{time.time()}\n")
  try:
    os.chmod(path, 0o600)
  except OSError:
    pass


def row_to_entry(row: sqlite3.Row) -> dict:
  entry: dict = {
    "type": row["type"],
    "hash": row["hash"] or "",
    "ts": float(row["ts"] or 0),
    "kind": row["kind"]
    or ("Image" if row["type"] == "image" else "Text"),
    "keep": row["keep"] or "1d",
  }
  if row["keep_until"] is None:
    entry["keep_until"] = None
  else:
    entry["keep_until"] = float(row["keep_until"])
  board = str(row["board"] or "").strip() if "board" in row.keys() else ""
  if board:
    entry["board"] = board
  if row["type"] == "image":
    entry["path"] = row["path"] or ""
    entry["mime"] = row["mime"] or "image/png"
  else:
    entry["text"] = row["text"] or ""
  return entry


def insert_entry(conn: sqlite3.Connection, item: dict) -> None:
  typ = str(item.get("type") or "")
  if typ not in ("text", "image"):
    return
  board = str(item.get("board") or "").strip()
  keep = "forever" if board else str(item.get("keep") or "1d")
  keep_until = None if board else item.get("keep_until", None)
  if keep_until is not None:
    try:
      keep_until = float(keep_until)
    except (TypeError, ValueError):
      keep_until = None
  conn.execute(
    """
    INSERT OR REPLACE INTO clips
      (type, hash, text, path, mime, kind, keep, keep_until, ts, board)
    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    """,
    (
      typ,
      str(item.get("hash") or ""),
      None if typ == "image" else str(item.get("text") or ""),
      None if typ != "image" else str(item.get("path") or ""),
      None if typ != "image" else str(item.get("mime") or "image/png"),
      str(
        item.get("kind")
        or ("Image" if typ == "image" else "Text")
      ),
      keep,
      keep_until,
      float(item.get("ts") or time.time()),
      board,
    ),
  )


def replace_all(conn: sqlite3.Connection, db: str, items: list) -> None:
  conn.isolation_level = None
  try:
    conn.execute("BEGIN IMMEDIATE")
    before = referenced_image_paths(conn)
    conn.execute("DELETE FROM clips")
    for item in items:
      if isinstance(item, dict):
        insert_entry(conn, item)
    after = referenced_image_paths(conn)
    unlink_orphaned_images(db, before - after, after)
    conn.execute("COMMIT")
  except Exception:
    conn.execute("ROLLBACK")
    raise
  finally:
    conn.isolation_level = ""


def replace_scope(
  conn: sqlite3.Connection, db: str, items: list, boards_only: bool
) -> None:
  conn.isolation_level = None
  try:
    conn.execute("BEGIN IMMEDIATE")
    before = referenced_image_paths(conn)
    if boards_only:
      conn.execute("DELETE FROM clips WHERE board != ''")
    else:
      conn.execute("DELETE FROM clips WHERE board = ''")
    for item in items:
      if not isinstance(item, dict):
        continue
      board = str(item.get("board") or "").strip()
      if boards_only and not board:
        continue
      if not boards_only and board:
        continue
      insert_entry(conn, item)
    after = referenced_image_paths(conn)
    unlink_orphaned_images(db, before - after, after)
    conn.execute("COMMIT")
  except Exception:
    conn.execute("ROLLBACK")
    raise
  finally:
    conn.isolation_level = ""


def cmd_prune_image(db: str, path: str) -> int:
  target = str(path or "").strip()
  if not target:
    return 0
  conn = connect(db)
  conn.isolation_level = None
  try:
    conn.execute("BEGIN IMMEDIATE")
    after = referenced_image_paths(conn)
    unlink_orphaned_images(db, {target}, after)
    conn.execute("COMMIT")
  except Exception:
    conn.execute("ROLLBACK")
    raise
  finally:
    conn.isolation_level = ""
    conn.close()
  return 0


def migrate_json_if_needed(conn: sqlite3.Connection, db: str) -> bool:
  count = conn.execute("SELECT COUNT(*) AS n FROM clips").fetchone()["n"]
  if count:
    return False
  legacy = json_legacy_path(db)
  if not os.path.isfile(legacy):
    return False
  try:
    with open(legacy, encoding="utf-8") as f:
      data = json.load(f)
  except (OSError, json.JSONDecodeError):
    return False
  if not isinstance(data, list) or not data:
    return False
  replace_all(conn, db, data)
  migrated = legacy + ".migrated"
  try:
    os.replace(legacy, migrated)
  except OSError:
    pass
  bump_stamp(db)
  return True


def cmd_list(db: str) -> int:
  conn = connect(db)
  migrate_json_if_needed(conn, db)
  rows = conn.execute(
    "SELECT * FROM clips ORDER BY ts DESC, id DESC"
  ).fetchall()
  out = [row_to_entry(r) for r in rows]
  json.dump(out, sys.stdout, ensure_ascii=False)
  sys.stdout.write("\n")
  conn.close()
  return 0


def cmd_save(db: str, source: str, scope: str = "all") -> int:
  if source == "-":
    raw = sys.stdin.read()
  else:
    with open(source, encoding="utf-8") as f:
      raw = f.read()
  try:
    data = json.loads(raw or "[]")
  except json.JSONDecodeError:
    data = []
  if not isinstance(data, list):
    data = []
  conn = connect(db)
  if scope == "clipboard":
    replace_scope(conn, db, data, boards_only=False)
  elif scope == "boards":
    replace_scope(conn, db, data, boards_only=True)
  else:
    replace_all(conn, db, data)
  conn.close()
  bump_stamp(db)
  return 0


def usage() -> None:
  print(
    "Usage: history.py list [db]\n"
    "       history.py save|save-clipboard|save-boards [db] [json-file|-]\n"
    "       history.py prune-image [db] [image-path]",
    file=sys.stderr,
  )


def main(argv: list[str]) -> int:
  if len(argv) < 2:
    usage()
    return 2
  cmd = argv[1]
  db = argv[2] if len(argv) > 2 else default_db_path()
  if cmd == "list":
    return cmd_list(db)
  if cmd == "save":
    source = argv[3] if len(argv) > 3 else "-"
    return cmd_save(db, source, "all")
  if cmd == "save-clipboard":
    source = argv[3] if len(argv) > 3 else "-"
    return cmd_save(db, source, "clipboard")
  if cmd == "save-boards":
    source = argv[3] if len(argv) > 3 else "-"
    return cmd_save(db, source, "boards")
  if cmd == "prune-image":
    target = argv[3] if len(argv) > 3 else ""
    return cmd_prune_image(db, target)
  usage()
  return 2


if __name__ == "__main__":
  sys.exit(main(sys.argv))
