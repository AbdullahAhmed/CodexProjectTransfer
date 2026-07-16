#!/usr/bin/env python3
"""Create and inspect isolated synthetic fixtures for the transfer test."""

from __future__ import annotations

import argparse
import glob
import json
import os
import sqlite3
from pathlib import Path
from typing import Any


SESSION_ID = "00000000-0000-4000-8000-000000000001"
TITLE = "Synthetic cross-project transfer"
BASE_DATE = "2025-02-03"


def record(timestamp: str, record_type: str, payload: dict[str, Any]) -> dict[str, Any]:
    return {"timestamp": timestamp, "type": record_type, "payload": payload}


def task_started(timestamp: str, turn_id: str) -> dict[str, Any]:
    return record(
        timestamp,
        "event_msg",
        {
            "type": "task_started",
            "turn_id": turn_id,
            "started_at": 0,
            "model_context_window": 128000,
            "collaboration_mode_kind": "default",
        },
    )


def turn_context(timestamp: str, turn_id: str, repo: str) -> dict[str, Any]:
    return record(
        timestamp,
        "turn_context",
        {
            "turn_id": turn_id,
            "cwd": repo,
            "workspace_roots": [repo],
            "current_date": BASE_DATE,
            "timezone": "UTC",
            "approval_policy": "on-request",
            "approvals_reviewer": "user",
            "sandbox_policy": {"type": "read-only"},
            "permission_profile": {"type": "disabled"},
            "model": "synthetic-model",
            "collaboration_mode": {"mode": "default"},
            "multi_agent_version": "disabled",
            "realtime_active": False,
            "effort": "medium",
            "summary": "auto",
        },
    )


def message(timestamp: str, role: str, text: str, phase: str | None = None) -> dict[str, Any]:
    content_type = "input_text" if role == "user" else "output_text"
    payload: dict[str, Any] = {
        "type": "message",
        "role": role,
        "content": [{"type": content_type, "text": text}],
    }
    if phase:
        payload["phase"] = phase
    return record(timestamp, "response_item", payload)


def task_complete(timestamp: str, turn_id: str, final_text: str) -> dict[str, Any]:
    return record(
        timestamp,
        "event_msg",
        {
            "type": "task_complete",
            "turn_id": turn_id,
            "last_agent_message": final_text,
            "completed_at": 0,
            "duration_ms": 1000,
            "time_to_first_token_ms": 100,
        },
    )


def create_database(path: Path) -> None:
    connection = sqlite3.connect(path)
    try:
        connection.execute(
            """
            CREATE TABLE threads (
              id TEXT PRIMARY KEY,
              rollout_path TEXT NOT NULL,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL,
              source TEXT NOT NULL,
              model_provider TEXT NOT NULL,
              cwd TEXT NOT NULL,
              title TEXT NOT NULL,
              sandbox_policy TEXT NOT NULL,
              approval_mode TEXT NOT NULL,
              tokens_used INTEGER NOT NULL DEFAULT 0,
              has_user_event INTEGER NOT NULL DEFAULT 0,
              archived INTEGER NOT NULL DEFAULT 0,
              cli_version TEXT NOT NULL DEFAULT '',
              first_user_message TEXT NOT NULL DEFAULT '',
              memory_mode TEXT NOT NULL DEFAULT 'enabled',
              preview TEXT NOT NULL DEFAULT '',
              recency_at INTEGER NOT NULL DEFAULT 0,
              recency_at_ms INTEGER NOT NULL DEFAULT 0,
              history_mode TEXT NOT NULL DEFAULT 'legacy'
            )
            """
        )
        connection.commit()
    finally:
        connection.close()


