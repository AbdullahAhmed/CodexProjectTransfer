# Codex project transfer checklist

## Contents

1. [Scope and guarantees](#scope-and-guarantees)
2. [Select the supported route first](#select-the-supported-route-first)
3. [Prerequisites](#prerequisites)
4. [Install or run the skill](#install-or-run-the-skill)
5. [Source-machine procedure](#source-machine-procedure)
6. [Move the package](#move-the-package)
7. [Target-machine procedure](#target-machine-procedure)
8. [Verification contract](#verification-contract)
9. [What is and is not transferred](#what-is-and-is-not-transferred)
10. [Troubleshooting](#troubleshooting)
11. [Rollback and cleanup](#rollback-and-cleanup)
12. [Codex prompt template](#codex-prompt-template)

## Scope and guarantees

The transfer has two independent parts:

- **Project state:** repository content, Git history, branch, commit, durable instructions, configuration, migrations, and handoff documents.
- **Codex task state:** sanitized visible task messages plus the event and index records needed for Codex Desktop to discover and render them.

The offline package is intentionally not a byte-for-byte clone of `CODEX_HOME`. It excludes private runtime material and normalizes only the visible transcript. The script:

- exports any task explicitly named by ID;
- otherwise finds tasks whose recorded `cwd` is the repository or a child path;
- reads active and archived transcript roots;
- preserves user and assistant visible messages;
- reconstructs complete task/turn render events;
- supports assistant-started turns caused by plan approval or continue actions;
- skips an incomplete trailing turn instead of restoring it as permanently running;
- replaces source-machine absolute paths with portable tokens;
- sanitizes common credential, user-profile, and IP patterns;
- writes UTF-8 without a byte-order mark;
- records counts and SHA-256 hashes in `manifest.json`;
- refuses to overwrite an existing package or destination task;
- updates the legacy JSONL index and the detected current SQLite thread index;
- backs up SQLite before insertion;
- fails closed on an unknown required database column;
- verifies exact turn/message counts after path replacement.

This is a compatibility workflow for local transcript state. The published Codex documentation identifies `CODEX_HOME`, session transcript locations, project guidance, host handoff, and the app import flow, but does not promise a stable public schema for manually importing local Desktop thread indexes. Revalidate the script after a substantial Codex upgrade.

## Select the supported route first

### Connected-host handoff

Use the Desktop **Hand off** action when:

- both machines are connected hosts;
- the same Git repository/project is saved on each host;
- the same repository subdirectory is used when the project is not the repository root;
- the feature is available to the account/workspace.

Handoff is the preferred task-and-Git transfer route because Codex owns the state transition.

### Settings import

Check **Settings > Import** (or **General > Import other agent setup**) when moving supported setup or recent work from another agent. Review imported permissions, MCP authentication, hooks, plugins, and skills afterward. This flow does not remove the source setup.

### Offline package

Use the bundled scripts when the supported routes are unavailable, the machines cannot be connected, the transfer must travel on removable/private storage, or a prior raw transcript copy is missing, empty, or incorrectly indexed.

Official background:

- [Import from another agent](https://learn.chatgpt.com/docs/import)
- [Advanced configuration and state locations](https://learn.chatgpt.com/docs/config-file/config-advanced)
- [Use ChatGPT/Codex projects and tasks](https://learn.chatgpt.com/docs/use-chatgpt)

## Prerequisites

- PowerShell 5.1 or PowerShell 7.
- Python 3 with the standard-library `sqlite3` module when a `state_*.sqlite` database is present.
- Git for a Git-backed project.
- The complete `transfer-codex-project` skill folder; the PowerShell and Python scripts must remain together.
- Access to the source and target `CODEX_HOME`. The script respects `CODEX_HOME`; otherwise it uses the current user's `.codex` directory.
- A new package directory outside the repository.

Do not transfer while another agent is still making project changes. A running Desktop app is normally tolerable, but fully quit it if the transcript or SQLite database remains locked after the script retries.

## Install or run the skill

The folder is self-contained. Either run its scripts directly from this repository or copy the entire `transfer-codex-project` directory into the personal Codex skills directory.

Guarded personal installation:

```powershell
$source = (Resolve-Path ".\skill\transfer-codex-project").Path
$codexHome = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $HOME ".codex" }
$skills = Join-Path $codexHome "skills"
$destination = Join-Path $skills "transfer-codex-project"
if (Test-Path -LiteralPath $destination) {
  throw "Skill already exists; review it instead of overwriting: $destination"
}
New-Item -ItemType Directory -Path $skills -Force | Out-Null
Copy-Item -LiteralPath $source -Destination $destination -Recurse
```

Start a new Codex task after installing so the skill catalog reloads. Invoke it as `$transfer-codex-project`.

For maximum portability, keep the versioned skill source in a private tools repository or another reviewed project. Do not rely on a personal installation as the only copy.

## Source-machine procedure

### 1. Freeze project work

Tell Codex:

> Pause at a stable point. Write current status, completed work, changed files, checks, blockers, and the exact next step into a checked-in handoff document. Do not start more work.

The transcript is useful history; the handoff document is the durable recovery source.

### 2. Prove Git state

From the repository root, fetch before trusting upstream counts:

```powershell
git fetch --prune
git status --short --branch
git rev-list --left-right --count HEAD...@{upstream}
git rev-parse HEAD
git remote get-url origin
```

Commit and push all authorized changes. Do not use the transfer script to commit, push, reset, stash, or discard work.

Expected state for a strict export:

- empty porcelain status;
- zero commits ahead and behind;
- correct origin, branch, and HEAD;
- handoff document present in the commit.

For a non-Git project, prefer creating a private Git repository first. Otherwise archive the project separately with a reviewed include/exclude list. Never assume the transcript package contains project files.

### 3. Locate task IDs when needed

Auto-discovery uses each session's recorded working directory. Pass `-SessionId` explicitly for tasks created from:

- a Git worktree outside the repository path;
- a parent folder or sibling checkout;
- a renamed/moved repository;
- a remote host path;
- a manually restored transcript with a stale `cwd`.

Use the IDs shown by Codex or filenames under:

- `$CODEX_HOME/sessions`
- `$CODEX_HOME/archived_sessions`

### 4. Run export

Preferred invocation from a trusted PowerShell process:

```powershell
& ".\skill\transfer-codex-project\scripts\codex-project-transfer.ps1" `
  -Mode Export `
  -RepoPath (Get-Location).Path `
  -PackagePath "D:\PrivateTransfer\my-project-codex"
```

Export selected tasks only:

```powershell
& ".\skill\transfer-codex-project\scripts\codex-project-transfer.ps1" `
  -Mode Export `
  -RepoPath (Get-Location).Path `
  -PackagePath "D:\PrivateTransfer\my-project-codex" `
  -SessionId "TASK-ID-1","TASK-ID-2"
```

If Windows execution policy blocks a reviewed local script, keep the exception process-scoped:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File `
  "C:\path\to\transfer-codex-project\scripts\codex-project-transfer.ps1" `
  -Mode Export `
  -RepoPath "C:\path\to\project" `
  -PackagePath "D:\PrivateTransfer\my-project-codex"
```

Alternatively unblock only the reviewed files:

```powershell
Unblock-File -LiteralPath ".\skill\transfer-codex-project\scripts\codex-project-transfer.ps1"
Unblock-File -LiteralPath ".\skill\transfer-codex-project\scripts\register-codex-threads.py"
```

Do not permanently set an unrestricted machine-wide execution policy for this workflow.

### 5. Review export results

Inspect `manifest.json` and confirm:

- repository origin/branch/commit are correct;
- every intended task ID/title is present;
- turn and message counts are plausible;
- `trailing_incomplete_messages_skipped` is zero.

If trailing messages were skipped, return to the task, stop at a stable boundary, produce a final response, and export again to a new package path.

Search the package locally for likely secrets. The built-in sanitizer covers common patterns but cannot recognize every private value or business secret. Do not print suspected secrets into another chat or log while reviewing them.

## Move the package

Transfer separately:

1. the repository through its authenticated Git remote, or a reviewed private archive for non-Git work;
2. the Codex transfer package through encrypted/private storage;
3. any non-secret external assets intentionally excluded from Git through an approved channel.

Do not commit the transfer package unless transcript publication was explicitly approved after review. It can contain private prompts, code excerpts, file names, business context, and sanitized-but-still-sensitive text.

## Target-machine procedure

### 1. Prepare the project

- Install Codex Desktop/CLI and sign in normally. Do not copy source authentication files.
- Clone/open the same origin.
- Fetch and check out the manifest branch/commit.
- Confirm a clean worktree.
- Install runtimes and dependencies from lockfiles/project instructions.
- Run the repository's targeted/full checks as required by `AGENTS.md` and project documentation.
- Reauthorize plugins, apps, MCP servers, browser access, and external services.

### 2. Run import

Use the script from the cloned repository or from an installed copy of the skill:

```powershell
& ".\skill\transfer-codex-project\scripts\codex-project-transfer.ps1" `
  -Mode Import `
  -RepoPath (Get-Location).Path `
  -PackagePath "D:\PrivateTransfer\my-project-codex"
```

Default behavior is strict:

- mismatched Git origin/HEAD fails;
- a dirty worktree fails;
- corrupt package hashes fail;
- invalid JSON or wrong counts fail;
- unknown required SQLite schema columns fail;
- any existing transcript/index/database ID is skipped, never replaced.

`-AllowDirtyGit` and `-AllowGitDivergence` are explicit audit overrides, not convenience defaults. State why they are safe before using them.

Use `-SkipSqliteRegistration` only when the installed Codex version has no SQLite `threads` database and the legacy index is known to be authoritative. Skipping SQLite on a current Desktop build can produce invisible chats.

### 3. Run static verification

```powershell
& ".\skill\transfer-codex-project\scripts\codex-project-transfer.ps1" `
  -Mode Verify `
  -RepoPath (Get-Location).Path `
  -PackagePath "D:\PrivateTransfer\my-project-codex"
```

Do not restart until this passes.

### 4. Run Codex-level verification

Ask Codex to use its task-reading capability for each imported ID. Verify:

- the expected title and repository path;
- completed turns are present;
- at least one `userMessage` item has text;
- at least one `agentMessage` item has text;
- punctuation and non-ASCII text are readable;
- the oldest and newest pages can both be read.

This catches the failure mode where a chat is indexed and listed but has no renderable events.

### 5. Restart and inspect

Fully quit and restart Codex Desktop. Open every imported task and inspect its first and last visible turns. Restarting before registration/verification can hide the real cause and waste a diagnostic cycle.

## Verification contract

A transfer is complete only when all statements are true:

- repository origin is correct;
- expected commit exists and the selected branch/HEAD is intentional;
- worktree is clean and upstream divergence is zero unless an approved exception is documented;
- package hashes match;
- destination JSONL parses as UTF-8 JSON line by line;
- exact manifest turn/user/assistant message counts match;
- destination IDs exist in `session_index.jsonl`;
- destination IDs exist in the current SQLite `threads` table when that table exists;
- no pre-existing destination ID was overwritten;
- Codex task reads return non-empty user and assistant items;
- the Desktop UI shows readable content after restart;
- project checks pass on the target;
- auth/connections and excluded assets are handled separately;
- backup paths are recorded and retained.

## What is and is not transferred

### Included in the transcript package

- visible user text;
- visible assistant commentary and final responses;
- normalized task start/context/complete events;
- normalized user/assistant render events;
- session ID, timestamps, title, safe model metadata, and repository path token;
- manifest counts, hashes, Git snapshot, and exclusions.

### Excluded by design

- system/developer instructions injected by the runtime;
- hidden reasoning;
- tool calls and tool outputs;
- shell logs and runtime metadata;
- images, pasted local image files, and generated visual artifacts;
- credentials, cookies, keychains, browser profiles, and auth files;
- environment variables and secret stores;
- dependencies such as `node_modules`, virtual environments, package caches, and build output;
- uncommitted project changes;
- user-global Codex config, skills, plugins, hooks, MCP auth, automations, and connector authorization.

Keep durable decisions, commands, test evidence, and next steps in Git-tracked handoff documentation. Reinstall/re-authorize user-level capabilities on the target or use the supported Settings import flow when applicable.

## Troubleshooting

| Symptom | Likely cause | Required response |
|---|---|---|
| Task does not appear | Transcript copied without current SQLite registration; stale/missing legacy index | Run `Verify`; inspect both indexes; do not recopy over an existing ID |
| Task appears but is empty | Export retained `response_item` records but omitted task/turn and user/agent render events | Re-export with format version 2; do not hand-edit the only copy |
| Text shows `Iâ...`-style punctuation | UTF-8 was decoded with the Windows PowerShell default encoding and reserialized | Restore from the untouched portable backup and rebuild with explicit UTF-8 |
| Import says `SkippedExisting` | The ID exists in a transcript root, legacy index, or SQLite | Preserve it; inspect the existing task and choose a new ID only through a deliberate migration process |
| Session file is locked | Desktop/app server has a restrictive file handle | Retry with the bundled streaming reader; fully quit Desktop if the lock persists |
| SQLite is locked | Desktop is writing state concurrently | Let the helper retry; if it still fails, quit Desktop and rerun import |
| Unknown SQLite columns | Codex upgraded its internal schema | Stop; inspect current official behavior and adapt/test the helper against a backup |
| Script execution is disabled | PowerShell execution policy or downloaded-file mark | Use one-process `-ExecutionPolicy Bypass` or `Unblock-File`; do not weaken policy globally |
| Wrong repository path after import | A raw export retained the source absolute path | Use the format-2 tokenized package and re-import only if the ID is absent |
| Latest work is missing | Export occurred during an incomplete turn | Stop at a stable final response and create a new export package |
| Git mismatch failure | Wrong clone/origin/commit, stale fetch, or target moved ahead | Fetch and reconcile intentionally; do not bypass without documenting why |
| UI still stale after static checks | Desktop has not reloaded state | Confirm Codex-level reads first, then fully quit/restart Desktop |

## Rollback and cleanup

- Import writes a new transcript only for IDs absent everywhere it checks.
- If SQLite registration fails, the PowerShell importer removes transcript files created during that failed run.
- Before inserting rows, the Python helper creates `state_N.sqlite.transfer-backup-<UTC timestamp>` beside the selected database.
- Export never overwrites an existing package path.
- Import never uses `INSERT OR REPLACE` and never overwrites a transcript file.

Keep:

- the original transfer package;
- source transcripts;
- SQLite transfer backups;
- the Git commit and handoff document;
- the import/verify output.

After the user validates all restored tasks and the project runs correctly, archive or securely delete packages/backups according to their retention policy. Do not delete source history automatically.

## Codex prompt template

Use this prompt on the source machine:

```text
Use $transfer-codex-project to prepare this repository and its Codex tasks for transfer to another machine.

Stop at a stable boundary and do not begin implementation. Write/update a checked-in handoff document. Fetch and verify Git, but do not discard or rewrite any existing work. Export the relevant task IDs to a new private package outside the repository. Do not overwrite an existing package or task. Report Git state, task IDs, turn/message counts, exclusions, hashes, and the target-machine commands.
```

Use this prompt on the target machine:

```text
Use $transfer-codex-project to restore this project from the supplied package.

Synchronize the repository to the manifest without discarding local work. Import without overwriting any existing Codex task. Run static verification, then read every restored task and prove its user/assistant items are non-empty and correctly encoded. Verify project checks and Git cleanliness. Tell me to restart Codex Desktop only after every gate passes. Do not start implementation.
```
