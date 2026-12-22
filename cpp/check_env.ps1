#Requires -Version 7.0
[CmdletBinding()]
param(
    [string]$ProjectRoot = (Get-Location).Path,
    [version]$MinCMake = [version]'3.20.0',
    [int]$MinCudaMajor = 12,
    [int]$MinCudaMinor = 4,
    [string]$Triplet = 'x64-windows'
)

$ErrorActionPreference = 'Stop'

$script:Failures = 0
$script:Warnings = 0
$script:Results  = [System.Collections.Generic.List[object]]::new()

function Add-Result {
    param(
        [ValidateSet('OK','WARN','FAIL','INFO')] [string]$Status,
        [string]$Category,
        [string]$Message,
        [string]$Detail = ''
    )
    if ($Status -eq 'FAIL') { $script:Failures++ }
    if ($Status -eq 'WARN') { $script:Warnings++ }
    $script:Results.Add([pscustomobject]@{
        Status = $Status; Category = $Category; Message = $Message; Detail = $Detail
    }) | Out-Null

    $color  = switch ($Status) { 'OK' {'Green'} 'WARN' {'Yellow'} 'FAIL' {'Red'} default {'Gray'} }
    $prefix = switch ($Status) { 'OK' {'[ OK ]'} 'WARN' {'[WARN]'} 'FAIL' {'[FAIL]'} default {'[INFO]'} }
    Write-Host ("{0} {1,-14} {2}" -f $prefix, $Category, $Message) -ForegroundColor $color
    if ($Detail) { Write-Host ("       $Detail") -ForegroundColor DarkGray }
}

function Section([string]$Title) {
    Write-Host ""
    Write-Host ("== $Title ==") -ForegroundColor Cyan
}

function Test-CommandExists([string]$Name) {
    return ($null -ne (Get-Command $Name -ErrorAction SilentlyContinue))
}

Section 'Host'

if (-not (Test-Path $ProjectRoot)) {
    Write-Host "[FAIL] project        ProjectRoot does not exist: $ProjectRoot" -ForegroundColor Red
    exit 1
}
Add-Result OK 'project' "ProjectRoot: $ProjectRoot"
Add-Result INFO 'host' ("PowerShell {0} ({1})" -f $PSVersionTable.PSVersion, $PSVersionTable.PSEdition)
Add-Result INFO 'host' ("OS: {0}" -f [System.Environment]::OSVersion.VersionString)
Add-Result INFO 'host' ("CPU arch: {0}" -f $env:PROCESSOR_ARCHITECTURE)

Section 'CMake'

if (-not (Test-CommandExists 'cmake')) {
    Add-Result FAIL 'cmake' 'cmake not found on PATH' 'Install CMake >= 3.20.'
} else {
    $verLine = (& cmake --version 2>$null | Select-Object -First 1)
    if ($verLine -match 'cmake version\s+([0-9][0-9.]*)') {
        $ver = [version]$Matches[1]
        if ($ver -ge $MinCMake) {
            Add-Result OK 'cmake' "cmake $ver (>= $MinCMake required)"
        } else {
            Add-Result FAIL 'cmake' "cmake $ver is too old (need >= $MinCMake)"
        }
    } else {
        Add-Result WARN 'cmake' "version string unparsable: $verLine"
    }
}

Section 'CUDA Toolkit'

$cudaPath = $env:CUDA_PATH
$nvccPath = $null

if ($cudaPath -and (Test-Path (Join-Path $cudaPath 'bin\nvcc.exe'))) {
    $nvccPath = Join-Path $cudaPath 'bin\nvcc.exe'
    Add-Result OK 'CUDA_PATH' "CUDA_PATH = $cudaPath"
} elseif ($cudaPath) {
    Add-Result WARN 'CUDA_PATH' "CUDA_PATH set but nvcc.exe not found under $cudaPath\bin"
} else {
    Add-Result INFO 'CUDA_PATH' 'CUDA_PATH not set (CMake will also search PATH and default install dir)'
}

if (-not $nvccPath) {
    $onPath = Get-Command 'nvcc' -ErrorAction SilentlyContinue
    if ($onPath) {
        $nvccPath = $onPath.Source
        Add-Result OK 'nvcc' "nvcc on PATH: $nvccPath"
    }
}

