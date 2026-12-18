<#
.SYNOPSIS
  Build the Windows installer (dist\AgentRulesManager-windows-x64-setup.exe) via Ibex.
#>
[CmdletBinding()]
param(
  [ValidateSet("nsis", "portable-zip")][string]$Plugin = "nsis",
  [switch]$SkipPayload,
  [switch]$SkipEngine,
  [switch]$SkipDesktop
)
$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent $PSScriptRoot
$payload = Join-Path $repo "dist\payload"

if (-not $SkipPayload) {
  $pass = @{}
  if ($SkipEngine) { $pass.SkipEngine = $true }
  if ($SkipDesktop) { $pass.SkipDesktop = $true }
  & (Join-Path $PSScriptRoot "build-payload.ps1") @pass
}
if (-not (Test-Path (Join-Path $payload "AgentRulesManager.exe"))) {
  throw "No staged payload at $payload; run scripts/build-payload.ps1"
}

Copy-Item -Force (Join-Path $repo "packaging\installer.kdl") $payload
Copy-Item -Force (Join-Path $repo "packaging\contract.kdl") $payload
Remove-Item -Recurse -Force (Join-Path $payload "dist") -ErrorAction SilentlyContinue

& ibex build $payload --plugin=$Plugin
if ($LASTEXITCODE -ne 0) { throw "ibex build failed" }

$out = Join-Path $payload "dist"
Get-ChildItem $out -File | Where-Object { $_.Name -like "*setup*.exe" -or $_.Extension -eq ".zip" } | ForEach-Object {
  Copy-Item -Force $_.FullName (Join-Path $repo "dist\$($_.Name)")
  Write-Host "Built dist\$($_.Name)"
}
