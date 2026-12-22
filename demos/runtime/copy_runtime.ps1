# copies the demo runtime DLLs (and optionally the service + model files) next to the demos
# usage:
#   .\copy_runtime.ps1                              DLLs only -> demos\lazarus\binary + demos\delphi\binary
#   .\copy_runtime.ps1 -ServiceExe path\sam3_service.exe
#   .\copy_runtime.ps1 -ServiceExe ..\..\cpp\deploy\sam3_service.exe -ModelDir ..\..\cpp\gguf -Variant f16
#   .\copy_runtime.ps1 -Target <dir>          one explicit target directory
param(
    [string]$ServiceExe = '',
    [string]$ModelDir = '',
    [string]$Variant = 'f16',
    [string]$Target = '',
    [switch]$LazarusOnly,
    [switch]$DelphiOnly
)
$ErrorActionPreference = 'Stop'
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$Repo = Split-Path -Parent (Split-Path -Parent $Here)

$targets = @()
if ($Target -ne '') {
    $targets += $Target
} else {
    if (-not $DelphiOnly) { $targets += (Join-Path $Repo 'demos\lazarus\binary') }
    if (-not $LazarusOnly) { $targets += (Join-Path $Repo 'demos\delphi\binary') }
}

$dlls = Get-ChildItem -LiteralPath $Here -Filter '*.dll' -File
if ($dlls.Count -eq 0) { throw "no DLL found next to $($MyInvocation.MyCommand.Path)" }

foreach ($t in $targets) {
    New-Item -ItemType Directory -Force -Path $t | Out-Null
    foreach ($d in $dlls) {
        Copy-Item -LiteralPath $d.FullName -Destination (Join-Path $t $d.Name) -Force
    }
    Write-Host ("[runtime] DLLs -> {0}" -f $t)
    if ($ServiceExe -ne '') {
        if (-not (Test-Path -LiteralPath $ServiceExe)) { throw "service exe not found: $ServiceExe" }
        Copy-Item -LiteralPath $ServiceExe -Destination (Join-Path $t 'sam3_service.exe') -Force
        Write-Host ("[runtime] sam3_service.exe -> {0}" -f $t)
    }
    if ($ModelDir -ne '') {
        $srcGguf = Join-Path $ModelDir ("sam3-image-{0}.gguf" -f $Variant)
        $srcMap = $srcGguf + '.tensor_map.json'
        $bpe = Join-Path $Repo 'cpp\assets\bpe_simple_vocab_16e6.txt.gz'
        if (-not (Test-Path -LiteralPath $srcGguf)) { throw "weights not found: $srcGguf (run download_models.py first)" }
        if (-not (Test-Path -LiteralPath $srcMap)) { throw "tensor map not found: $srcMap" }
        Copy-Item -LiteralPath $srcGguf -Destination (Join-Path $t 'sam3_model.gguf') -Force
        Copy-Item -LiteralPath $srcMap -Destination (Join-Path $t 'sam3_model.gguf.tensor_map.json') -Force
        if (Test-Path -LiteralPath $bpe) {
            Copy-Item -LiteralPath $bpe -Destination (Join-Path $t 'sam3_bpe.txt.gz') -Force
        }
        Write-Host ("[runtime] {0} model files -> {1}" -f $Variant, $t)
    }
}
Write-Host '[runtime] done'