def create_fixture(repo: str, source_home: str, target_home: str) -> dict[str, Any]:
    repo_path = str(Path(repo).resolve())
    source = Path(source_home)
    target = Path(target_home)
    session_directory = source / "sessions" / "2025" / "02" / "03"
    session_directory.mkdir(parents=True, exist_ok=True)
    target.mkdir(parents=True, exist_ok=True)

    session_file = session_directory / f"rollout-2025-02-03T04-05-06-{SESSION_ID}.jsonl"
    records: list[dict[str, Any]] = [
        record(
            "2025-02-03T04:05:06.000Z",
            "session_meta",
            {
                "id": SESSION_ID,
                "session_id": SESSION_ID,
                "timestamp": "2025-02-03T04:05:06.000Z",
                "cwd": repo_path,
                "originator": "Synthetic test",
                "source": "vscode",
                "cli_version": "fixture",
                "model_provider": "openai",
                "history_mode": "legacy",
            },
        ),
    ]

    first_turn = "10000000-0000-4000-8000-000000000001"
    records.extend(
        [
            task_started("2025-02-03T04:05:07.000Z", first_turn),
            turn_context("2025-02-03T04:05:07.000Z", first_turn, repo_path),
            message("2025-02-03T04:05:08.000Z", "user", "Transfer any project — café 🚀"),
            message("2025-02-03T04:05:09.000Z", "assistant", "Preparing a generic package…", "commentary"),
            message("2025-02-03T04:05:10.000Z", "assistant", "First turn complete — paths preserved.", "final_answer"),
            task_complete("2025-02-03T04:05:10.000Z", first_turn, "First turn complete — paths preserved."),
        ]
    )

    assistant_started_turn = "20000000-0000-4000-8000-000000000002"
    records.extend(
        [
            task_started("2025-02-03T04:05:11.000Z", assistant_started_turn),
            turn_context("2025-02-03T04:05:11.000Z", assistant_started_turn, repo_path),
            message("2025-02-03T04:05:12.000Z", "assistant", "Approved-plan continuation started.", "commentary"),
            message("2025-02-03T04:05:13.000Z", "assistant", "Assistant-started turn complete.", "final_answer"),
            task_complete("2025-02-03T04:05:13.000Z", assistant_started_turn, "Assistant-started turn complete."),
        ]
    )

    multi_message_turn = "30000000-0000-4000-8000-000000000003"
    records.extend(
        [
            task_started("2025-02-03T04:05:14.000Z", multi_message_turn),
            turn_context("2025-02-03T04:05:14.000Z", multi_message_turn, repo_path),
            message("2025-02-03T04:05:15.000Z", "user", "Start another operation."),
            message("2025-02-03T04:05:16.000Z", "user", "Steer it without creating a new turn."),
            message("2025-02-03T04:05:17.000Z", "assistant", "Steering received.", "commentary"),
            message("2025-02-03T04:05:18.000Z", "assistant", "Multi-message turn complete.", "final_answer"),
            task_complete("2025-02-03T04:05:18.000Z", multi_message_turn, "Multi-message turn complete."),
        ]
    )

    incomplete_turn = "40000000-0000-4000-8000-000000000004"
    records.extend(
        [
            task_started("2025-02-03T04:05:19.000Z", incomplete_turn),
            turn_context("2025-02-03T04:05:19.000Z", incomplete_turn, repo_path),
            message("2025-02-03T04:05:20.000Z", "user", "This incomplete turn must not be restored as running."),
            message("2025-02-03T04:05:21.000Z", "assistant", "Still working; no final answer exists.", "commentary"),
        ]
    )

    session_file.write_text(
        "".join(json.dumps(item, ensure_ascii=False, separators=(",", ":")) + "\n" for item in records),
        encoding="utf-8",
    )
    (source / "session_index.jsonl").write_text(
        json.dumps(
            {"id": SESSION_ID, "thread_name": TITLE, "updated_at": "2025-02-03T04:05:18.000Z"},
            ensure_ascii=False,
            separators=(",", ":"),
        )
        + "\n",
        encoding="utf-8",
    )
    create_database(target / "state_99.sqlite")
    return {
        "session_id": SESSION_ID,
        "title": TITLE,
        "expected_turns": 3,
        "expected_messages": 9,
        "expected_user_messages": 3,
        "expected_agent_messages": 6,
        "expected_user_started_turns": 2,
        "expected_assistant_started_turns": 1,
        "expected_trailing_skipped": 2,
    }


def inspect_target(target_home: str, session_id: str) -> dict[str, Any]:
    target = Path(target_home)
    database = target / "state_99.sqlite"
    connection = sqlite3.connect(database)
    try:
        database_rows = connection.execute(
            "SELECT COUNT(*) FROM threads WHERE id = ?", (session_id,)
        ).fetchone()[0]
    finally:
        connection.close()

    index_entries = 0
    index_path = target / "session_index.jsonl"
    if index_path.exists():
        for line in index_path.read_text(encoding="utf-8").splitlines():
            if line and json.loads(line).get("id") == session_id:
                index_entries += 1

    files = [Path(path) for path in glob.glob(str(target / "sessions" / "**" / "*.jsonl"), recursive=True)]
    files = [path for path in files if session_id in path.name]
    turns = users = agents = 0
    encoding_warnings = 0
    for path in files:
        for line in path.read_text(encoding="utf-8").splitlines():
            item = json.loads(line)
            payload = item.get("payload") or {}
            if item.get("type") == "event_msg" and payload.get("type") == "task_complete":
                turns += 1
            if item.get("type") == "event_msg" and payload.get("type") == "user_message":
                users += 1
            if item.get("type") == "event_msg" and payload.get("type") == "agent_message":
                agents += 1
            if "\ufffd" in line or any(marker in line for marker in ("â€™", "â€œ", "â€”")):
                encoding_warnings += 1

    return {
        "database_rows": database_rows,
        "index_entries": index_entries,
        "transcript_files": len(files),
        "turns": turns,
        "user_messages": users,
        "agent_messages": agents,
        "encoding_warnings": encoding_warnings,
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    subparsers = parser.add_subparsers(dest="command", required=True)
    create = subparsers.add_parser("create")
    create.add_argument("--repo", required=True)
    create.add_argument("--source-home", required=True)
    create.add_argument("--target-home", required=True)
    check = subparsers.add_parser("check")
    check.add_argument("--target-home", required=True)
    check.add_argument("--session-id", required=True)
    args = parser.parse_args()

    if args.command == "create":
        result = create_fixture(args.repo, args.source_home, args.target_home)
    else:
        result = inspect_target(args.target_home, args.session_id)
    print(json.dumps(result, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
