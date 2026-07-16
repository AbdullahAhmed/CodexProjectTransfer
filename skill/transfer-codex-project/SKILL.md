---
name: transfer-codex-project
description: Transfer a local software project and its Codex task history safely between machines. Use when a user asks to move, migrate, export, import, restore, or hand off any repository/project and its Codex Desktop chats, including offline transfers, empty restored chats, missing task indexes, UTF-8 corruption, execution-policy failures, duplicate-session protection, or source/target verification.
---

# Transfer a Codex project

Preserve two distinct layers: the project state in Git/files and the local Codex task transcripts. Never treat a copied transcript as a substitute for a committed handoff document.

## Choose the route

1. Prefer Codex **Hand off** when both machines are connected hosts, the same Git repository is saved on both, and the feature is available. It transfers the task and Git state through the supported UI.
2. Prefer **Settings > Import** when the app offers an applicable supported agent-import flow.
3. Use the offline script when the machines cannot use those routes, the user needs a portable package, or a prior transcript copy produced missing/empty chats.

For offline work, read [references/transfer-checklist.md](references/transfer-checklist.md) completely before acting.

## Offline workflow

Use [scripts/codex-project-transfer.ps1](scripts/codex-project-transfer.ps1). Keep its companion `register-codex-threads.py` in the same directory.

### Source machine

1. Stop at a stable task boundary. Ask Codex to write a checked-in handoff document with current status, completed work, changed files, checks, blockers, and exact next action.
2. Fetch Git, commit and push authorized work, then prove a clean tree and zero upstream divergence. Do not let the transfer script make Git changes.
3. Export to a new directory outside the repository. Let the script auto-discover tasks whose recorded working directory is under the project, or pass exact `-SessionId` values.
4. Review the package for secrets. Its redaction is defense in depth, not a guarantee.
5. Move the repository through Git and move the transcript package through a trusted private channel.

### Target machine

1. Clone/open the same repository and synchronize it to the manifest commit before importing. Install dependencies and run project checks according to the repository instructions.
2. Run `Import`. Do not use override flags casually. The default refuses mismatched Git state and skips every task ID already found in transcript files, the legacy index, or the current SQLite index.
3. Run `Verify` before restarting Codex Desktop.
4. Use the Codex task-reading capability, when available, to inspect every imported ID and confirm at least one turn with non-empty user/assistant items. Static file/index checks alone are insufficient.
5. Fully restart Codex Desktop only after verification passes, then visually inspect the oldest and newest portions of each restored task.

## Non-negotiable safeguards

- Never overwrite or merge an existing destination task ID.
- Never copy `auth.json`, keychain data, cookies, browser profiles, environment secrets, or the whole `CODEX_HOME` blindly.
- Preserve the script-created original transcript and SQLite backups until the user validates the target.
- Use explicit UTF-8 without BOM. Do not use a default Windows PowerShell text read for JSONL.
- Preserve render events as well as visible `response_item` messages. A message-only export can appear in the sidebar but render empty.
- Register both `session_index.jsonl` and the detected `state_*.sqlite` `threads` table when present. Copying a JSONL file alone may not make it discoverable.
- Treat the SQLite schema as version-sensitive. The helper checks required columns and fails closed on an unknown schema.
- Do not transfer dependencies, build output, caches, images, tool output, or reasoning inside the transcript package. Recreate dependencies and store durable evidence in Git.
- Do not permanently weaken PowerShell execution policy. Use a one-process `-ExecutionPolicy Bypass` invocation or `Unblock-File` for a reviewed local script.
- Do not start new implementation during a transfer request.

## Completion report

Report the Git origin/commit/branch and synchronization state, exported/imported/skipped IDs, exact turns/message counts, hash and index verification, backup locations, exclusions requiring manual setup, and whether the user should restart Codex Desktop now.
