#!/usr/bin/env pwsh
#Requires -Version 7.0
<#
.SYNOPSIS
  Remove CMake build artifacts from a sam3cpp checkout.

.DESCRIPTION
  Deletes build directories (build, build-cpu, ...) and, optionally, stray *.log
  files at the repo root. Never touches src/, include/, assets/, third_party/,
  tools/, bindings/, models/, docs/, examples/, .git/.

.PARAMETER ProjectRoot
  Repository root. Defaults to the directory containing this script.

.PARAMETER BuildDir
  One or more build directory names to delete. Default: every directory in
  ProjectRoot whose name starts with 'build' (minus protected names).

.PARAMETER Logs
  Also delete *.log files directly under ProjectRoot.

.PARAMETER DryRun
  Print what would be deleted; do nothing.

.PARAMETER Force
  Skip the confirmation prompt.

.EXAMPLE
  .\clean.ps1 -DryRun

.EXAMPLE
  .\clean.ps1

.EXAMPLE
  .\clean.ps1 -BuildDir build-cpu -Force

.EXAMPLE
  .\clean.ps1 -Logs
#>
[CmdletBinding()]
param(
    [string]$ProjectRoot,
    [string[]]$BuildDir,
    [switch]$Logs,
    [switch]$DryRun,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'

function Section([string]$t) { Write-Host ""; Write-Host "== $t ==" -ForegroundColor Cyan }
function Info([string]$m)    { Write-Host "[INFO] $m" -ForegroundColor Gray }
function Ok([string]$m)      { Write-Host "[ OK ] $m" -ForegroundColor Green }
function Warn([string]$m)    { Write-Host "[WARN] $m" -ForegroundColor Yellow }
function Fail([string]$m)    { Write-Host "[FAIL] $m" -ForegroundColor Red }

# ---------- resolve root ----------
if (-not $ProjectRoot) {
    $ProjectRoot = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
}
if (-not (Test-Path $ProjectRoot)) {
    Fail "ProjectRoot does not exist: $ProjectRoot"
    exit 1
}
$ProjectRoot = (Resolve-Path -LiteralPath $ProjectRoot).Path
$rootWithSep = if ($ProjectRoot.EndsWith([IO.Path]::DirectorySeparatorChar)) {
    $ProjectRoot
} else {
    $ProjectRoot + [IO.Path]::DirectorySeparatorChar
}

Section 'Clean'
Info "ProjectRoot : $ProjectRoot"

# ---------- safety list ----------
$protectedLower = @(
    '.git', '.github', '.vscode', '.idea',
    'src', 'include', 'assets', 'third_party',
    'tools', 'bindings', 'models', 'docs', 'examples',
    'cmake', 'cmakelists.txt', 'readme.md', 'license', '.gitignore'
)
function Test-Protected([string]$name) {
    return $protectedLower -contains $name.ToLowerInvariant()
}

# ---------- collect targets ----------
$targets = @()

if ($BuildDir) {
    foreach ($bd in $BuildDir) {
        if (-not $bd) { continue }
        if ($bd -in @('.', '..', '/', '\', '*')) {
            Fail "invalid BuildDir: $bd"
            exit 1
        }
        if (Test-Protected $bd) {
            Fail "refusing to delete protected name: $bd"
            exit 1
        }
        $full = Join-Path $ProjectRoot $bd
        if (-not (Test-Path -LiteralPath $full)) {
            Info "skip (not present): $bd"
            continue
        }
        $item = Get-Item -LiteralPath $full
        if (-not $item.PSIsContainer) {
            Warn "skip (not a directory): $bd"
            continue
        }
        $resolved = (Resolve-Path -LiteralPath $full).Path
        if (-not $resolved.StartsWith($rootWithSep, [StringComparison]::OrdinalIgnoreCase)) {
            Fail "refusing to delete outside ProjectRoot: $resolved"
            exit 1
        }
        $targets += $item
    }
} else {
    Get-ChildItem -LiteralPath $ProjectRoot -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like 'build*' -and -not (Test-Protected $_.Name) } |
        ForEach-Object { $targets += $_ }
}

$logFiles = @()
if ($Logs) {
    $logFiles = Get-ChildItem -LiteralPath $ProjectRoot -File -Filter '*.log' -ErrorAction SilentlyContinue
}

if ($targets.Count -eq 0 -and $logFiles.Count -eq 0) {
    Info 'nothing to clean'
    exit 0
}

# ---------- plan ----------
Section 'Targets'
foreach ($t in $targets) {
    $size = $null
    try {
        $size = (Get-ChildItem -LiteralPath $t.FullName -Recurse -File -ErrorAction SilentlyContinue |
                 Measure-Object Length -Sum).Sum
    } catch { }
    $sizeStr = if ($size) { '{0:N1} MB' -f ($size / 1MB) } else { '?' }
    Write-Host ("  [dir ] {0}   ({1})" -f $t.FullName, $sizeStr) -ForegroundColor Gray
}
foreach ($l in $logFiles) {
    Write-Host ("  [file] {0}" -f $l.FullName) -ForegroundColor Gray
}

if ($DryRun) {
    Info 'DryRun - nothing deleted'
    exit 0
}

# ---------- confirm ----------
if (-not $Force) {
    $ans = Read-Host 'Delete the above? [y/N]'
    if ($ans -notmatch '^(y|yes)$') {
        Info 'Aborted'
        exit 0
    }
}

# ---------- delete ----------
Section 'Deleting'
foreach ($t in $targets) {
    try {
        Remove-Item -LiteralPath $t.FullName -Recurse -Force -ErrorAction Stop
        Ok "removed $($t.FullName)"
    } catch {
        Warn "failed to remove $($t.FullName): $($_.Exception.Message)"
    }
}
foreach ($l in $logFiles) {
    try {
        Remove-Item -LiteralPath $l.FullName -Force -ErrorAction Stop
        Ok "removed $($l.FullName)"
    } catch {
        Warn "failed to remove $($l.FullName): $($_.Exception.Message)"
    }
}

Section 'Done'
exit 0