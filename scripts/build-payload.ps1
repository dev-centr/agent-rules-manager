<#
.SYNOPSIS
  Stage dist/payload from release builds of the D engine and the Tauri desktop app.
#>
[CmdletBinding()]
param(
  [switch]$SkipEngine,
  [switch]$SkipDesktop
)
$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent $PSScriptRoot
$payload = Join-Path $repo "dist\payload"
New-Item -ItemType Directory -Force -Path (Join-Path $payload "engine") | Out-Null

Push-Location $repo
try {
  if (-not $SkipEngine) {
    & dub build --build=release --compiler=ldc2
    if ($LASTEXITCODE -ne 0) { throw "dub build failed" }
  }
  if (-not $SkipDesktop) {
    Push-Location (Join-Path $repo "desktop")
    try {
      & pnpm.cmd install --no-frozen-lockfile
      if ($LASTEXITCODE -ne 0) { throw "pnpm install failed" }
      & pnpm.cmd build
      if ($LASTEXITCODE -ne 0) { throw "pnpm build failed" }
      & cargo tauri build --no-bundle
      if ($LASTEXITCODE -ne 0) { throw "cargo tauri build failed" }
    } finally { Pop-Location }
  }
} finally { Pop-Location }

$target = if ($env:CARGO_TARGET_DIR) { $env:CARGO_TARGET_DIR } else { Join-Path $repo "desktop\src-tauri\target" }
$app = Join-Path $target "release\agent-rules-manager-desktop.exe"
$engine = Join-Path $repo "agent-rules.exe"
foreach ($f in @($app, $engine)) {
  if (-not (Test-Path $f)) { throw "Missing build output: $f" }
}

Copy-Item -Force $app (Join-Path $payload "AgentRulesManager.exe")
Copy-Item -Force $engine (Join-Path $payload "engine\agent-rules.exe")
Copy-Item -Force (Join-Path $repo "help.kdl") (Join-Path $payload "engine\help.kdl")
Copy-Item -Force (Join-Path $repo "VERSION") (Join-Path $payload "engine\VERSION")
Copy-Item -Force (Join-Path $repo "VERSION") (Join-Path $payload "VERSION")
Copy-Item -Force (Join-Path $repo "LICENSE") (Join-Path $payload "LICENSE")
Write-Host "Payload staged at $payload"