if (-not $nvccPath) {
    $defaultRoot = Join-Path $env:ProgramFiles 'NVIDIA GPU Computing Toolkit\CUDA'
    if (Test-Path $defaultRoot) {
        $candidates = Get-ChildItem -LiteralPath $defaultRoot -Directory -Filter 'v*' -ErrorAction SilentlyContinue |
                      Sort-Object Name -Descending
        foreach ($c in $candidates) {
            $cand = Join-Path $c.FullName 'bin\nvcc.exe'
            if (Test-Path $cand) {
                $nvccPath = $cand
                Add-Result OK 'nvcc' "found default install: $nvccPath"
                break
            }
        }
    }
}

$nvccVersion = $null
if ($nvccPath) {
    $out = & $nvccPath --version 2>&1
    $verLine = $out | Select-String -Pattern 'release\s+(\d+)\.(\d+)' | Select-Object -First 1
    if ($verLine -and $verLine.Matches.Count -gt 0) {
        $maj = [int]$verLine.Matches[0].Groups[1].Value
        $min = [int]$verLine.Matches[0].Groups[2].Value
        $nvccVersion = [version]("$maj.$min")
        Add-Result INFO 'nvcc' "version: $maj.$min"
    } else {
        Add-Result WARN 'nvcc' 'could not parse nvcc --version output'
    }
} else {
    Add-Result FAIL 'nvcc' 'nvcc.exe not found (CUDA_PATH / PATH / default install)' `
        'Install NVIDIA CUDA Toolkit >= 12.4 and ensure CUDA_PATH is set.'
}

Section 'GPU and Driver'

$gpuNames = @()
$driverVer = $null
$computeCaps = @()

if (Test-CommandExists 'nvidia-smi') {
    try {
        $smiOut = & nvidia-smi --query-gpu=name,driver_version,compute_cap --format=csv,noheader,nounits 2>$null
        foreach ($line in $smiOut) {
            if (-not $line.Trim()) { continue }
            $parts = $line.Split(',') | ForEach-Object { $_.Trim() }
            if ($parts.Count -ge 3) {
                $gpuNames += $parts[0]
                if (-not $driverVer) { $driverVer = $parts[1] }
                $computeCaps += $parts[2]
            }
        }
        if ($gpuNames.Count -gt 0) {
            Add-Result OK 'gpu' ("{0} device(s): {1}" -f $gpuNames.Count, ($gpuNames -join '; '))
            Add-Result OK 'driver' "driver version: $driverVer"
            Add-Result OK 'compute-cap' ("compute capabilities: {0}" -f ($computeCaps -join ', '))
        } else {
            Add-Result WARN 'nvidia-smi' 'nvidia-smi returned no GPU rows'
        }
    } catch {
        Add-Result WARN 'nvidia-smi' "query failed: $($_.Exception.Message)"
    }
} else {
    Add-Result FAIL 'nvidia-smi' 'nvidia-smi not found on PATH' `
        'Install NVIDIA display driver; verify with: nvidia-smi'
}

