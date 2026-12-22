# demos/lazarus — 31 Lazarus / FPC (LCL) demos

Thirty-one standalone projects numbered `_310` to `_340`, four files per directory. Build outputs and run-time dependencies are not committed.

## Layout

- `<demo>/<demo>.lpi` — Lazarus project file, the `lazbuild` input.
- `<demo>/<demo>.lpr` — program entry point.
- `<demo>/<demo>Form.pas` / `<demo>Form.lfm` — form logic and form layout (UI lives only in the `.lfm`).
- `Common/Sam3Port.Kit.pas` — shared plumbing: `Sam3ExeDir` / `Sam3ExeBase` / `Sam3SideFile` (side-file naming next to the exe), command-line parsing (`HasCmd` / `CmdValue` / `CmdInt`), the run log (`OpenStream` / `Note` / `CloseFile` / `DrainTo`), window capture (`Sam3CaptureForm`, internally `PrintWindow`), `Sam3PaintRaster` to paint a `TMRaster` on a `TDrawEngine`, `Sam3BootOrLaunch` to start or reuse the service, and non-raising file helpers.
- `Common/Sam3Port.Audit.pas` — form self-check: walks the controls, checks anchors, grows and shrinks the window and compares control rectangles; the log line `restored 1280x820, 0 mismatch(es) in total` comes from here.
- `Common/Sam3Port.MorphUI.pas` — the LCL half of the mask clean-up switches (four check boxes plus one caption); the Delphi counterpart is `Z.Sam3.MorphUI`.

## Build

Project files carry repository-relative search paths:

- `OtherUnitFiles="..\Common;..\..\..\src;..\..\..\dep"`
- `UnitOutputDirectory="..\Temp\dcu\<demo>"`
- `TargetFilename="..\binary\<demo>.exe"` (relative inside the `.lpi`)

No global library path is needed, so the tree can be copied anywhere and built as is:

```powershell
cd demos\lazarus\_310_Sam3_Text_Segment
lazbuild _310_Sam3_Text_Segment.lpi
```

(`lazbuild` must be on PATH, or use its full path inside the Lazarus installation folder.)

All 31 projects (sequential, about 20 s each):

```powershell
Get-ChildItem demos\lazarus\_3* -Directory | ForEach-Object {
    & lazbuild -B (Join-Path $_.FullName ($_.Name + '.lpi'))
}
```

- Executables go to `demos\lazarus\binary\`, intermediates to `demos\lazarus\Temp\dcu\<demo>\` (both ignored by git).
- A cold build compiles the `dep/` closure into that project's dcu directory: about 22 s per project; all 31 finish in about 3 minutes with five parallel jobs.

## Run

```powershell
cd demos\lazarus\binary
.\_310_Sam3_Text_Segment.exe             # interactive: press the run button in the window
.\_310_Sam3_Text_Segment.exe --auto      # unattended: run, write artifacts, close
.\_310_Sam3_Text_Segment.exe --auto="red car"   # override the default prompt
.\_310_Sam3_Text_Segment.exe --morph=denoise,morph,prune,smooth --noboot --no-shot
```

- The service is not a prerequisite: each demo probes the endpoint (default `ipc:sam3_svc`, override with `SAM3_ENDPOINT`), starts `sam3_service.exe` beside the exe when nothing answers and logs how long that took; a running service is reused.
- Files needed beside the exe: `LingoFuse64.dll`, `z_ipc_64.dll`, `mimalloc64.dll`, `mimalloc-redirect.dll`, `z.dll` (copy from `demos/runtime`, or run `demos\runtime\copy_runtime.ps1`); `sam3_service.exe`, `sam3_model.gguf`, `sam3_model.gguf.tensor_map.json`, `sam3_bpe.txt.gz` (build/download and stage yourself).
- Every demo except `_313` (service monitor) and `_340` (synthetic image) needs its input photo `<demo>_data.jpg` beside the exe. All 29 were the same ~87 KB ordinary photo in the original run; the repository does not ship it (unknown license). Supply any JPG under that name, e.g. `Copy-Item my.jpg _310_Sam3_Text_Segment_data.jpg`. Without it the demo reports `source image missing` in the window and the log and exits.

## Screenshots

31 captures under `demos/screenshots/lazarus/`, one per demo, named `<demo>_screen.jpg`. See `demos/README_en.md` for the list and the root `README_en.md` for the gallery.

## Known differences

- `_310` to `_319` parse `ParamStr` themselves and accept the extra switches `--morph=`, `--noboot`, `--no-shot`; `_320` to `_340` use `HasCmd` / `CmdValue` from `Sam3Port.Kit` and accept `--auto` and `--auto=<prompt>` only. The two parsers are porting history, not a bug.
- Text prompts use the CLIP BPE English vocabulary; Chinese prompts are not supported.