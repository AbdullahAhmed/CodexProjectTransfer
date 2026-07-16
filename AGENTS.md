# Development rules

- Keep the tool project-agnostic. Never add real repository paths, task IDs, transcripts, credentials, user names, or fixed production message counts.
- Use synthetic fixtures for tests. Tests must never read or write the operator's real `CODEX_HOME`.
- Preserve non-destructive defaults: no transcript overwrite, no `INSERT OR REPLACE`, no Git mutation, and no automatic deletion of source history or backups.
- Treat Codex JSONL and SQLite task-index formats as version-sensitive compatibility surfaces. Inspect schemas and fail closed on unknown required fields.
- Keep supported Codex features clearly separated from inferred compatibility behavior in public documentation.
- Read and write transcript data as explicit UTF-8 without BOM.
- Run `tests/test-transfer.ps1`, the skill validator, PowerShell parsing, Python AST parsing, and whitespace checks before release.
