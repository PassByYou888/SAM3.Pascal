# demos/runtime — demo runtime components

Prebuilt DLLs the demos need at run time (the LingoFuse IPC runtime and the mimalloc allocator). Model weights and `sam3_service.exe` are **not** shipped here: download or build them, then stage them with the script below.

## Files

- `LingoFuse64.dll` — LingoFuse IPC runtime used by the Pascal client (MIT).
- `z_ipc_64.dll` — local IPC transport of LingoFuse (MIT).
- `mimalloc64.dll`, `mimalloc-redirect.dll` — mimalloc allocator (Microsoft, MIT).
- `z.dll` — Z helper runtime (MIT).
- `copy_runtime.ps1` / `copy_runtime.cmd` — copy the DLLs into `demos/lazarus/binary` and `demos/delphi/binary`; optional arguments also stage `sam3_service.exe` and the model triplet.

## Copy the DLLs

```powershell
cd demos\runtime
.\copy_runtime.ps1
```

Copies the five DLLs into `demos\lazarus\binary\` and `demos\delphi\binary\` (directories are created when missing).

## Stage the service and the model as well

```powershell
# weights downloaded to cpp\gguf first (see "Model download" in README_en.md)
.\copy_runtime.ps1 -ServiceExe ..\..\cpp\deploy\sam3_service.exe -ModelDir ..\..\cpp\gguf -Variant f16
```

Copies `sam3_service.exe`, `sam3_model.gguf`, `sam3_model.gguf.tensor_map.json` and `sam3_bpe.txt.gz` next to the demo executables (the service looks for these fixed names beside itself). Alternatively run `download_models.py --deploy-dir demos/lazarus/binary` from the repository root to stage the model files in one step.

## Options

- `-ServiceExe <path>` — copied as `sam3_service.exe`.
- `-ModelDir <dir>` — directory holding `sam3-image-<variant>.gguf` and its `.tensor_map.json` (`cpp\gguf`).
- `-Variant f16|q8_0|f32` — precision to stage, default `f16`.
- `-Target <dir>` — stage into one explicit directory instead of both demo directories.
- `-LazarusOnly` / `-DelphiOnly` — restrict to one suite.

Licenses: LingoFuse, z_ipc and z are MIT (`LICENSES/LingoFuse-MIT.txt`); mimalloc is MIT (`LICENSES/mimalloc-MIT.txt`). See section 4 of `THIRD_PARTY_NOTICES.md`.