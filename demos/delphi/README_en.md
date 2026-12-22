# demos/delphi — 30 Delphi (FMX) demos

Thirty standalone projects numbered `_310` to `_339` (**no `_340_Sam3_Geo_Islands`**; that topic exists in the Lazarus suite only), five files per directory.

## Layout

- `<demo>/<demo>.dproj` — Delphi project file, the `msbuild` input.
- `<demo>/<demo>.dpr` — program entry point.
- `<demo>/<demo>_Frm.pas` / `_Frm.fmx` — form logic and FMX form layout.
- `<demo>/<demo>.res` — project resource (binary, never transcoded).
- `Common/Z.Sam3.FMX.pas` — FMX-side helpers: the demo captures its own window before closing and stores it beside the exe (GDI `PrintWindow` wrapper), plus `Sam3BootOrLaunch` (probe / spawn / wait-for-ready boot helper).
- `Common/Z.Sam3.MorphUI.pas` — the FMX half of the mask clean-up switches (four check boxes plus one caption bound to the four stages in `Z.Sam3.Morph`).

## Build

Project files carry the repository-relative search path `DCC_UnitSearchPath = ..\Common;..\..\..\src;..\..\..\dep`, the output directory `DCC_ExeOutput = ..\binary` and the unit output `DCC_DcuOutput = ..\Temp\dcu\$(Platform)\$(Config)`. Release / Win64 is the supported configuration.

```cmd
cd demos\delphi\_310_Sam3_Text_Segment
call "<Studio>\bin\rsvars.bat"
msbuild /nologo /t:Build /p:Config=Release /p:Platform=Win64 _310_Sam3_Text_Segment.dproj
```

(`<Studio>` is the Embarcadero Studio 37.0 installation folder, by default `Program Files (x86)\Embarcadero\Studio\37.0`; substitute your local path.)

All 30 projects (sequential):

```powershell
Get-ChildItem demos\delphi\_3* -Directory | ForEach-Object {
    msbuild /nologo /t:Build /p:Config=Release /p:Platform=Win64 (Join-Path $_.FullName ($_.Name + '.dproj'))
}
```

- Verified with Delphi Studio 37.0, Release / Win64: 30/30 compiled, about 61 s with eight parallel jobs; about 15 s per project. Executables land in `demos\delphi\binary\` (about 20 MB each).
- Parallel builds pass a per-project `DCC_DcuOutput` (`/p:DCC_DcuOutput=..\Temp\dcu\<demo>`) so dcu files are not shared between jobs; sequential builds can use the project default.
- Note: in the original project files `_319` to `_339` had `<MainSource>` / `<ProjectName>` / `DCCReference` still naming `_310_Sam3_Text_Segment`, and `_317`, `_318` carried machine-absolute search paths. Before release every `.dproj` was rewritten to its own project name and repository-relative paths (see "Naming and migration notes" in `README_en.md`).
- Note: the original Delphi forms called `Z.Sam3.Runtime.Sam3_Boot` only, and that function connects without spawning the service, so a freshly copied folder required a hand-started `sam3_service.exe`. Before release `Common/Z.Sam3.FMX.pas` gained `Sam3BootOrLaunch` with the same contract as the Lazarus helper, and the 29 form boot calls were switched to it (`_313` keeps its own polling logic; `_317` and `_318` also gained the unit reference). Both suites now behave the same: reuse a live service, otherwise spawn `sam3_service.exe` beside the exe and wait for the `ready: app=` banner before connecting. A Delphi demo leaves the service it spawned running (resident), so the next demo reuses it.

## Run

```powershell
cd demos\delphi\binary
.\_310_Sam3_Text_Segment.exe            # interactive
.\_310_Sam3_Text_Segment.exe --auto     # unattended
```

Same conventions as the Lazarus suite: probe the endpoint `ipc:sam3_svc` (or `SAM3_ENDPOINT`) and, via `Z.Sam3.FMX.Sam3BootOrLaunch`, start `sam3_service.exe` beside the exe and wait for the model to load when nothing answers; every demo except `_313` needs the input photo `<demo>_data.jpg` beside the exe. Where to put the DLLs, the service and the model is described in `demos/runtime/README_en.md`.

## Screenshots

28 captures under `demos/screenshots/delphi/`, named `<demo>_screen.jpg`. **`_317`, `_318` and `_340` have no Delphi capture** (`_340` has no Delphi project; `_317` and `_318` have Lazarus captures only). See `demos/README_en.md` for the full list.