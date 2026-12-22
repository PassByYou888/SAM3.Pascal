#Requires -Version 7.0
[CmdletBinding()]
param(
    [string]$ProjectRoot,
    [string]$BuildDir = 'build-cpu',
    [ValidateSet('Release','Debug','RelWithDebInfo','MinSizeRel')]
    [string]$Configuration = 'Release',
    [string]$VcpkgRoot,
    [string]$Triplet = 'x64-windows',
    [string]$Target,
    [int]$Jobs = 0,
    [switch]$Clean,
    [switch]$SmokeTest,
    [switch]$NoAutoFix,
    [switch]$AllowDebug
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

$env:VSLANG = '1033'
$env:DOTNET_CLI_UI_LANGUAGE = 'en'
if (-not $env:LC_ALL) { $env:LC_ALL = 'C' }

try {
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    [Console]::OutputEncoding = $utf8
    $OutputEncoding = $utf8
} catch { }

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
if (-not $resolvedVcpkg) {
    Fail 'vcpkg root not found. Pass -VcpkgRoot <path> or set $env:VCPKG_ROOT.'; exit 1
}
$toolchain = Join-Path $resolvedVcpkg 'scripts\buildsystems\vcpkg.cmake'
$instTriplet = Join-Path $resolvedVcpkg "installed\$Triplet"

Section 'Environment'
if ($Configuration -ne 'Release' -and -not $AllowDebug) {
    Warn "-Configuration $Configuration ignored: this tree builds Release only (pass -AllowDebug to keep a Debug configuration)"
    $Configuration = 'Release'
}
Info "ProjectRoot   : $ProjectRoot"
Info "BuildDir      : $buildPath"
Info "Configuration : $Configuration"
Info "vcpkg root    : $resolvedVcpkg"
Info "Triplet       : $Triplet"
Info "VSLANG        : $env:VSLANG  (forces English MSBuild output)"

if (-not (Test-Path $toolchain)) { Fail "vcpkg toolchain missing: $toolchain"; exit 1 }
Ok "vcpkg toolchain: $toolchain"

$zlibHeader = Join-Path $instTriplet 'include\zlib.h'
$zlibLibCandidates = @(
    (Join-Path $instTriplet 'lib\zlib.lib'),
    (Join-Path $instTriplet 'lib\z.lib'),
    (Join-Path $instTriplet 'lib\zdll.lib'),
    (Join-Path $instTriplet 'lib\zlibstatic.lib'),
    (Join-Path $instTriplet 'lib\zlibd.lib'),
    (Join-Path $instTriplet 'lib\zd.lib')
)
$zlibLibHit = $zlibLibCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1

if (Test-Path $zlibHeader) { Ok "zlib.h     : $zlibHeader" } else { Warn "zlib.h not found at $zlibHeader" }
if ($zlibLibHit) { Ok "zlib lib   : $zlibLibHit" } else {
    Warn ("No zlib .lib found under {0}\lib\." -f $instTriplet)
    Warn ("If configure fails on ZLIB, run: `"{0}\vcpkg.exe install zlib:{1}`"" -f $resolvedVcpkg, $Triplet)
}

$stbImpl = Join-Path $ProjectRoot 'src\stb_impl.cpp'
if (-not (Test-Path $stbImpl)) {
    Warn "src\stb_impl.cpp is missing (required by CMakeLists.txt). Creating it now."
    $stbContent = "#define STB_IMAGE_IMPLEMENTATION`r`n#include `"stb_image.h`"`r`n"
    try {
        Set-Content -Path $stbImpl -Value $stbContent -Encoding ascii -NoNewline
        Ok "created  : $stbImpl"
    } catch {
        Fail "failed to create src\stb_impl.cpp: $($_.Exception.Message)"
        exit 1
    }
} else {
    Ok "stb_impl    : $stbImpl"
}

$stbHeader = Join-Path $ProjectRoot 'third_party\ggml\examples\stb_image.h'
if (-not (Test-Path $stbHeader)) {
    Fail "stb_image.h not found at $stbHeader (stb_impl.cpp will fail to compile)."
    exit 1
}
Ok "stb_image.h : $stbHeader"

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
    if ($NoAutoFix) {
        Fail 'Duplicate STB_IMAGE_IMPLEMENTATION will cause LNK4006/LNK2005. Re-run without -NoAutoFix or remove the macro manually.'
        exit 1
    }
    Info 'Auto-repairing (backup as .bak)...'
    foreach ($f in $wrongOwners) {
        if (Repair-StbDuplicate -ProjectRoot $ProjectRoot -RelativePath $f) {
            Ok "repaired : $f  (backup: $f.bak)"
        } else {
            Fail "failed to repair $f"
            exit 1
        }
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
        Fail ("still found STB_IMAGE_IMPLEMENTATION in: {0}" -f ($wrongOwners -join ', '))
        exit 1
    }
}
Ok 'stb_image   : implementation defined only in src\stb_impl.cpp'

$cmakeCmd = Get-Command cmake -ErrorAction SilentlyContinue
if (-not $cmakeCmd) { Fail 'cmake not found on PATH'; exit 1 }
$cmakeVersion = (& cmake --version | Select-Object -First 1)
Ok "cmake      : $cmakeVersion"

if ($Jobs -le 0) { $Jobs = [Environment]::ProcessorCount }
Info "Jobs          : $Jobs"

if ($Clean) {
    Section 'Clean'
    if (Test-Path $buildPath) {
        Info "Removing $buildPath ..."
        Remove-Item -LiteralPath $buildPath -Recurse -Force
        Ok 'removed'
    } else {
        Info 'nothing to remove'
    }
}

Section 'Configure'
New-Item -ItemType Directory -Force -Path $buildPath | Out-Null
$logsDir = Join-Path $buildPath '_logs'
New-Item -ItemType Directory -Force -Path $logsDir | Out-Null
$cfgLog = Join-Path $logsDir 'configure.log'

$cfgArgs = @(
    '-S', $ProjectRoot,
    '-B', $buildPath,
    '-G', 'Visual Studio 17 2022',
    '-A', 'x64',
    "-DCMAKE_BUILD_TYPE=$Configuration",
    # Multi-config generators also emit a Debug configuration and Visual Studio
    # defaults to it; pin the list so only what we ask for exists.
    "-DCMAKE_CONFIGURATION_TYPES=$Configuration",
    "-DSAM3CPP_ALLOW_DEBUG_CONFIG=$([int][bool]$AllowDebug)",
    '-DSAM3CPP_ENABLE_METAL=OFF',
    '-DSAM3CPP_ENABLE_CUDA=OFF',
    '-DSAM3CPP_BUILD_PYTHON=OFF',
    "-DCMAKE_TOOLCHAIN_FILE=$($toolchain -replace '\\','/')",
    "-DVCPKG_TARGET_TRIPLET=$Triplet"
)
Info ("cmake " + ($cfgArgs -join ' '))
& cmake @cfgArgs 2>&1 | Tee-Object -FilePath $cfgLog
if ($LASTEXITCODE -ne 0) {
    Fail "cmake configure failed (exit $LASTEXITCODE)"
    Write-Host "  Log: $cfgLog" -ForegroundColor DarkGray
    exit $LASTEXITCODE
}

$cacheFile = Join-Path $buildPath 'CMakeCache.txt'
$zlibResolved = $null
if (Test-Path $cacheFile) {
    foreach ($key in @('ZLIB_LIBRARY_RELEASE','ZLIB_LIBRARY','ZLIB_LIBRARY_DEBUG')) {
        $pattern = '^{0}:' -f [regex]::Escape($key)
        $hit = Select-String -Path $cacheFile -Pattern $pattern -ErrorAction SilentlyContinue |
               Where-Object { $_.Line -notmatch 'NOTFOUND' } | Select-Object -First 1
        if ($hit) {
            $zlibResolved = ($hit.Line -split '=', 2)[1]
            break
        }
    }
}
if ($zlibResolved) { Ok "ZLIB resolved : $zlibResolved" } else {
    Warn 'CMakeCache has no resolved ZLIB_LIBRARY entry.'
}
Ok 'Configure OK'

Section 'Build'
$buildLog = Join-Path $logsDir 'build.log'
$buildArgs = @('--build', $buildPath, '--config', $Configuration, '--parallel', "$Jobs")
if ($Target) { $buildArgs += @('--target', $Target) }
Info ("cmake " + ($buildArgs -join ' '))
& cmake @buildArgs 2>&1 | Tee-Object -FilePath $buildLog
if ($LASTEXITCODE -ne 0) {
    Fail "Build failed (exit $LASTEXITCODE)"
    Write-Host "  Log: $buildLog" -ForegroundColor DarkGray
    exit $LASTEXITCODE
}
Ok 'Build OK'

Section 'Artifacts'
$outDir = Join-Path $buildPath $Configuration
if (Test-Path $outDir) {
    Get-ChildItem -Path $outDir -File |
        Where-Object { $_.Extension -in '.exe', '.dll' } |
        Sort-Object Name |
        ForEach-Object {
            Write-Host ("  {0,-30} {1,12:N0} bytes" -f $_.Name, $_.Length) -ForegroundColor Gray
        }
    $hasInspect = Test-Path (Join-Path $outDir 'sam3-inspect.exe')
    $hasCDll    = Test-Path (Join-Path $outDir 'sam3cpp_c.dll')
    $hasZlibDll = Test-Path (Join-Path $outDir 'zlib1.dll')
    if (-not $hasCDll) { Warn 'sam3cpp_c.dll not found in output dir.' } else { Ok 'sam3cpp_c.dll present' }
    if ($hasInspect -and -not $hasZlibDll) {
        $vcpkgBin = Join-Path $instTriplet 'bin'
        if (Test-Path (Join-Path $vcpkgBin 'zlib1.dll')) {
            Warn 'zlib1.dll was NOT copied next to the exes. Add to PATH:'
            Write-Host "        `$env:PATH = `"$vcpkgBin;`$env:PATH`"" -ForegroundColor DarkGray
        }
    }
} else {
    Warn "Output dir not found: $outDir"
}

if ($SmokeTest) {
    Section 'Smoke test'
    $inspect = Join-Path $outDir 'sam3-inspect.exe'
    if (-not (Test-Path $inspect)) {
        Warn 'sam3-inspect.exe not present (target filtered?)'
    } else {
        Info 'Run without args (expect usage, exit 1)'
        & $inspect
        if ($LASTEXITCODE -eq 1) { Ok 'exit 1 as expected' } else { Warn "unexpected exit $LASTEXITCODE" }

        Info 'Run with bad path (expect exit 2)'
        & $inspect 'does-not-exist.gguf'
        if ($LASTEXITCODE -eq 2) { Ok 'exit 2 as expected' } else { Warn "unexpected exit $LASTEXITCODE" }
    }
}

Section 'Done'
Write-Host "  Binary dir : $outDir"  -ForegroundColor Green
Write-Host "  Configure  : $cfgLog"   -ForegroundColor DarkGray
Write-Host "  Build log  : $buildLog" -ForegroundColor DarkGray
exit 0