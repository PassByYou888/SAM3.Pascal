# Pascal side: dependency closure, build and run

## 1. What lives on the Pascal side

- `src/` — the SAM3 client library, 6 units: `Z.Sam3.API`, `Z.Sam3.Runtime`, `Z.Sam3.Raster`, `Z.Sam3.Post`, `Z.Sam3.Morph`, `Z.Sam3.Geometry` (see `docs/api_en.md`).
- `dep/` — the transitive dependency closure of `src/` and `demos/`: 320 files (`.pas`, `.inc`, `.rc`, `.RES`, `.zFont`, `.asm`, `.obj`) kept flat in one directory.
- `demos/lazarus/`, `demos/delphi/` — the two demo suites (each directory has its own `README_en.md`).
- `demos/runtime/` — five runtime DLLs and the copy script.

## 2. How the closure was exported

1. Starting from the `uses` clauses of `src/*.pas`, `demos/lazarus/**` (including `Common`) and `demos/delphi/**` (including `Common`), units were resolved recursively by name against the home library root.
2. Every `{$I ...}` include referenced by a closure unit was pulled in; `{$I ..\Z.Define.inc}` and `{$I ../Z.Define.inc}` were rewritten to `{$I Z.Define.inc}` to match the flat `dep/`.
3. The Lazarus (LCL) demos compile from the FPC closure alone; the Delphi demos and the `Z.Sam3.*` units additionally need a small part of the FMX drawing chain under Delphi, so 9 Delphi-side units were added (`Z.DrawEngine.SlowFMX`, `Z.IOThread`, `Z.MediaCenter`, `Z.ZDB`, `Z.ZDB.HashField_LIB`, `Z.ZDB.HashItem_LIB`, `Z.ZDB.ItemStream_LIB`, `Z.ZDB.ObjectData_LIB`, `Z.ZDB2.FileEncoder`), together with the font and MD5 resources (`MemoryRaster_DefaultFont.RES`, `MemoryRaster_LargeFont.RES`, two `.rc`, two `.zFont`, `Z.MD5_32.asm`, `Z.MD5_64.asm`, `Z.MD5_32.obj`, `Z.MD5_64.obj`).
4. After export every include target resolves inside `dep/` (0 missing), and both suites cold-build from repository-relative paths only: Lazarus 31/31, Delphi 30/30 (see `docs/verification_en.md`).
5. To lower license risk, `dep/Z.AES.pas` and `dep/Z.Int128.pas` were switched to the clean-room versions from the same Z-H265 family (same interface, re-verified with both compilers).

For the file families in `dep/` and their origin see `docs/module-map_en.md` and `THIRD_PARTY_NOTICES.md`.

## 3. Building the demos

### Lazarus (FPC 3.2.2 + Lazarus 4.8)

The `.lpi` declares `OtherUnitFiles="..\Common;..\..\..\src;..\..\..\dep"`, `UnitOutputDirectory="..\Temp\dcu\<demo>"` and `TargetFilename="..\binary\<demo>.exe"`:

```powershell
cd demos\lazarus\_310_Sam3_Text_Segment
lazbuild _310_Sam3_Text_Segment.lpi
```

### Delphi (Studio 37.0, Release / Win64)

The `.dproj` declares `DCC_UnitSearchPath = ..\Common;..\..\..\src;..\..\..\dep`, `DCC_ExeOutput = ..\binary` and `DCC_DcuOutput = ..\Temp\dcu\$(Platform)\$(Config)`:

```cmd
cd demos\delphi\_310_Sam3_Text_Segment
call "<Studio>\bin\rsvars.bat"
msbuild /nologo /t:Build /p:Config=Release /p:Platform=Win64 _310_Sam3_Text_Segment.dproj
```

Batch builds and known differences are described in `demos/lazarus/README_en.md` and `demos/delphi/README_en.md`. `<Studio>` is the Embarcadero Studio 37.0 installation folder (by default `Program Files (x86)\Embarcadero\Studio\37.0`); `lazbuild` must be on PATH or called by its full path.