if ($computeCaps.Count -gt 0) {
    $archList = $computeCaps | ForEach-Object { $_ -replace '\.', '' } | Sort-Object -Unique
    $supported = $archList | Where-Object { [int]$_ -ge 60 }
    if ($supported.Count -gt 0) {
        Add-Result INFO 'CUDA_ARCH' ("suggested -DCUDAArchitectures={0}" -f ($supported -join ';'))
    }
    $legacy = $archList | Where-Object { [int]$_ -lt 60 }
    if ($legacy.Count -gt 0) {
        Add-Result WARN 'CUDA_ARCH' ("architectures below sm_60 detected: {0}" -f ($legacy -join ', ')) `
            'ggml-cuda works best on sm_60+; below that many ops fall back to CPU. Default build excludes them.'
    }
} else {
    Add-Result WARN 'CUDA_ARCH' 'cannot suggest CUDA architectures (no compute capability detected)' `
        'Fallback: -DCUDAArchitectures=61'
}

Section 'MSVC and nvcc compatibility'

$vsInstalls = @()
$vswherePath = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
if (Test-Path $vswherePath) {
    try {
        $vsJson = & $vswherePath -all -products * -format json 2>$null
        if ($LASTEXITCODE -eq 0 -and $vsJson) {
            $vsInstalls = $vsJson | ConvertFrom-Json
        }
    } catch { }
}

$msvcToolsetVersion = $null
if ($vsInstalls.Count -gt 0) {
    $vs2022 = $vsInstalls | Where-Object { $_.installationVersion -like '17.*' } | Select-Object -First 1
    if ($vs2022) {
        Add-Result OK 'msvc' ("{0} [{1}]" -f $vs2022.displayName, $vs2022.installationVersion)
        $toolsRoot = Join-Path $vs2022.installationPath 'VC\Tools\MSVC'
        if (Test-Path $toolsRoot) {
            $latest = Get-ChildItem -LiteralPath $toolsRoot -Directory |
                      Sort-Object Name -Descending | Select-Object -First 1
            if ($latest) {
                $msvcToolsetVersion = $latest.Name
                Add-Result INFO 'msvc' "toolset: $msvcToolsetVersion"
            }
        }
    } else {
        Add-Result WARN 'msvc' 'No VS 2022 instance detected (CUDA 12.x officially targets VS 2022)'
    }
} else {
    Add-Result FAIL 'msvc' 'No Visual Studio installation detected via vswhere'
}

if ($nvccVersion -and $msvcToolsetVersion) {
    $msvcMajorMinor = $null
    if ($msvcToolsetVersion -match '^(\d+)\.(\d+)') {
        $msvcMajorMinor = [version]("$($Matches[1]).$($Matches[2])")
    }
    if ($msvcMajorMinor) {
        $needCuda124 = ($msvcMajorMinor -ge [version]'19.40')
        $cudaOk = $false
        if ($needCuda124) {
            $cudaOk = ($nvccVersion -ge [version]'12.4')
        } else {
            $cudaOk = ($nvccVersion -ge [version]'12.0')
        }
        if ($cudaOk) {
            Add-Result OK 'compat' ("CUDA {0} + MSVC {1} is supported" -f $nvccVersion, $msvcToolsetVersion)
        } else {
            Add-Result FAIL 'compat' ("CUDA {0} is too old for MSVC {1}" -f $nvccVersion, $msvcToolsetVersion) `
                'MSVC 19.40+ requires CUDA 12.4 or newer (else STL1002 / unsupported compiler).'
        }
    }
} elseif ($nvccVersion -and -not $msvcToolsetVersion) {
    Add-Result WARN 'compat' 'Cannot verify CUDA/MSVC compatibility (MSVC toolset version unknown)'
}

Section 'vcpkg and ZLIB'

$vcpkgRoots = @()
if ($env:VCPKG_ROOT -and (Test-Path $env:VCPKG_ROOT)) { $vcpkgRoots += $env:VCPKG_ROOT }
$vcpkgExe = Get-Command 'vcpkg' -ErrorAction SilentlyContinue
if ($vcpkgExe) { $vcpkgRoots += (Split-Path $vcpkgExe.Source -Parent) }
foreach ($drv in @('C', 'D')) { $vcpkgRoots += "${drv}:\vcpkg" }
$vcpkgRoots = $vcpkgRoots | Where-Object { $_ -and (Test-Path (Join-Path $_ 'scripts\buildsystems\vcpkg.cmake')) } | Select-Object -Unique

if ($vcpkgRoots.Count -gt 0) {
    $root = $vcpkgRoots[0]
    Add-Result OK 'vcpkg' "root: $root"
    $toolchain = Join-Path $root 'scripts\buildsystems\vcpkg.cmake'
    if (Test-Path $toolchain) {
        Add-Result OK 'vcpkg' "toolchain: $toolchain"
    } else {
        Add-Result FAIL 'vcpkg' "toolchain missing: $toolchain"
    }

    $instTriplet = Join-Path $root "installed\$Triplet"
    $zlibHeader = Join-Path $instTriplet 'include\zlib.h'
    if (Test-Path $zlibHeader) {
        Add-Result OK 'zlib' "found for triplet $Triplet"
    } else {
        Add-Result WARN 'zlib' "zlib not installed for $Triplet" `
            ("Run: `"{0}\vcpkg.exe install zlib:{1}`"" -f $root, $Triplet)
    }

    if ($Triplet -like '*windows*dynamic*' -or $Triplet -eq 'x64-windows') {
        Add-Result INFO 'triplet' "using $Triplet (dynamic CRT + zlib1.dll)" `
            'For CUDA, consider x64-windows-static-md to avoid DLL deployment issues.'
    }
} else {
    Add-Result WARN 'vcpkg' 'vcpkg root not detected (set VCPKG_ROOT or pass -VcpkgRoot to build script)'
}

Section 'Project files (CUDA-specific)'

$required = @(
    'CMakeLists.txt',
    'src/stb_impl.cpp',
    'third_party/ggml/CMakeLists.txt',
    'third_party/ggml/src/ggml-cuda/CMakeLists.txt',
    'assets/bpe_simple_vocab_16e6.txt.gz'
)
$missing = @()
foreach ($rel in $required) {
    if (-not (Test-Path (Join-Path $ProjectRoot $rel))) { $missing += $rel }
}
if ($missing.Count -eq 0) {
    Add-Result OK 'layout' ("all {0} CUDA-relevant files present" -f $required.Count)
} else {
    Add-Result FAIL 'layout' ("missing {0} file(s)" -f $missing.Count) ($missing -join ', ')
}

$cmakeTxt = Join-Path $ProjectRoot 'CMakeLists.txt'
if (Test-Path $cmakeTxt) {
    $cm = Get-Content $cmakeTxt -Raw
    if ($cm -match 'GGML_CUDA\s+OFF\s+CACHE') {
        Add-Result WARN 'GGML_CUDA' 'CMakeLists.txt currently forces GGML_CUDA=OFF' `
            'For CUDA build, use the version that exposes SAM3CPP_ENABLE_CUDA.'
    } elseif ($cm -match 'SAM3CPP_ENABLE_CUDA') {
        Add-Result OK 'GGML_CUDA' 'SAM3CPP_ENABLE_CUDA option is available'
    } else {
        Add-Result WARN 'GGML_CUDA' 'GGML_CUDA option not found in CMakeLists.txt'
    }
}

Section 'Source pre-scan (CUDA hazards)'

$srcDir = Join-Path $ProjectRoot 'src'
$nonUtf8 = @()
if (Test-Path $srcDir) {
    Get-ChildItem -Path $srcDir -Filter '*.cpp' -ErrorAction SilentlyContinue | ForEach-Object {
        $bytes = [System.IO.File]::ReadAllBytes($_.FullName)
        $hasNonAscii = $false
        foreach ($b in $bytes) {
            if ($b -gt 127) { $hasNonAscii = $true; break }
        }
        if ($hasNonAscii) {
            try {
                $utf8Strict = [System.Text.UTF8Encoding]::new($false, $true)
                [void]$utf8Strict.GetString($bytes)
            } catch {
                $nonUtf8 += "src/$($_.Name)"
            }
        }
    }
}
if ($nonUtf8.Count -gt 0) {
    Add-Result FAIL 'C4819' ("non-UTF-8 bytes in: {0}" -f ($nonUtf8 -join ', ')) `
        'Re-save these files as UTF-8 without BOM before CUDA build.'
} else {
    Add-Result OK 'C4819' 'all src/*.cpp are ASCII or valid UTF-8'
}

$stbDup = @()
foreach ($f in @('src\pipeline.cpp','src\stb_impl.cpp','tools\sam3_vision_trunk.cpp')) {
    $p = Join-Path $ProjectRoot $f
    if (Test-Path $p) {
        $c = Get-Content $p -Raw
        if ($c -match '#define\s+STB_IMAGE_IMPLEMENTATION') { $stbDup += $f }
    }
}
if ($stbDup.Count -gt 1) {
    Add-Result FAIL 'stb_image' ("STB_IMAGE_IMPLEMENTATION defined in: {0}" -f ($stbDup -join ', ')) `
        'Only src/stb_impl.cpp may define it. Remove the macro from the others.'
} elseif ($stbDup.Count -eq 1 -and $stbDup[0] -eq 'src\stb_impl.cpp') {
    Add-Result OK 'stb_image' 'implementation defined only in src/stb_impl.cpp'
} else {
    Add-Result WARN 'stb_image' ("unexpected stb_image state: {0}" -f ($stbDup -join ', '))
}

Section 'Summary'

$okCount = ($script:Results | Where-Object { $_.Status -eq 'OK' }).Count
Write-Host ("Summary: {0} OK, {1} WARN, {2} FAIL" -f $okCount, $script:Warnings, $script:Failures) -ForegroundColor Cyan

if ($script:Failures -gt 0) {
    Write-Host 'NOT ready for CUDA build - fix FAIL items above.' -ForegroundColor Red
    exit 1
} elseif ($script:Warnings -gt 0) {
    Write-Host 'CUDA-buildable, but review WARN items.' -ForegroundColor Yellow
    exit 0
} else {
    Write-Host 'All CUDA checks passed.' -ForegroundColor Green
    exit 0
}