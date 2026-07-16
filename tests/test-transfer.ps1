$ErrorActionPreference = "Stop"

function Assert-Equal([object]$Actual, [object]$Expected, [string]$Label) {
  if ($Actual -ne $Expected) {
    throw "$Label expected '$Expected' but found '$Actual'."
  }
}

function Invoke-GitChecked([string]$Repo, [string[]]$Arguments) {
  $output = @(& git -C $Repo @Arguments 2>&1)
  if ($LASTEXITCODE -ne 0) {
    throw "git $($Arguments -join ' ') failed: $($output -join [Environment]::NewLine)"
  }
}

$projectRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$transferScript = Join-Path $projectRoot "skill\transfer-codex-project\scripts\codex-project-transfer.ps1"
$fixtureScript = Join-Path $PSScriptRoot "create-fixture.py"
$python = (Get-Command python -ErrorAction Stop).Source
$temporaryBase = [System.IO.Path]::GetTempPath().TrimEnd('\', '/')
$testRoot = Join-Path $temporaryBase ("codex-project-transfer-test-" + [guid]::NewGuid().ToString("N"))
$repo = Join-Path $testRoot "project"
$sourceHome = Join-Path $testRoot "source-codex-home"
$targetHome = Join-Path $testRoot "target-codex-home"
$package = Join-Path $testRoot "package"
$passed = $false

try {
  New-Item -ItemType Directory -Path $repo -Force | Out-Null
  Invoke-GitChecked $repo @("init", "--initial-branch=main")
  Invoke-GitChecked $repo @("config", "user.name", "Synthetic Test")
  Invoke-GitChecked $repo @("config", "user.email", "synthetic@example.invalid")
  [System.IO.File]::WriteAllText(
    (Join-Path $repo "PROJECT.md"),
    "Synthetic project fixture.",
    [System.Text.UTF8Encoding]::new($false)
  )
  Invoke-GitChecked $repo @("add", "PROJECT.md")
  Invoke-GitChecked $repo @("commit", "-m", "Create synthetic project")

  $fixtureOutput = @(& $python $fixtureScript create --repo $repo --source-home $sourceHome --target-home $targetHome 2>&1)
  if ($LASTEXITCODE -ne 0) { throw "Fixture creation failed: $($fixtureOutput -join [Environment]::NewLine)" }
  $fixture = ($fixtureOutput -join [Environment]::NewLine) | ConvertFrom-Json

  & $transferScript -Mode Export -RepoPath $repo -PackagePath $package -CodexHome $sourceHome | Out-Host
  $manifest = Get-Content -LiteralPath (Join-Path $package "manifest.json") -Raw -Encoding UTF8 | ConvertFrom-Json
  Assert-Equal $manifest.format "codex-project-transfer" "Manifest format"
  Assert-Equal ([int]$manifest.format_version) 2 "Manifest format version"
  Assert-Equal @($manifest.sessions).Count 1 "Manifest session count"
  $session = @($manifest.sessions)[0]
  Assert-Equal $session.id $fixture.session_id "Session id"
  Assert-Equal $session.title $fixture.title "Session title"
  Assert-Equal ([int]$session.turns) ([int]$fixture.expected_turns) "Completed turns"
  Assert-Equal ([int]$session.messages) ([int]$fixture.expected_messages) "Completed messages"
  Assert-Equal ([int]$session.user_messages) ([int]$fixture.expected_user_messages) "User messages"
  Assert-Equal ([int]$session.agent_messages) ([int]$fixture.expected_agent_messages) "Agent messages"
  Assert-Equal ([int]$session.user_started_turns) ([int]$fixture.expected_user_started_turns) "User-started turns"
  Assert-Equal ([int]$session.assistant_started_turns) ([int]$fixture.expected_assistant_started_turns) "Assistant-started turns"
  Assert-Equal ([int]$session.trailing_incomplete_messages_skipped) ([int]$fixture.expected_trailing_skipped) "Skipped trailing messages"

  & $transferScript -Mode Import -RepoPath $repo -PackagePath $package -CodexHome $targetHome | Out-Host
  & $transferScript -Mode Verify -RepoPath $repo -PackagePath $package -CodexHome $targetHome | Out-Host

  $checkOutput = @(& $python $fixtureScript check --target-home $targetHome --session-id $fixture.session_id 2>&1)
  if ($LASTEXITCODE -ne 0) { throw "Fixture inspection failed: $($checkOutput -join [Environment]::NewLine)" }
  $check = ($checkOutput -join [Environment]::NewLine) | ConvertFrom-Json
  Assert-Equal ([int]$check.database_rows) 1 "SQLite rows after import"
  Assert-Equal ([int]$check.index_entries) 1 "Legacy index entries after import"
  Assert-Equal ([int]$check.transcript_files) 1 "Transcript files after import"
  Assert-Equal ([int]$check.turns) ([int]$fixture.expected_turns) "Imported turns"
  Assert-Equal ([int]$check.user_messages) ([int]$fixture.expected_user_messages) "Imported user messages"
  Assert-Equal ([int]$check.agent_messages) ([int]$fixture.expected_agent_messages) "Imported agent messages"
  Assert-Equal ([int]$check.encoding_warnings) 0 "Encoding warnings"

  & $transferScript -Mode Import -RepoPath $repo -PackagePath $package -CodexHome $targetHome | Out-Host
  $secondCheckOutput = @(& $python $fixtureScript check --target-home $targetHome --session-id $fixture.session_id 2>&1)
  if ($LASTEXITCODE -ne 0) { throw "Second fixture inspection failed: $($secondCheckOutput -join [Environment]::NewLine)" }
  $secondCheck = ($secondCheckOutput -join [Environment]::NewLine) | ConvertFrom-Json
  Assert-Equal ([int]$secondCheck.database_rows) 1 "SQLite rows after duplicate import"
  Assert-Equal ([int]$secondCheck.index_entries) 1 "Legacy index entries after duplicate import"
  Assert-Equal ([int]$secondCheck.transcript_files) 1 "Transcript files after duplicate import"
  Assert-Equal @(Get-ChildItem -LiteralPath $targetHome -File -Filter "*.transfer-backup-*").Count 1 "SQLite backup count"

  $passed = $true
  Write-Host "Synthetic end-to-end transfer test passed."
}
finally {
  if ($passed -and (Test-Path -LiteralPath $testRoot)) {
    $resolved = (Resolve-Path -LiteralPath $testRoot).Path
    $temp = (Resolve-Path -LiteralPath $temporaryBase).Path
    $leaf = Split-Path $resolved -Leaf
    if (-not $resolved.StartsWith($temp, [System.StringComparison]::OrdinalIgnoreCase) -or -not $leaf.StartsWith("codex-project-transfer-test-")) {
      throw "Refusing unsafe test cleanup: $resolved"
    }
    Remove-Item -LiteralPath $resolved -Recurse -Force
  }
  elseif (-not $passed) {
    Write-Warning "Synthetic test artifacts were retained for diagnosis at $testRoot"
  }
}
