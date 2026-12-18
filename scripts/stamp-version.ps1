<#
.SYNOPSIS
  Copy root VERSION into package/installer manifests that cannot read it directly.
#>
[CmdletBinding()]
param(
  [string]$RepoRoot
)
$ErrorActionPreference = "Stop"
if (-not $RepoRoot) { $RepoRoot = Split-Path -Parent $PSScriptRoot }
$RepoRoot = [IO.Path]::GetFullPath($RepoRoot)

function Read-Utf8([string]$Path) { [IO.File]::ReadAllText($Path) }
function Write-Utf8Lf([string]$Path, [string]$Content) {
  $lf = $Content -replace "`r`n", "`n" -replace "`r", "`n"
  if ($lf.Length -eq 0 -or $lf[-1] -ne "`n") { $lf += "`n" }
  [IO.File]::WriteAllText($Path, $lf, [Text.UTF8Encoding]::new($false))
}

$ver = (Read-Utf8 (Join-Path $RepoRoot "VERSION")).Trim()
if ($ver -notmatch '^\d+\.\d+\.\d+$') {
  throw "VERSION must be a dotted triple such as 0.2.0 (got '$ver')"
}

$pkgPath = Join-Path $RepoRoot "desktop\package.json"
$pkg = Read-Utf8 $pkgPath
$pkg2 = [regex]::Replace($pkg, '(?m)^(\s*"version"\s*:\s*")\d+\.\d+\.\d+(")', ('${1}' + $ver + '${2}'), 1)
Write-Utf8Lf $pkgPath $pkg2

$tomlPath = Join-Path $RepoRoot "desktop\src-tauri\Cargo.toml"
$toml = Read-Utf8 $tomlPath
$toml2 = [regex]::Replace($toml, '(?m)^version\s*=\s*"[^"]+"', ('version = "' + $ver + '"'), 1)
Write-Utf8Lf $tomlPath $toml2

$lockPath = Join-Path $RepoRoot "desktop\src-tauri\Cargo.lock"
if (Test-Path $lockPath) {
  $lock = Read-Utf8 $lockPath
  $lock2 = [regex]::Replace($lock, '(?m)(^name = "agent-rules-manager-desktop"\r?\nversion = ")[^"]+(")', ('${1}' + $ver + '${2}'), 1)
  Write-Utf8Lf $lockPath $lock2
}

foreach ($kdlName in @("packaging\installer.kdl", "packaging\contract.kdl")) {
  $kdlPath = Join-Path $RepoRoot $kdlName
  if (Test-Path $kdlPath) {
    $kdl = Read-Utf8 $kdlPath
    $kdl2 = [regex]::Replace($kdl, '(?m)^(\s*version\s+")[^"]+(")', ('${1}' + $ver + '${2}'), 1)
    Write-Utf8Lf $kdlPath $kdl2
  }
}

Write-Host "Stamped Agent Rules Manager manifests to $ver"
