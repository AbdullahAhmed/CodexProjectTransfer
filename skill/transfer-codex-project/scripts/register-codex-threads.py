#!/usr/bin/env python3
"""Guarded registration of imported Codex transcripts in the current SQLite state DB."""

from __future__ import annotations

import argparse
import datetime as dt
import glob
import json
import os
import re
import sqlite3
import sys
from pathlib import Path
from typing import Any


def state_version(path: str) -> int:
    match = re.search(r"state_(\d+)\.sqlite$", path)
    return int(match.group(1)) if match else -1


def find_threads_database(codex_home: str) -> str | None:
    candidates = sorted(
        glob.glob(os.path.join(codex_home, "state_*.sqlite")),
        key=state_version,
        reverse=True,
    )
    for candidate in candidates:
        try:
            connection = sqlite3.connect(f"file:{candidate}?mode=ro", uri=True)
            try:
                row = connection.execute(
                    "SELECT 1 FROM sqlite_master WHERE type='table' AND name='threads'"
                ).fetchone()
                if row:
                    return candidate
            finally:
                connection.close()
        except sqlite3.Error:
            continue
    return None


def long_path(path: str) -> str:
    absolute = os.path.abspath(path)
    if os.name == "nt" and not absolute.startswith("\\\\?\\"):
        return "\\\\?\\" + absolute
    return absolute


def load_items(path: str) -> list[dict[str, Any]]:
    value = json.loads(Path(path).read_text(encoding="utf-8"))
    if not isinstance(value, list):
        raise ValueError("Registration input must be a JSON array")
    ids: set[str] = set()
    for item in value:
        if not isinstance(item, dict) or not item.get("id"):
            raise ValueError("Every registration item must contain an id")
        if item["id"] in ids:
            raise ValueError(f"Duplicate registration id: {item['id']}")
        ids.add(item["id"])
    return value


def existing_ids(connection: sqlite3.Connection, ids: list[str]) -> list[str]:
    if not ids:
        return []
    placeholders = ",".join("?" for _ in ids)
    rows = connection.execute(
        f"SELECT id FROM threads WHERE id IN ({placeholders})", ids
    ).fetchall()
    return sorted(row[0] for row in rows)


def backup_database(connection: sqlite3.Connection, database: str) -> str:
    stamp = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    backup = f"{database}.transfer-backup-{stamp}"
    counter = 1
    while os.path.exists(backup):
        counter += 1
        backup = f"{database}.transfer-backup-{stamp}-{counter}"
    destination = sqlite3.connect(backup)
    try:
        connection.backup(destination)
    finally:
        destination.close()
    return backup


def row_values(item: dict[str, Any]) -> dict[str, Any]:
    created_at = int(item["created_at"])
    updated_at = int(item["updated_at"])
    created_at_ms = int(item.get("created_at_ms") or created_at * 1000)
    updated_at_ms = int(item.get("updated_at_ms") or updated_at * 1000)
    preview = str(item.get("preview") or item.get("title") or "")
    first_user_message = str(item.get("first_user_message") or preview)
    return {
        "id": item["id"],
        "rollout_path": long_path(item["rollout_path"]),
        "created_at": created_at,
        "updated_at": updated_at,
        "source": str(item.get("source") or "vscode"),
        "model_provider": str(item.get("model_provider") or "openai"),
        "cwd": long_path(item["cwd"]),
        "title": str(item.get("title") or preview or item["id"]),
        "sandbox_policy": json.dumps({"type": "read-only"}, separators=(",", ":")),
        "approval_mode": "on-request",
        "tokens_used": 0,
        "has_user_event": 1,
        "archived": 0,
        "archived_at": None,
        "git_sha": item.get("git_sha"),
        "git_branch": item.get("git_branch"),
        "git_origin_url": item.get("git_origin_url"),
        "cli_version": str(item.get("cli_version") or ""),
        "first_user_message": first_user_message,
        "agent_nickname": None,
        "agent_role": None,
        "memory_mode": "enabled",
        "model": item.get("model"),
        "reasoning_effort": item.get("reasoning_effort"),
        "agent_path": None,
        "created_at_ms": created_at_ms,
        "updated_at_ms": updated_at_ms,
        "thread_source": None,
        "preview": preview,
        "recency_at": updated_at,
        "recency_at_ms": updated_at_ms,
        "history_mode": "legacy",
    }


def insert_items(connection: sqlite3.Connection, items: list[dict[str, Any]]) -> None:
    columns = connection.execute("PRAGMA table_info(threads)").fetchall()
    column_names = {column[1] for column in columns}
    sample = row_values(items[0])
    missing_required = [
        column[1]
        for column in columns
        if column[3] and column[4] is None and column[1] not in sample
    ]
    if missing_required:
        raise RuntimeError(
            "Unsupported Codex threads schema; required columns are unknown: "
            + ", ".join(missing_required)
        )

    for item in items:
        values = row_values(item)
        selected = [name for name in values if name in column_names]
        placeholders = ",".join("?" for _ in selected)
        sql = (
            f"INSERT INTO threads ({','.join(selected)}) "
            f"VALUES ({placeholders})"
        )
        connection.execute(sql, [values[name] for name in selected])


def run(mode: str, codex_home: str, input_path: str) -> dict[str, Any]:
    items = load_items(input_path)
    database = find_threads_database(codex_home)
    if database is None:
        return {
            "database": None,
            "existing_ids": [],
            "registered_ids": [],
            "backup": None,
            "note": "No SQLite threads database was found; legacy index only.",
        }

    connection = sqlite3.connect(database, timeout=30)
    connection.execute("PRAGMA busy_timeout=30000")
    try:
        ids = [str(item["id"]) for item in items]
        existing = existing_ids(connection, ids)
        if mode == "check":
            return {
                "database": database,
                "existing_ids": existing,
                "registered_ids": [],
                "backup": None,
            }
        if existing:
            raise RuntimeError(
                "Refusing to overwrite existing Codex thread ids: " + ", ".join(existing)
            )
        backup = backup_database(connection, database)
        try:
            connection.execute("BEGIN IMMEDIATE")
            insert_items(connection, items)
            connection.commit()
        except Exception:
            connection.rollback()
            raise
        return {
            "database": database,
            "existing_ids": [],
            "registered_ids": ids,
            "backup": backup,
        }
    finally:
        connection.close()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--mode", choices=("check", "register"), required=True)
    parser.add_argument("--codex-home", required=True)
    parser.add_argument("--input", required=True)
    args = parser.parse_args()
    try:
        result = run(args.mode, args.codex_home, args.input)
        print(json.dumps(result, ensure_ascii=False))
        return 0
    except Exception as exc:  # Keep the PowerShell caller's failure concise.
        print(json.dumps({"error": str(exc)}, ensure_ascii=False))
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
