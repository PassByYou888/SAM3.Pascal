# ============================================================================
#  build_service.ps1 - build sam3_service (the LingoFuse IPC host) from a
#  sam3cpp checkout, using only paths relative to this script.
#
#  The script never hardcodes a drive: it walks up one level to the repo root,
#  configures an out-of-source build directory, and builds the single target
#  `sam3_service`. Copy the whole sam3cpp tree anywhere, run this again, done.
#
#  Examples
#    .\build_service.ps1                      # configure + build, Release, CPU
#    .\build_service.ps1 -Cuda                # same but with the CUDA backend
#    .\build_service.ps1 -BuildDir ..\build-cpu   # reuse an existing build tree
#    .\build_service.ps1 -Deploy ..\deploy    # also stage exe + zlib runtime
#
#  Runtime files the service expects next to the exe (not part of the repo):
#    sam3_model.gguf, sam3_model.gguf.tensor_map.json, sam3_bpe.txt.gz, zlib1.dll
# ============================================================================

[CmdletBinding()]
param(
    [string]$BuildDir = 'build-service',
    [string]$Config = 'Release',
    [switch]$Cuda,
    [string]$Generator = '',
    [string]$ZlibRoot = $env:ZLIB_ROOT,
    [string]$Deploy = '',
    [switch]$Clean
)

$ErrorActionPreference = 'Stop'

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$repoRoot = Split-Path -Parent $scriptDir      # ...\sam3cpp
if (-not (Test-Path (Join-Path $repoRoot 'CMakeLists.txt'))) {
    throw "repo root not found above $scriptDir (expected CMakeLists.txt)"
}

if ($Config -ne 'Release') {
    # The tree configures Release only (Debug would be a second configuration
    # with its own CRT, and the demos ship the Release exe).
    Write-Host "[service] -Config $Config ignored: this tree builds Release only" -ForegroundColor Yellow
    $Config = 'Release'
}

if ([System.IO.Path]::IsPathRooted($BuildDir)) {
    $buildPath = $BuildDir
} else {
    $buildPath = Join-Path $repoRoot $BuildDir
}

Write-Host "[service] repo   : $repoRoot"
Write-Host "[service] build  : $buildPath"

$cmake = (Get-Command cmake -ErrorAction SilentlyContinue)
if (-not $cmake) {
    throw "cmake not found in PATH"
}

if ($Clean -and (Test-Path $buildPath)) {
    Write-Host "[service] removing $buildPath"
    Remove-Item $buildPath -Recurse -Force
}

$cacheFile = Join-Path $buildPath 'CMakeCache.txt'
$configure = $true
if (Test-Path $cacheFile) {
    # Existing tree: reconfigure so a newly added subdirectory is picked up.
    $configure = $true
}

if ($configure) {
    $cfgArgs = @(
        '-S', $repoRoot,
        '-B', $buildPath,
        '-DSAM3CPP_BUILD_SERVICE=ON',
        "-DSAM3CPP_ENABLE_CUDA=$([int][bool]$Cuda)",
        # Visual Studio is a multi-config generator: without this it generates
        # a Debug configuration as well and a plain build picks that one.
        '-DCMAKE_CONFIGURATION_TYPES=Release'
    )
    if ($Generator -ne '') {
        $cfgArgs += @('-G', $Generator)
    }
    if ($ZlibRoot -ne '') {
        # find_package(ZLIB REQUIRED) in the root CMakeLists needs a hint on
        # machines without vcpkg; ZLIB_ROOT is the variable FindZLIB honours.
        Write-Host "[service] zlib   : $ZlibRoot"
        $cfgArgs += @("-DZLIB_ROOT=$ZlibRoot")
    }
    if ($IsWindows -and -not (Test-Path $cacheFile)) {
        # First configure on Windows: let CMake pick the default Visual Studio
        # generator, but pin the platform so the tree does not end up x86.
        if ($Generator -eq '') {
            $cfgArgs += @('-A', 'x64')
        }
    }
    Write-Host "[service] cmake configure"
    & cmake @cfgArgs
    if ($LASTEXITCODE -ne 0) {
        throw "cmake configure failed ($LASTEXITCODE)"
    }
}

Write-Host "[service] cmake build target sam3_service"
& cmake --build $buildPath --config $Config --target sam3_service -- /m
if ($LASTEXITCODE -ne 0) {
    throw "cmake build failed ($LASTEXITCODE)"
}

$candidates = @(
    (Join-Path $buildPath "$Config\sam3_service.exe"),
    (Join-Path $buildPath 'sam3_service.exe'),
    (Join-Path $buildPath "bin\$Config\sam3_service.exe"),
    (Join-Path $buildPath 'bin\sam3_service.exe')
)
$exe = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $exe) {
    throw "build finished but sam3_service.exe was not found under $buildPath"
}
Write-Host "[service] exe    : $exe ($((Get-Item $exe).Length) bytes)"

if ($Deploy -ne '') {
    if (-not (Test-Path $Deploy)) {
        New-Item -ItemType Directory -Path $Deploy -Force | Out-Null
    }
    Copy-Item $exe (Join-Path $Deploy 'sam3_service.exe') -Force
    Write-Host "[service] deployed exe -> $Deploy"

    # zlib is usually a dynamic dependency; stage the dll when we can find it
    # next to the import library that CMake resolved.
    $zlibDll = $null
    if (Test-Path $cacheFile) {
        $line = Select-String -Path $cacheFile -Pattern '^ZLIB_LIBRARY_RELEASE:FILEPATH=(.+)$' |
            Select-Object -First 1
        if ($line) {
            $libDir = Split-Path -Parent $line.Matches[0].Groups[1].Value
            $binDir = Join-Path (Split-Path -Parent $libDir) 'bin'
            foreach ($name in @('zlib1.dll', 'zlib.dll', 'z.dll')) {
                $p = Join-Path $binDir $name
                if (Test-Path $p) { $zlibDll = $p; break }
            }
        }
    }
    if ($zlibDll) {
        Copy-Item $zlibDll (Join-Path $Deploy (Split-Path -Leaf $zlibDll)) -Force
        Write-Host "[service] deployed zlib -> $(Split-Path -Leaf $zlibDll)"
    } else {
        Write-Host "[service] zlib dll not located; copy it manually if the exe asks for it"
    }
    Write-Host "[service] still needed in ${Deploy}: sam3_model.gguf, sam3_model.gguf.tensor_map.json, sam3_bpe.txt.gz"
}

Write-Host "[service] OK"
