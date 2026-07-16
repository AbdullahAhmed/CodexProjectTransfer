# Codex Project Transfer

[![Windows test](https://github.com/AbdullahAhmed/CodexProjectTransfer/actions/workflows/test.yml/badge.svg)](https://github.com/AbdullahAhmed/CodexProjectTransfer/actions/workflows/test.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

Portable, non-destructive tooling for moving a software project and selected Codex Desktop task history between machines.

Codex Project Transfer handles the part Git does not: local Codex tasks associated with a repository. Move the source code through Git as usual, then use this toolkit to export selected visible task history into a private transfer package, import it on the destination machine, and verify that the restored tasks are complete and renderable.

Use it when changing computers, rebuilding a workstation, or handing a project to another developer who needs both the repository and its useful Codex conversation context. It works with arbitrary repository paths and task IDs; nothing in the transfer logic is tied to the repository used to develop it.

It does **not** upload your repository, copy authentication, clone hidden model state, or turn a private task into something safe to publish. Git transfer and package review remain explicit operator steps.

> [!WARNING]
> This is an independent community project, not an official OpenAI migration utility. Codex's documented [Import](https://learn.chatgpt.com/docs/import) feature brings setup and recent work from other coding agents, while [Hand off](https://learn.chatgpt.com/docs/remote-connections#hand-off-a-task-between-hosts) moves tasks between configured local, worktree, or remote-host environments. Neither is a documented general-purpose offline Codex-to-Codex migration path. This project's task-index compatibility code touches version-sensitive local state and deliberately fails closed when it encounters an unknown required schema.

## Why this exists

Moving a repository through Git does not move the local Codex Desktop task list. Copying transcript JSONL files alone can also fail in several ways:

- the task never appears because the current SQLite index was not updated;
- the task appears but renders empty because message render events are missing;
- punctuation becomes corrupted because Windows PowerShell decoded UTF-8 as a legacy encoding;
- absolute paths still point to the source machine;
- an import silently overwrites an existing task;
- private runtime data is copied along with useful visible history.

This project packages the workflow as a reusable Codex skill plus guarded export, import, and verification scripts.

## What it does

- Works with arbitrary project paths and arbitrary Codex task IDs.
- Auto-discovers active and archived tasks recorded under a project directory, or accepts explicit IDs.
- Exports sanitized visible user/assistant text only.
- Generates the task, turn, user-message, agent-message, and completion events Desktop needs to render history.
- Handles user-started, assistant-started, multi-message, and incomplete trailing turns.
- Rewrites source paths through portable project/profile tokens.
- Uses explicit UTF-8 without BOM.
- Records dynamic counts and SHA-256 hashes in a manifest.
- Refuses dirty/divergent Git state unless the operator explicitly documents an override.
- Never overwrites an existing package, transcript, legacy index entry, or SQLite thread ID.
- Updates both `session_index.jsonl` and the detected `state_*.sqlite` thread index.
- Backs up SQLite before inserting anything.
- Verifies exact manifest counts and encoding markers after import.

No repository, session ID, commit, title, or expected message count is hardcoded. Test counts belong only to synthetic fixtures.

## Transfer boundary

| Asset | How it moves |
| --- | --- |
| Repository files and Git history | Your normal Git remote, bundle, or approved source-transfer process |
| Selected visible Codex user/assistant messages | The private package produced by this toolkit |
| Codex task-list registration | Guarded import into the destination Codex indexes, with backup and verification |
| Credentials, hidden reasoning, tool output, and machine secrets | Not transferred |

## Requirements

- Windows PowerShell 5.1 or PowerShell 7
- Python 3 with the standard-library `sqlite3` module
- Git for Git-backed projects
- A Codex installation whose local state is under `CODEX_HOME` or the default user `.codex` directory

The current automated test target is Windows. PowerShell 7 path handling is included, but other Desktop operating-system layouts should be treated as unverified until covered by platform-specific tests.

## Repository layout

```text
skill/transfer-codex-project/
  SKILL.md
  agents/openai.yaml
  references/transfer-checklist.md
  scripts/codex-project-transfer.ps1
  scripts/register-codex-threads.py
tests/
  create-fixture.py
  test-transfer.ps1
```

## Install as a Codex skill

Clone this repository, then copy the self-contained skill directory without overwriting an existing installation:

```powershell
$source = (Resolve-Path ".\skill\transfer-codex-project").Path
$codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME ".codex" }
$destination = Join-Path (Join-Path $codexHome "skills") "transfer-codex-project"
if (Test-Path -LiteralPath $destination) {
  throw "Skill already exists; review it instead of overwriting: $destination"
}
New-Item -ItemType Directory -Path (Split-Path $destination -Parent) -Force | Out-Null
Copy-Item -LiteralPath $source -Destination $destination -Recurse
```

Start a new Codex task after installation and invoke `$transfer-codex-project`.

The scripts can also be run directly from the clone without installing the skill.

## Quick start

First, stop project work at a stable boundary, write a Git-tracked handoff document, fetch, commit, push, and prove a clean synchronized repository.

Export on the source machine to a new private directory outside the project:

```powershell
$tool = ".\skill\transfer-codex-project\scripts\codex-project-transfer.ps1"
& $tool `
  -Mode Export `
  -RepoPath "C:\Projects\Example" `
  -PackagePath "D:\PrivateTransfer\Example-codex"
```

Import on the target machine after cloning/synchronizing the same project:

```powershell
& $tool `
  -Mode Import `
  -RepoPath "C:\Projects\Example" `
  -PackagePath "D:\PrivateTransfer\Example-codex"
```

Verify before restarting Desktop:

```powershell
& $tool `
  -Mode Verify `
  -RepoPath "C:\Projects\Example" `
  -PackagePath "D:\PrivateTransfer\Example-codex"
```

Then ask Codex to read each imported task ID and prove that user and assistant items are non-empty. Fully restart Desktop only after static and Codex-level verification pass.

For the complete source/target procedure, security boundaries, failure modes, and rollback steps, read [the transfer checklist](skill/transfer-codex-project/references/transfer-checklist.md).

## Security model

The package is a sanitized visible-message export, not a complete task clone. It excludes system/developer instructions, hidden reasoning, tool calls and outputs, images, runtime metadata, and authentication files.

Redaction is best effort. Visible prompts and replies can still contain secrets, personal data, source code, customer information, or proprietary context. Review packages locally and move them through private encrypted storage. Do not commit a transfer package unless publication was explicitly reviewed and approved.

Never copy `auth.json`, OS keychain data, browser profiles, cookies, environment secrets, or an entire `CODEX_HOME` as part of this workflow.

## Supported versus compatibility behavior

Codex documents ordinary Git/project workflows, `CODEX_HOME`, transcript locations, skills, importing from other agents, and handoff between configured execution environments. It does not document a general offline workflow for moving local Codex task history from one ordinary machine to another. Manual insertion into a local SQLite task index is compatibility behavior inferred and tested against observed Desktop state; it is not a published stable import API.

Every Codex upgrade can change internal state. The helper inspects the live schema, inserts only known columns, makes a backup, uses plain `INSERT`, and refuses unknown required columns. Re-run the synthetic test suite before publishing a release against a new Codex version.

## Test

The test suite creates a temporary Git repository, synthetic Codex transcript, and synthetic SQLite state database. It exercises export, hashes, path remapping, Unicode, assistant-started turns, multi-message turns, incomplete-turn exclusion, import, exact verification, and duplicate no-overwrite behavior. It never reads or writes the operator's real Codex home.

```powershell
& ".\tests\test-transfer.ps1"
```

## License

Released under the [MIT License](LICENSE).
