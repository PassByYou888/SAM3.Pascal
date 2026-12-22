#Requires -Version 7.0
[CmdletBinding()]
param(
    [string]$ProjectRoot,
    [string]$BuildDir = 'build-vs-cuda',
    [string]$VcpkgRoot,
    [string]$Triplet = 'x64-windows',
    [string]$CudaArchitectures
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$env:VSLANG = '1033'
$env:DOTNET_CLI_UI_LANGUAGE = 'en'

function Section([string]$t) { Write-Host ""; Write-Host "== $t ==" -ForegroundColor Cyan }
function Info([string]$m)    { Write-Host "[INFO] $m" -ForegroundColor Gray }
function Ok([string]$m)      { Write-Host "[ OK ] $m" -ForegroundColor Green }
function Warn([string]$m)    { Write-Host "[WARN] $m" -ForegroundColor Yellow }
function Fail([string]$m)    { Write-Host "[FAIL] $m" -ForegroundColor Red }

function Find-VcpkgRoot {
    param([string[]]$Candidates)
    foreach ($c in $Candidates) {
        if (-not $c) { continue }
        try {
            $resolved = (Resolve-Path -LiteralPath $c -ErrorAction Stop).Path
            if (Test-Path -LiteralPath (Join-Path $resolved 'scripts\buildsystems\vcpkg.cmake')) {
                return $resolved
            }
        } catch { }
    }
    return $null
}

function Repair-StbDuplicate {
    param([string]$ProjectRoot, [string]$RelativePath)
    $p = Join-Path $ProjectRoot $RelativePath
    if (-not (Test-Path $p)) { return $false }
    $lines = Get-Content -Path $p -Encoding utf8
    $filtered = $lines | Where-Object { $_ -notmatch '^\s*#\s*define\s+STB_IMAGE_IMPLEMENTATION\b' }
    if ($filtered.Count -eq $lines.Count) { return $false }
    Copy-Item -Path $p -Destination "$p.bak" -Force
    Set-Content -Path $p -Value $filtered -Encoding utf8NoBOM
    return $true
}

function Resolve-CudaArchitectures {
    param([string]$Explicit)
    if ($Explicit) { return $Explicit }
    $smi = Get-Command 'nvidia-smi.exe' -ErrorAction SilentlyContinue
    if (-not $smi) { Warn 'nvidia-smi not found; fallback arch 61'; return '61' }
    $caps = @()
    try {
        $out = & nvidia-smi --query-gpu=compute_cap --format=csv,noheader,nounits 2>$null
        foreach ($line in $out) {
            if ($line -match '^\s*(\d+)\.(\d+)\s*$') { $caps += ("$($Matches[1])$($Matches[2])") }
        }
    } catch { Warn "nvidia-smi query failed: $($_.Exception.Message)" }
    if ($caps.Count -eq 0) { Warn 'no compute caps detected; fallback 61'; return '61' }
    $all = $caps | Sort-Object -Unique
    $supported = $all | Where-Object { [int]$_ -ge 60 }
    $legacy = $all | Where-Object { [int]$_ -lt 60 }
    if ($legacy.Count -gt 0) { Warn ("dropping legacy arch (< sm_60): {0}" -f ($legacy -join ', ')) }
    if ($supported.Count -eq 0) {
        Fail 'no sm_60+ GPU detected; CUDA cannot proceed'
        Write-Host '       Use -CudaArchitectures <arch> to override.' -ForegroundColor DarkGray
        exit 1
    }
    return ($supported -join ';')
}

if (-not $ProjectRoot) {
    $ProjectRoot = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
}
if (-not (Test-Path (Join-Path $ProjectRoot 'CMakeLists.txt'))) {
    Fail "CMakeLists.txt not found under: $ProjectRoot"; exit 1
}
$ProjectRoot = (Resolve-Path -LiteralPath $ProjectRoot).Path
$buildPath   = Join-Path $ProjectRoot $BuildDir

$vcpkgCandidates = @()
if ($VcpkgRoot) { $vcpkgCandidates += $VcpkgRoot }
if ($env:VCPKG_ROOT) { $vcpkgCandidates += $env:VCPKG_ROOT }
$vcpkgExe = Get-Command 'vcpkg.exe' -ErrorAction SilentlyContinue
if ($vcpkgExe -and $vcpkgExe.Source) {
    try { $vcpkgCandidates += (Split-Path -LiteralPath $vcpkgExe.Source -Parent) } catch { }
}
foreach ($drv in @('C', 'D')) { $vcpkgCandidates += "${drv}:\vcpkg" }

$resolvedVcpkg = Find-VcpkgRoot -Candidates $vcpkgCandidates
if (-not $resolvedVcpkg) { Fail 'vcpkg root not found. Set VCPKG_ROOT or pass -VcpkgRoot.'; exit 1 }
$toolchain = Join-Path $resolvedVcpkg 'scripts\buildsystems\vcpkg.cmake'

$cudaPath = $env:CUDA_PATH
if (-not $cudaPath -or -not (Test-Path (Join-Path $cudaPath 'bin\nvcc.exe'))) {
    $nvccOnPath = Get-Command 'nvcc.exe' -ErrorAction SilentlyContinue
    if ($nvccOnPath) { $cudaPath = Split-Path (Split-Path $nvccOnPath.Source -Parent) -Parent }
}
if (-not $cudaPath -or -not (Test-Path (Join-Path $cudaPath 'bin\nvcc.exe'))) {
    Fail 'CUDA Toolkit not found (CUDA_PATH / PATH / nvcc.exe).'; exit 1
}
$nvcc = Join-Path $cudaPath 'bin\nvcc.exe'

$resolvedArch = Resolve-CudaArchitectures -Explicit $CudaArchitectures

Section 'Environment'
Info "ProjectRoot       : $ProjectRoot"
Info "BuildDir          : $buildPath"
Info "vcpkg root        : $resolvedVcpkg"
Info "Triplet           : $Triplet"
Info "CUDA_PATH         : $cudaPath"
Info "CUDA architectures: $resolvedArch"

if (-not (Test-Path $toolchain)) { Fail "vcpkg toolchain missing: $toolchain"; exit 1 }
Ok "vcpkg toolchain: $toolchain"

$nvccVer = (& $nvcc --version 2>&1 | Select-String -Pattern 'release\s+(\d+)\.(\d+)' | Select-Object -First 1)
if ($nvccVer -and $nvccVer.Matches.Count -gt 0) {
    $nvMaj = [int]$nvccVer.Matches[0].Groups[1].Value
    $nvMin = [int]$nvccVer.Matches[0].Groups[2].Value
    if ($nvMaj -lt 12 -or ($nvMaj -eq 12 -and $nvMin -lt 4)) {
        Fail "CUDA $nvMaj.$nvMin is too old for MSVC 14.40+ (need 12.4+)"; exit 1
    }
    Ok "nvcc : $nvcc (CUDA $nvMaj.$nvMin)"
} else {
    Warn 'could not parse nvcc --version; proceeding'
    Ok "nvcc : $nvcc"
}

$stbImpl = Join-Path $ProjectRoot 'src\stb_impl.cpp'
if (-not (Test-Path $stbImpl)) {
    Warn "src\stb_impl.cpp missing; creating it."
    Set-Content -Path $stbImpl -Value "#define STB_IMAGE_IMPLEMENTATION`r`n#include `"stb_image.h`"`r`n" -Encoding ascii -NoNewline
    Ok "created  : $stbImpl"
} else {
    Ok "stb_impl    : $stbImpl"
}

$stbOwners = @()
foreach ($f in @('src\pipeline.cpp','src\stb_impl.cpp','tools\sam3_vision_trunk.cpp')) {
    $p = Join-Path $ProjectRoot $f
    if (Test-Path $p) {
        $c = Get-Content $p -Raw -Encoding utf8
        if ($c -match '#define\s+STB_IMAGE_IMPLEMENTATION') { $stbOwners += $f }
    }
}
$wrongOwners = $stbOwners | Where-Object { $_ -ne 'src\stb_impl.cpp' }
if ($wrongOwners.Count -gt 0) {
    Warn ("STB_IMAGE_IMPLEMENTATION found in: {0}" -f ($wrongOwners -join ', '))
    Info 'Auto-repairing (backup as .bak)...'
    foreach ($f in $wrongOwners) {
        if (Repair-StbDuplicate -ProjectRoot $ProjectRoot -RelativePath $f) {
            Ok "repaired : $f  (backup: $f.bak)"
        } else {
            Fail "failed to repair $f"; exit 1
        }
    }
}
Ok 'stb_image   : implementation defined only in src\stb_impl.cpp'

if (Test-Path $buildPath) {
    Section 'Clean'
    Info "Removing stale build dir: $buildPath"
    Remove-Item -LiteralPath $buildPath -Recurse -Force
    Ok 'removed'
}

Section 'Generate VS2022 Solution (CUDA)'
New-Item -ItemType Directory -Force -Path $buildPath | Out-Null
$cfgLog = Join-Path $buildPath 'generate.log'

$cfgArgs = @(
    '-S', $ProjectRoot,
    '-B', $buildPath,
    '-G', 'Visual Studio 17 2022',
    '-A', 'x64',
    # Release only: Visual Studio would otherwise open on Debug and build that.
    '-DCMAKE_CONFIGURATION_TYPES=Release',
    '-DSAM3CPP_ENABLE_METAL=OFF',
    '-DSAM3CPP_ENABLE_CUDA=ON',
    '-DSAM3CPP_BUILD_PYTHON=OFF',
    "-DCMAKE_CUDA_ARCHITECTURES=$resolvedArch",
    "-DCMAKE_TOOLCHAIN_FILE=$($toolchain -replace '\\','/')",
    "-DVCPKG_TARGET_TRIPLET=$Triplet"
)
Info ("cmake " + ($cfgArgs -join ' '))
& cmake @cfgArgs 2>&1 | Tee-Object -FilePath $cfgLog
if ($LASTEXITCODE -ne 0) {
    Fail "cmake generate failed (exit $LASTEXITCODE)"
    Write-Host "  Log: $cfgLog" -ForegroundColor DarkGray
    exit $LASTEXITCODE
}
Ok 'Generate OK'

$cacheFile = Join-Path $buildPath 'CMakeCache.txt'
if (Test-Path $cacheFile) {
    $ggmlCuda = Select-String -Path $cacheFile -Pattern '^GGML_CUDA:' | Select-Object -First 1
    if ($ggmlCuda) { Ok "cache : $($ggmlCuda.Line)" }
    $archCache = Select-String -Path $cacheFile -Pattern '^CMAKE_CUDA_ARCHITECTURES:' | Select-Object -First 1
    if ($archCache) { Ok "cache : $($archCache.Line)" }
}

$sln = Get-ChildItem -Path $buildPath -Filter '*.sln' -File -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $sln) { Fail 'No .sln was generated.'; exit 1 }

Section 'Done'
Write-Host "  Solution   : $($sln.FullName)" -ForegroundColor Green
Write-Host "  Build dir  : $buildPath" -ForegroundColor DarkGray
Write-Host "  Open with  : Visual Studio 2022 (double-click the .sln)" -ForegroundColor DarkGray
Write-Host ""
Write-Host "  Inside Visual Studio: select configuration (Debug/Release) and platform (x64), then Build." -ForegroundColor Gray
exit 0