## 4. Runtime file staging

Before a demo or your own program can run, the directory beside the exe needs:

1. The five DLLs from `demos/runtime` (`LingoFuse64.dll`, `z_ipc_64.dll`, `mimalloc64.dll`, `mimalloc-redirect.dll`, `z.dll`):
   ```powershell
   cd demos\runtime
   .\copy_runtime.ps1
   ```
2. `sam3_service.exe` (built with `cpp/sam3_service_lf/build_service.ps1`) and the model triplet (`sam3_model.gguf`, `sam3_model.gguf.tensor_map.json`, `sam3_bpe.txt.gz`):
   ```powershell
   # from the repository root: fetch F16 and stage it into a demo directory
   python download_models.py --deploy-dir demos\lazarus\binary
   # copy the service exe and the DLLs into the same directory
   .\demos\runtime\copy_runtime.ps1 -ServiceExe <your build output>\sam3_service.exe
   ```
3. Every demo except `_313` and `_340` also needs the input photo `<demo>_data.jpg` beside the exe (the default prompt's subject). All 29 used the same ordinary photo in the original suite; the repository does not ship it — supply any JPG under that name.

## 5. Running

```powershell
cd demos\lazarus\binary
.\_330_Sam3_Api_Smoke.exe --auto      # six deployment checks: info / text / point / box / rich mask / geometry
.\_310_Sam3_Text_Segment.exe --auto   # text-prompt segmentation
```

- Without a running service each demo starts `sam3_service.exe` itself and waits for readiness; an existing service is reused.
- Endpoint default `ipc:sam3_svc`, overridable with the `SAM3_ENDPOINT` environment variable.
- Artifacts are written beside the exe as `<exe base>_<what>.<ext>`; the run log `_run.log` records per-step timings, the window self-check and the service boot time.

## 6. Using the library in your own program

In a Delphi or Lazarus/FPC project:

- Add `src` and `dep` to the search path (Delphi: `DCC_UnitSearchPath`; FPC: `-Fu` or `OtherUnitFiles` in the `.lpi`) and copy the DLLs from `demos/runtime` beside your exe.
- Use `Z.Sam3.API`, `Z.Sam3.Runtime` and, as needed, `Z.Sam3.Raster` / `Z.Sam3.Post` / `Z.Sam3.Morph` / `Z.Sam3.Geometry`. For spawn-on-demand borrow `Sam3BootOrLaunch` from the demo Common units (Lazarus: `demos/lazarus/Common/Sam3Port.Kit.pas`; Delphi: `demos/delphi/Common/Z.Sam3.FMX.pas`):

```pascal
uses SysUtils, Classes, Z.Sam3.API, Z.Sam3.Runtime, Sam3Port.Kit; // Delphi: Z.Sam3.FMX

var C: TSam3_Client; Job: TSam3_Job; Img: TBytes; Err: string;
begin
  C := TSam3_Client.Create(Sam3_Endpoint);      // default ipc:sam3_svc, honours SAM3_ENDPOINT
  try
    if not Sam3BootOrLaunch(C, Sam3_Endpoint, Err) then raise Exception.Create(Err);
                                                 // reuse a live service, else spawn sam3_service.exe beside the exe
    Img := ...;                                  // any JPG/PNG bytes
    if C.Segment_Text('person', Img, 180000, 8000, Job) and Job.Ok then
      // Job.Detections / Job.Artifacts (overlay.png, det_0.mask.png ...)
      ;
  finally
    C.Free;
  end;
end;
```

- When the service is already running (started by you or another program), call `Z.Sam3.Runtime.Sam3_Boot(C, Sam3_Endpoint, Err)` alone: it makes one connection attempt and polls `sam3_info` for 15 seconds; it never spawns a process. `Sam3_Launch_Service` only spawns the process and returns immediately, without waiting for the model to load.
- Parameter meanings and all methods are in `docs/api_en.md`; `Sam3Port.Kit` / `Z.Sam3.FMX` also offer ready-made logging, screen capture and boot helpers.