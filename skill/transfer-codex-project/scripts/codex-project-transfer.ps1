[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)]
  [ValidateSet("Export", "Import", "Verify")]
  [string]$Mode,

  [Parameter(Mandatory = $true)]
  [string]$RepoPath,

  [Parameter(Mandatory = $true)]
  [string]$PackagePath,

  [string[]]$SessionId,

  [string]$CodexHome = $(
    if ($env:CODEX_HOME) { $env:CODEX_HOME }
    elseif ($env:USERPROFILE) { Join-Path $env:USERPROFILE ".codex" }
    else { Join-Path $HOME ".codex" }
  ),

  [switch]$AllowDirtyGit,
  [switch]$AllowGitDivergence,
  [switch]$SkipSqliteRegistration
)

$ErrorActionPreference = "Stop"
$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$projectToken = "__CODEX_PROJECT_ROOT__"
$profileToken = "__USERPROFILE__"
$ignoredUserPrefixes = @(
  "<recommended_plugins>",
  "# AGENTS.md instructions",
  "<environment_context>",
  "<codex_internal_context",
  "<in-app-browser-context",
  "<permissions instructions>",
  "<app-context>"
)

function Get-FullPath([string]$Path) {
  return [System.IO.Path]::GetFullPath($Path)
}

function Remove-LongPathPrefix([string]$Path) {
  if ($Path -and $Path.StartsWith("\\?\")) { return $Path.Substring(4) }
  return $Path
}

function Test-PathWithin([string]$Candidate, [string]$Root) {
  if (-not $Candidate) { return $false }
  try {
    $candidatePath = Get-FullPath (Remove-LongPathPrefix $Candidate)
    $rootPath = (Get-FullPath $Root).TrimEnd('\', '/')
  }
  catch { return $false }
  $comparison = if ($IsLinux -or $IsMacOS) {
    [System.StringComparison]::Ordinal
  }
  else {
    [System.StringComparison]::OrdinalIgnoreCase
  }
  if ($candidatePath.Equals($rootPath, $comparison)) { return $true }
  return $candidatePath.StartsWith($rootPath + [System.IO.Path]::DirectorySeparatorChar, $comparison)
}

function ConvertTo-JsonLine([object]$Value) {
  return ($Value | ConvertTo-Json -Depth 100 -Compress)
}

function Write-Utf8Lines([string]$Path, [System.Collections.Generic.List[string]]$Lines) {
  [System.IO.File]::WriteAllLines($Path, $Lines, $utf8NoBom)
}

function Write-Utf8Text([string]$Path, [string]$Text) {
  [System.IO.File]::WriteAllText($Path, $Text, $utf8NoBom)
}

function Invoke-Git([string]$Path, [string[]]$Arguments, [switch]$AllowFailure) {
  $previousErrorAction = $ErrorActionPreference
  try {
    $ErrorActionPreference = "Continue"
    $output = @(& git -C $Path @Arguments 2>&1)
    $exitCode = $LASTEXITCODE
  }
  finally {
    $ErrorActionPreference = $previousErrorAction
  }
  if ($exitCode -ne 0 -and -not $AllowFailure) {
    throw "git $($Arguments -join ' ') failed: $($output -join [Environment]::NewLine)"
  }
  return [pscustomobject]@{ ExitCode = $exitCode; Output = $output }
}

function Get-GitSnapshot([string]$Path) {
  if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    return [ordered]@{ is_git = $false }
  }
  $inside = Invoke-Git $Path @("rev-parse", "--is-inside-work-tree") -AllowFailure
  if ($inside.ExitCode -ne 0 -or ($inside.Output -join "").Trim() -ne "true") {
    return [ordered]@{ is_git = $false }
  }
  $head = ((Invoke-Git $Path @("rev-parse", "HEAD")).Output -join "").Trim()
  $branch = ((Invoke-Git $Path @("branch", "--show-current")).Output -join "").Trim()
  $status = @((Invoke-Git $Path @("status", "--porcelain", "--untracked-files=normal")).Output)
  $status = @($status | Where-Object { $_ -ne "" })
  $originResult = Invoke-Git $Path @("remote", "get-url", "origin") -AllowFailure
  $origin = if ($originResult.ExitCode -eq 0) { ($originResult.Output -join "").Trim() } else { $null }
  $upstreamResult = Invoke-Git $Path @("rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{upstream}") -AllowFailure
  $upstream = if ($upstreamResult.ExitCode -eq 0) { ($upstreamResult.Output -join "").Trim() } else { $null }
  $ahead = $null
  $behind = $null
  if ($upstream) {
    $counts = ((Invoke-Git $Path @("rev-list", "--left-right", "--count", "HEAD...$upstream")).Output -join "").Trim() -split "\s+"
    if ($counts.Count -eq 2) {
      $ahead = [int]$counts[0]
      $behind = [int]$counts[1]
    }
  }
  return [ordered]@{
    is_git = $true
    head = $head
    branch = $branch
    origin = $origin
    upstream = $upstream
    ahead = $ahead
    behind = $behind
    clean = ($status.Count -eq 0)
    status = $status
    inspected_at = [DateTimeOffset]::UtcNow.ToString("o")
  }
}

function Assert-ExportGitState([object]$Git) {
  if (-not $Git.is_git) {
    Write-Warning "This is not a Git repository. Transfer the project files separately and verify them on the target."
    return
  }
  if (-not $Git.clean -and -not $AllowDirtyGit) {
    throw "The Git worktree is not clean. Commit, push, and verify it first, or explicitly use -AllowDirtyGit."
  }
  $diverged = ($null -ne $Git.ahead -and ($Git.ahead -ne 0 -or $Git.behind -ne 0))
  $missingUpstream = ($Git.origin -and -not $Git.upstream)
  if (($diverged -or $missingUpstream) -and -not $AllowGitDivergence) {
    throw "Git is not proven synchronized with its upstream. Fetch/push first, or explicitly use -AllowGitDivergence."
  }
}

function Normalize-Remote([string]$Remote) {
  if (-not $Remote) { return "" }
  return ($Remote.Trim().TrimEnd('/').ToLowerInvariant() -replace '\.git$', '')
}

function Assert-ImportGitState([object]$ManifestGit, [object]$CurrentGit) {
  if (-not $ManifestGit.is_git) { return }
  if (-not $CurrentGit.is_git) { throw "The transfer was exported from Git, but the target is not a Git repository." }
  $headMismatch = ($ManifestGit.head -and $CurrentGit.head -ne $ManifestGit.head)
  $originMismatch = (
    $ManifestGit.origin -and
    (Normalize-Remote $ManifestGit.origin) -ne (Normalize-Remote $CurrentGit.origin)
  )
  if (($headMismatch -or $originMismatch) -and -not $AllowGitDivergence) {
    throw "The target Git origin or HEAD does not match the export manifest. Synchronize it first, or explicitly use -AllowGitDivergence."
  }
  if (-not $CurrentGit.clean -and -not $AllowDirtyGit) {
    throw "The target Git worktree is not clean. Resolve it first, or explicitly use -AllowDirtyGit."
  }
}

function Get-IndexRecords([string]$CodexRoot) {
  $path = Join-Path $CodexRoot "session_index.jsonl"
  $records = @{}
  if (-not (Test-Path -LiteralPath $path)) { return $records }
  foreach ($line in @(Get-Content -LiteralPath $path -Encoding UTF8)) {
    if (-not $line.Trim()) { continue }
    try {
      $record = $line | ConvertFrom-Json
      if ($record.id) { $records[[string]$record.id] = $record }
    }
    catch { Write-Warning "Ignored a malformed legacy index line in $path" }
  }
  return $records
}

function Get-SessionMeta([string]$Path) {
  foreach ($line in @(Get-Content -LiteralPath $Path -Encoding UTF8 -TotalCount 50)) {
    try {
      $record = $line | ConvertFrom-Json
      if ($record.type -eq "session_meta") { return $record }
    }
    catch { }
  }
  return $null
}

function Get-SessionCatalog([string]$CodexRoot) {
  $result = @()
  foreach ($folderName in @("sessions", "archived_sessions")) {
    $folder = Join-Path $CodexRoot $folderName
    if (-not (Test-Path -LiteralPath $folder)) { continue }
    foreach ($file in @(Get-ChildItem -LiteralPath $folder -Recurse -File -Filter "rollout-*.jsonl")) {
      $meta = Get-SessionMeta $file.FullName
      if (-not $meta) { continue }
      $id = if ($meta.payload.id) { [string]$meta.payload.id } else { [string]$meta.payload.session_id }
      if (-not $id) { continue }
      $result += [pscustomobject]@{
        Id = $id
        Path = $file.FullName
        Meta = $meta
        Cwd = [string]$meta.payload.cwd
        Archived = ($folderName -eq "archived_sessions")
      }
    }
  }
  return @($result)
}

function Sanitize-Text([string]$Text, [string]$Repo) {
  if ($null -eq $Text) { return "" }
  $value = $Text
  $repoVariants = @($Repo, ($Repo -replace '\\', '/')) | Select-Object -Unique
  foreach ($variant in $repoVariants) {
    if ($variant) {
      $value = [regex]::Replace($value, [regex]::Escape($variant), $projectToken, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }
  }
  $profile = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
  if ($profile) {
    foreach ($variant in @($profile, ($profile -replace '\\', '/')) | Select-Object -Unique) {
      $value = [regex]::Replace($value, [regex]::Escape($variant), $profileToken, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }
  }
  $singleLine = [System.Text.RegularExpressions.RegexOptions]::Singleline
  $ignoreCase = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
  $value = [regex]::Replace($value, '-----BEGIN [^-\r\n]*PRIVATE KEY-----.*?-----END [^-\r\n]*PRIVATE KEY-----', '[REDACTED PRIVATE KEY]', $singleLine -bor $ignoreCase)
  $value = [regex]::Replace($value, '\b(?:sk|rk|pk)-(?:proj-)?[A-Za-z0-9_-]{16,}\b', '[REDACTED API KEY]')
  $value = [regex]::Replace($value, '\bgh[pousr]_[A-Za-z0-9_]{20,}\b', '[REDACTED GITHUB TOKEN]')
  $value = [regex]::Replace($value, '\bAKIA[0-9A-Z]{16}\b', '[REDACTED AWS ACCESS KEY]')
  $value = [regex]::Replace($value, '\bBearer\s+[A-Za-z0-9._~+/=-]{16,}\b', 'Bearer [REDACTED TOKEN]', $ignoreCase)
  $value = [regex]::Replace($value, '(https?://[^\s/:@]+:)[^\s@]+@', '$1[REDACTED]@', $ignoreCase)
  $value = [regex]::Replace($value, 'ssh-(?:ed25519|rsa)\s+[A-Za-z0-9+/=]{40,}', 'ssh-key [REDACTED PUBLIC KEY]', $ignoreCase)
  $value = [regex]::Replace($value, '\b(?!127\.0\.0\.1\b)(?:\d{1,3}\.){3}\d{1,3}\b', '[REDACTED IP]')
  return $value
}

function Get-MessageText([object[]]$Content, [string]$Repo) {
  $parts = @(
    $Content |
      Where-Object { $_.type -in @("input_text", "output_text", "text") } |
      ForEach-Object { Sanitize-Text ([string]$_.text) $Repo } |
      Where-Object { $_.Trim() }
  )
  return ($parts -join "`n")
}

function Test-IgnoredUserMessage([string]$Message) {
  $trimmed = $Message.TrimStart()
  foreach ($prefix in $ignoredUserPrefixes) {
    if ($trimmed.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
  }
  return $false
}

function Export-PortableSession([object]$CatalogItem, [string]$Title, [string]$Repo, [string]$OutputPath) {
  $sourceLines = @(Get-Content -LiteralPath $CatalogItem.Path -Encoding UTF8)
  $meta = $null
  $lastContext = $null
  $lastTaskStarted = $null
  $output = [System.Collections.Generic.List[string]]::new()
  $turnBuffer = $null
  $turnOpen = $false
  $turnId = $null
  $turnStart = $null
  $firstAssistant = $null
  $turnMessageCount = 0
  $turnUsers = 0
  $turnAgents = 0
  $turnStartRole = $null
  $turns = 0
  $userStartedTurns = 0
  $assistantStartedTurns = 0
  $users = 0
  $agents = 0
  $trailingMessagesSkipped = 0
  $firstUserMessage = ""
  $lastCompleted = $null
  $sourceModel = $null
  $sourceEffort = $null

  foreach ($line in $sourceLines) {
    $record = $line | ConvertFrom-Json
    if ($record.type -eq "session_meta" -and -not $meta) {
      $meta = $record
      continue
    }
    if ($record.type -eq "turn_context") {
      $lastContext = $record.payload
      if ($lastContext.model) { $sourceModel = [string]$lastContext.model }
      if ($lastContext.effort) { $sourceEffort = [string]$lastContext.effort }
      continue
    }
    if ($record.type -eq "event_msg" -and $record.payload.type -eq "task_started") {
      $lastTaskStarted = $record.payload
      continue
    }
    if ($record.type -ne "response_item" -or $record.payload.type -ne "message") { continue }
    $role = [string]$record.payload.role
    if ($role -notin @("user", "assistant")) { continue }
    $message = Get-MessageText @($record.payload.content) $Repo
    if (-not $message.Trim()) { continue }
    if ($role -eq "user" -and (Test-IgnoredUserMessage $message)) { continue }
    $timestamp = [string]$record.timestamp

    if (-not $turnOpen) {
      $turnOpen = $true
      $turnBuffer = [System.Collections.Generic.List[string]]::new()
      $turnId = [guid]::NewGuid().ToString()
      $turnStart = [DateTimeOffset]::Parse($timestamp)
      $firstAssistant = $null
      $turnMessageCount = 0
      $turnUsers = 0
      $turnAgents = 0
      $turnStartRole = $role
      $window = if ($lastTaskStarted -and $lastTaskStarted.model_context_window) { [int64]$lastTaskStarted.model_context_window } else { 258400 }
      $taskStarted = [ordered]@{
        timestamp = $timestamp
        type = "event_msg"
        payload = [ordered]@{
          type = "task_started"
          turn_id = $turnId
          started_at = $turnStart.ToUnixTimeSeconds()
          model_context_window = $window
          collaboration_mode_kind = "default"
        }
      }
      $model = if ($lastContext -and $lastContext.model) { [string]$lastContext.model } else { "" }
      $effort = if ($lastContext -and $lastContext.effort) { [string]$lastContext.effort } else { "medium" }
      $summary = if ($lastContext -and $lastContext.summary) { [string]$lastContext.summary } else { "auto" }
      $timezone = if ($lastContext -and $lastContext.timezone) { [string]$lastContext.timezone } else { [System.TimeZoneInfo]::Local.Id }
      $turnContext = [ordered]@{
        timestamp = $timestamp
        type = "turn_context"
        payload = [ordered]@{
          turn_id = $turnId
          cwd = $projectToken
          workspace_roots = @($projectToken)
          current_date = $turnStart.ToString("yyyy-MM-dd")
          timezone = $timezone
          approval_policy = "on-request"
          approvals_reviewer = "user"
          sandbox_policy = [ordered]@{ type = "read-only" }
          permission_profile = [ordered]@{ type = "disabled" }
          model = $model
          collaboration_mode = [ordered]@{ mode = "default" }
          multi_agent_version = "disabled"
          realtime_active = $false
          effort = $effort
          summary = $summary
        }
      }
      $turnBuffer.Add((ConvertTo-JsonLine $taskStarted))
      $turnBuffer.Add((ConvertTo-JsonLine $turnContext))
    }

    $portableContentType = if ($role -eq "user") { "input_text" } else { "output_text" }
    $portablePayload = [ordered]@{
      type = "message"
      role = $role
      content = @([ordered]@{ type = $portableContentType; text = $message })
    }
    if ($record.payload.id) { $portablePayload["id"] = [string]$record.payload.id }
    if ($role -eq "assistant") {
      $phase = if ($record.payload.phase) { [string]$record.payload.phase } else { "commentary" }
      $portablePayload["phase"] = $phase
      $assistantTime = [DateTimeOffset]::Parse($timestamp)
      if ($null -eq $firstAssistant) { $firstAssistant = $assistantTime }
      $agentEvent = [ordered]@{
        timestamp = $timestamp
        type = "event_msg"
        payload = [ordered]@{ type = "agent_message"; message = $message; phase = $phase; memory_citation = $null }
      }
      $turnBuffer.Add((ConvertTo-JsonLine $agentEvent))
      $turnBuffer.Add((ConvertTo-JsonLine ([ordered]@{ timestamp = $timestamp; type = "response_item"; payload = $portablePayload })))
      $turnAgents++
      $turnMessageCount++
      if ($phase -eq "final_answer") {
        $taskComplete = [ordered]@{
          timestamp = $timestamp
          type = "event_msg"
          payload = [ordered]@{
            type = "task_complete"
            turn_id = $turnId
            last_agent_message = $message
            completed_at = $assistantTime.ToUnixTimeSeconds()
            duration_ms = [int64][Math]::Max(0, ($assistantTime - $turnStart).TotalMilliseconds)
            time_to_first_token_ms = [int64][Math]::Max(0, ($firstAssistant - $turnStart).TotalMilliseconds)
          }
        }
        $turnBuffer.Add((ConvertTo-JsonLine $taskComplete))
        foreach ($bufferLine in $turnBuffer) { $output.Add($bufferLine) }
        $turns++
        if ($turnStartRole -eq "user") { $userStartedTurns++ } else { $assistantStartedTurns++ }
        $users += $turnUsers
        $agents += $turnAgents
        $lastCompleted = $assistantTime
        $turnOpen = $false
        $turnBuffer = $null
        $turnId = $null
        $turnStart = $null
        $firstAssistant = $null
        $turnUsers = 0
        $turnAgents = 0
        $turnStartRole = $null
        $lastContext = $null
        $lastTaskStarted = $null
      }
      continue
    }

    if (-not $firstUserMessage) { $firstUserMessage = $message }
    $turnBuffer.Add((ConvertTo-JsonLine ([ordered]@{ timestamp = $timestamp; type = "response_item"; payload = $portablePayload })))
    $userEvent = [ordered]@{
      timestamp = $timestamp
      type = "event_msg"
      payload = [ordered]@{ type = "user_message"; message = $message; images = @(); local_images = @(); text_elements = @() }
    }
    $turnBuffer.Add((ConvertTo-JsonLine $userEvent))
    $turnUsers++
    $turnMessageCount++
  }

  if ($turnOpen) { $trailingMessagesSkipped = $turnMessageCount }
  if (-not $meta) { throw "Session $($CatalogItem.Id) has no session_meta record." }
  if ($turns -eq 0) { throw "Session $($CatalogItem.Id) has no completed, portable turns. Pause it at a stable point and retry." }

  $metaTime = [DateTimeOffset]::Parse([string]$meta.timestamp)
  if ($null -eq $lastCompleted) { $lastCompleted = $metaTime }
  $portableTitle = Sanitize-Text $Title $Repo
  if ($portableTitle -eq $CatalogItem.Id -and $firstUserMessage) {
    $firstLine = ($firstUserMessage -split "\r?\n")[0].Trim()
    $portableTitle = if ($firstLine.Length -gt 120) { $firstLine.Substring(0, 120) } else { $firstLine }
  }
  $portableMeta = [ordered]@{
    timestamp = $metaTime.ToString("o")
    type = "session_meta"
    payload = [ordered]@{
      id = $CatalogItem.Id
      session_id = $CatalogItem.Id
      timestamp = $metaTime.ToString("o")
      cwd = $projectToken
      originator = "Codex Desktop"
      source = if ($meta.payload.source) { [string]$meta.payload.source } else { "vscode" }
      cli_version = [string]$meta.payload.cli_version
      model_provider = if ($meta.payload.model_provider) { [string]$meta.payload.model_provider } else { "openai" }
      history_mode = [string]$meta.payload.history_mode
      portable_export = [ordered]@{
        format_version = 2
        normalized_render_events = $true
        label = $portableTitle
        notice = "Sanitized visible-message export. System/developer instructions, reasoning, tool calls, tool outputs, runtime secrets, and images are excluded."
      }
    }
  }
  $finalOutput = [System.Collections.Generic.List[string]]::new()
  $finalOutput.Add((ConvertTo-JsonLine $portableMeta))
  foreach ($outputLine in $output) { $finalOutput.Add($outputLine) }
  Write-Utf8Lines $OutputPath $finalOutput

  $preview = if ($firstUserMessage.Length -gt 1000) { $firstUserMessage.Substring(0, 1000) } else { $firstUserMessage }
  return [ordered]@{
    id = $CatalogItem.Id
    title = $portableTitle
    file = "sessions/$([System.IO.Path]::GetFileName($OutputPath))"
    date = $metaTime.ToString("yyyy-MM-dd")
    created_at = $metaTime.ToUnixTimeSeconds()
    created_at_ms = $metaTime.ToUnixTimeMilliseconds()
    updated_at = $lastCompleted.ToUnixTimeSeconds()
    updated_at_ms = $lastCompleted.ToUnixTimeMilliseconds()
    turns = $turns
    user_started_turns = $userStartedTurns
    assistant_started_turns = $assistantStartedTurns
    user_messages = $users
    agent_messages = $agents
    messages = ($users + $agents)
    records = $finalOutput.Count
    trailing_incomplete_messages_skipped = $trailingMessagesSkipped
    first_user_message = $preview
    source = if ($meta.payload.source) { [string]$meta.payload.source } else { "vscode" }
    model_provider = if ($meta.payload.model_provider) { [string]$meta.payload.model_provider } else { "openai" }
    cli_version = [string]$meta.payload.cli_version
    model = $sourceModel
    reasoning_effort = $sourceEffort
    sha256 = (Get-FileHash -LiteralPath $OutputPath -Algorithm SHA256).Hash.ToLowerInvariant()
  }
}

function Get-PythonCommand {
  foreach ($candidate in @("python", "python3", "py")) {
    $command = Get-Command $candidate -ErrorAction SilentlyContinue
    if (-not $command) { continue }
    $prefix = if ($candidate -eq "py") { @("-3") } else { @() }
    $arguments = @($prefix) + @("-c", "import sqlite3; print('ok')")
    $test = @(& $command.Source @arguments 2>&1)
    if ($LASTEXITCODE -eq 0 -and ($test -join "").Trim() -eq "ok") {
      return [pscustomobject]@{ Command = $command.Source; Prefix = $prefix }
    }
  }
  return $null
}

function Invoke-RegistrationHelper([string]$Operation, [object[]]$Items, [string]$CodexRoot) {
  $python = Get-PythonCommand
  if (-not $python) { throw "Python 3 with sqlite3 is required to inspect/register current Codex Desktop threads." }
  $helper = Join-Path $PSScriptRoot "register-codex-threads.py"
  if (-not (Test-Path -LiteralPath $helper)) { throw "Missing helper: $helper" }
  $inputPath = [System.IO.Path]::GetTempFileName()
  try {
    Write-Utf8Text $inputPath (ConvertTo-Json -InputObject ([object[]]@($Items)) -Depth 20)
    $arguments = @($python.Prefix) + @($helper, "--mode", $Operation, "--codex-home", $CodexRoot, "--input", $inputPath)
    $output = @(& $python.Command @arguments 2>&1)
    if ($LASTEXITCODE -ne 0) { throw "Codex SQLite registration failed: $($output -join [Environment]::NewLine)" }
    return (($output -join [Environment]::NewLine) | ConvertFrom-Json)
  }
  finally {
    Remove-Item -LiteralPath $inputPath -Force -ErrorAction SilentlyContinue
  }
}

function Get-ExistingSessionIds([string]$CodexRoot) {
  $ids = New-Object 'System.Collections.Generic.HashSet[string]'
  foreach ($item in @(Get-SessionCatalog $CodexRoot)) { [void]$ids.Add([string]$item.Id) }
  foreach ($id in (Get-IndexRecords $CodexRoot).Keys) { [void]$ids.Add([string]$id) }
  return ,$ids
}

function Read-TransferManifest([string]$Path) {
  $manifestPath = Join-Path $Path "manifest.json"
  if (-not (Test-Path -LiteralPath $manifestPath)) { throw "Transfer manifest not found: $manifestPath" }
  $manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
  if ($manifest.format -ne "codex-project-transfer" -or [int]$manifest.format_version -ne 2) {
    throw "Unsupported transfer manifest. Expected codex-project-transfer format version 2."
  }
  return $manifest
}

function Measure-PortableSession([string]$Path) {
  $records = 0
  $turns = 0
  $users = 0
  $agents = 0
  $badEncoding = 0
  $mojibakeMarkers = @(
    (-join @([char]0x00E2, [char]0x20AC, [char]0x2122)),
    (-join @([char]0x00E2, [char]0x20AC, [char]0x0153)),
    (-join @([char]0x00E2, [char]0x20AC, [char]0x201D))
  )
  foreach ($line in @(Get-Content -LiteralPath $Path -Encoding UTF8)) {
    $record = $line | ConvertFrom-Json
    $records++
    if ($record.type -eq "event_msg" -and $record.payload.type -eq "task_complete") { $turns++ }
    if ($record.type -eq "event_msg" -and $record.payload.type -eq "user_message") { $users++ }
    if ($record.type -eq "event_msg" -and $record.payload.type -eq "agent_message") { $agents++ }
    $hasMojibake = $line.Contains([char]0xFFFD)
    foreach ($marker in $mojibakeMarkers) {
      if ($line.Contains($marker)) { $hasMojibake = $true; break }
    }
    if ($hasMojibake) { $badEncoding++ }
  }
  return [pscustomobject]@{ Records = $records; Turns = $turns; Users = $users; Agents = $agents; EncodingWarnings = $badEncoding }
}

function New-RegistrationItem([object]$Session, [string]$Destination, [string]$Repo, [object]$Git) {
  return [ordered]@{
    id = [string]$Session.id
    rollout_path = $Destination
    created_at = [int64]$Session.created_at
    updated_at = [int64]$Session.updated_at
    created_at_ms = [int64]$Session.created_at_ms
    updated_at_ms = [int64]$Session.updated_at_ms
    source = [string]$Session.source
    model_provider = [string]$Session.model_provider
    cwd = $Repo
    title = [string]$Session.title
    preview = [string]$Session.first_user_message
    first_user_message = [string]$Session.first_user_message
    cli_version = [string]$Session.cli_version
    model = [string]$Session.model
    reasoning_effort = [string]$Session.reasoning_effort
    git_sha = if ($Git.is_git) { [string]$Git.head } else { $null }
    git_branch = if ($Git.is_git) { [string]$Git.branch } else { $null }
    git_origin_url = if ($Git.is_git) { [string]$Git.origin } else { $null }
  }
}

function Test-PackageFiles([object]$Manifest, [string]$Path) {
  foreach ($session in @($Manifest.sessions)) {
    $source = Join-Path $Path ([string]$session.file -replace '/', [System.IO.Path]::DirectorySeparatorChar)
    if (-not (Test-Path -LiteralPath $source)) { throw "Missing packaged session: $source" }
    $hash = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($hash -ne [string]$session.sha256) { throw "SHA-256 mismatch for packaged session $($session.id)" }
    $measure = Measure-PortableSession $source
    if ($measure.Records -ne [int]$session.records -or $measure.Turns -ne [int]$session.turns -or $measure.Users -ne [int]$session.user_messages -or $measure.Agents -ne [int]$session.agent_messages) {
      throw "Record-count validation failed for packaged session $($session.id)"
    }
  }
}

function Export-Transfer {
  Assert-ExportGitState $git
  if (-not (Test-Path -LiteralPath $CodexHome)) { throw "Codex home does not exist: $CodexHome" }
  if (Test-Path -LiteralPath $package) { throw "Package path already exists; refusing to overwrite it: $package" }
  $catalog = @(Get-SessionCatalog $CodexHome)
  $selected = @()
  if ($SessionId -and $SessionId.Count) {
    foreach ($id in $SessionId) {
      $matches = @($catalog | Where-Object { $_.Id -eq $id } | Sort-Object Archived)
      if (-not $matches.Count) { throw "Codex session not found: $id" }
      $selected += $matches[0]
    }
  }
  else {
    $selected = @($catalog | Where-Object { Test-PathWithin $_.Cwd $repo })
  }
  if (-not $selected.Count) { throw "No Codex sessions were found for this project. Pass -SessionId explicitly if a task used a worktree or different cwd." }
  $index = Get-IndexRecords $CodexHome
  $staging = "$package.tmp-$PID-$([guid]::NewGuid().ToString('N'))"
  $sessionDirectory = Join-Path $staging "sessions"
  New-Item -ItemType Directory -Path $sessionDirectory -Force | Out-Null
  try {
    $manifestSessions = @()
    foreach ($item in $selected) {
      $title = if ($index.ContainsKey($item.Id) -and $index[$item.Id].thread_name) { [string]$index[$item.Id].thread_name } else { [string]$item.Id }
      $outputPath = Join-Path $sessionDirectory ([System.IO.Path]::GetFileName($item.Path))
      $manifestSessions += Export-PortableSession $item $title $repo $outputPath
    }
    $manifest = [ordered]@{
      format = "codex-project-transfer"
      format_version = 2
      created_at = [DateTimeOffset]::UtcNow.ToString("o")
      project = [ordered]@{
        name = Split-Path $repo -Leaf
        path_token = $projectToken
        git = $git
      }
      security = [ordered]@{
        sanitized_visible_messages_only = $true
        requires_manual_secret_review = $true
        excluded = @("system and developer instructions", "reasoning", "tool calls and outputs", "runtime metadata", "images and local attachments", "credentials")
      }
      sessions = $manifestSessions
    }
    Write-Utf8Text (Join-Path $staging "manifest.json") ($manifest | ConvertTo-Json -Depth 100)
    Test-PackageFiles $manifest $staging
    Move-Item -LiteralPath $staging -Destination $package
  }
  catch {
    if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Recurse -Force }
    throw
  }
  Write-Host "Created portable transfer package: $package"
  @($manifestSessions) | ForEach-Object { [pscustomobject]$_ } | Select-Object id, title, turns, messages, trailing_incomplete_messages_skipped | Format-Table -AutoSize
  Write-Warning "Review the package for secrets before sharing it. Do not commit it unless that is an explicit, reviewed decision."
}

function Import-Transfer {
  $manifest = Read-TransferManifest $package
  Test-PackageFiles $manifest $package
  Assert-ImportGitState $manifest.project.git $git
  New-Item -ItemType Directory -Path $CodexHome -Force | Out-Null
  $existingIds = Get-ExistingSessionIds $CodexHome
  $plans = @()
  foreach ($session in @($manifest.sessions)) {
    $date = [DateTimeOffset]::FromUnixTimeSeconds([int64]$session.created_at)
    $destinationDirectory = Join-Path $CodexHome "sessions"
    $destinationDirectory = Join-Path $destinationDirectory $date.ToString("yyyy")
    $destinationDirectory = Join-Path $destinationDirectory $date.ToString("MM")
    $destinationDirectory = Join-Path $destinationDirectory $date.ToString("dd")
    $source = Join-Path $package ([string]$session.file -replace '/', [System.IO.Path]::DirectorySeparatorChar)
    $destination = Join-Path $destinationDirectory ([System.IO.Path]::GetFileName($source))
    $registration = New-RegistrationItem $session $destination $repo $manifest.project.git
    $plans += [pscustomobject]@{ Session = $session; Source = $source; Destination = $destination; Registration = $registration; Skip = $existingIds.Contains([string]$session.id) }
  }
  $registrations = @($plans | Where-Object { -not $_.Skip } | ForEach-Object { $_.Registration })
  $databaseCheck = $null
  if (-not $SkipSqliteRegistration -and $registrations.Count) {
    $databaseCheck = Invoke-RegistrationHelper "check" $registrations $CodexHome
    $databaseIds = @($databaseCheck.existing_ids)
    foreach ($plan in $plans) {
      if ($databaseIds -contains [string]$plan.Session.id) { $plan.Skip = $true }
    }
    $registrations = @($plans | Where-Object { -not $_.Skip } | ForEach-Object { $_.Registration })
  }
  $createdFiles = @()
  try {
    $escapedRepo = ConvertTo-Json $repo -Compress
    $escapedRepo = $escapedRepo.Substring(1, $escapedRepo.Length - 2)
    $profile = if ($env:USERPROFILE) { $env:USERPROFILE } else { $HOME }
    $escapedProfile = ConvertTo-Json $profile -Compress
    $escapedProfile = $escapedProfile.Substring(1, $escapedProfile.Length - 2)
    foreach ($plan in @($plans | Where-Object { -not $_.Skip })) {
      if (Test-Path -LiteralPath $plan.Destination) { throw "Destination appeared during import; refusing to overwrite it: $($plan.Destination)" }
      New-Item -ItemType Directory -Path (Split-Path $plan.Destination -Parent) -Force | Out-Null
      $content = Get-Content -LiteralPath $plan.Source -Raw -Encoding UTF8
      $content = $content.Replace($projectToken, $escapedRepo).Replace($profileToken, $escapedProfile)
      $temporary = "$($plan.Destination).transfer-tmp-$PID"
      Write-Utf8Text $temporary $content
      $measure = Measure-PortableSession $temporary
      if ($measure.Records -ne [int]$plan.Session.records -or $measure.Turns -ne [int]$plan.Session.turns -or $measure.Users -ne [int]$plan.Session.user_messages -or $measure.Agents -ne [int]$plan.Session.agent_messages) {
        Remove-Item -LiteralPath $temporary -Force
        throw "Imported transcript validation failed for $($plan.Session.id)"
      }
      Move-Item -LiteralPath $temporary -Destination $plan.Destination
      $createdFiles += $plan.Destination
    }
    $registrationResult = $null
    if (-not $SkipSqliteRegistration -and $registrations.Count) {
      $registrationResult = Invoke-RegistrationHelper "register" $registrations $CodexHome
    }
  }
  catch {
    foreach ($created in $createdFiles) { Remove-Item -LiteralPath $created -Force -ErrorAction SilentlyContinue }
    throw
  }

  $indexPath = Join-Path $CodexHome "session_index.jsonl"
  $indexIds = (Get-IndexRecords $CodexHome).Keys
  foreach ($plan in @($plans | Where-Object { -not $_.Skip })) {
    if ($indexIds -contains [string]$plan.Session.id) { continue }
    $entry = [ordered]@{ id = [string]$plan.Session.id; thread_name = [string]$plan.Session.title; updated_at = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$plan.Session.updated_at_ms).ToString("o") }
    [System.IO.File]::AppendAllText($indexPath, (ConvertTo-JsonLine $entry) + [Environment]::NewLine, $utf8NoBom)
  }
  $plans | ForEach-Object {
    [pscustomobject]@{ Id = $_.Session.id; Title = $_.Session.title; Result = if ($_.Skip) { "SkippedExisting" } else { "Imported" }; Path = if ($_.Skip) { "" } else { $_.Destination } }
  } | Format-Table -AutoSize
  if ($registrationResult -and $registrationResult.backup) { Write-Host "Codex state backup: $($registrationResult.backup)" }
  Write-Host "Import complete. Run -Mode Verify, then fully restart Codex Desktop."
}

function Verify-Transfer {
  $manifest = Read-TransferManifest $package
  Test-PackageFiles $manifest $package
  Assert-ImportGitState $manifest.project.git $git
  $catalog = @(Get-SessionCatalog $CodexHome)
  $index = Get-IndexRecords $CodexHome
  $registrations = @()
  $results = @()
  foreach ($session in @($manifest.sessions)) {
    $matches = @($catalog | Where-Object { $_.Id -eq [string]$session.id })
    if (-not $matches.Count) {
      $results += [pscustomobject]@{ Id = $session.id; File = "Missing"; Turns = 0; ExpectedTurns = [int]$session.turns; Messages = 0; ExpectedMessages = [int]$session.messages; LegacyIndex = $index.ContainsKey([string]$session.id); EncodingWarnings = 0 }
      continue
    }
    $measure = Measure-PortableSession $matches[0].Path
    $results += [pscustomobject]@{
      Id = $session.id
      File = "Present"
      Turns = $measure.Turns
      ExpectedTurns = [int]$session.turns
      Messages = ($measure.Users + $measure.Agents)
      ExpectedMessages = [int]$session.messages
      LegacyIndex = $index.ContainsKey([string]$session.id)
      EncodingWarnings = $measure.EncodingWarnings
    }
    $registrations += New-RegistrationItem $session $matches[0].Path $repo $manifest.project.git
  }
  $database = $null
  $dbExisting = @()
  if (-not $SkipSqliteRegistration -and $registrations.Count) {
    $database = Invoke-RegistrationHelper "check" $registrations $CodexHome
    $dbExisting = @($database.existing_ids)
  }
  foreach ($result in $results) {
    $result | Add-Member -NotePropertyName CurrentDatabase -NotePropertyValue ($dbExisting -contains [string]$result.Id)
  }
  $results | Format-Table -AutoSize
  $failed = @($results | Where-Object {
    $_.File -ne "Present" -or
    $_.Turns -ne $_.ExpectedTurns -or
    $_.Messages -ne $_.ExpectedMessages -or
    (-not $_.LegacyIndex) -or
    ((-not $SkipSqliteRegistration) -and $database.database -and (-not $_.CurrentDatabase))
  })
  if ($failed.Count) { throw "Static transfer verification failed for $($failed.Count) session(s)." }
  if (@($results | Where-Object { $_.EncodingWarnings -gt 0 }).Count) {
    Write-Warning "Potential mojibake markers were found. Ask Codex to inspect the first and last rendered turns before relying on the chats."
  }
  Write-Host "Static verification passed. Ask Codex to read each imported task and confirm non-empty items, then restart Desktop."
}

$repo = (Resolve-Path -LiteralPath $RepoPath).Path
$package = Get-FullPath $PackagePath
$CodexHome = Get-FullPath $CodexHome
$git = Get-GitSnapshot $repo

switch ($Mode) {
  "Export" { Export-Transfer }
  "Import" { Import-Transfer }
  "Verify" { Verify-Transfer }
}
