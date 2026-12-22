# demos — two demo suites

Runnable samples for the SAM3.Pascal client library (`../src/Z.Sam3.*`). The same 30 topics are written twice, once per UI framework:

- `lazarus/` — 31 Lazarus / FPC (LCL) projects, numbered `_310` to `_340` (includes `_340_Sam3_Geo_Islands`).
- `delphi/` — 30 Delphi (FMX) projects, numbered `_310` to `_339`; **`_340` is not present** (that topic was only ported to Lazarus).
- `screenshots/` — 59 window captures: 31 under `lazarus/`, 28 under `delphi/` (Delphi has no capture for `_317`, `_318` and `_340`).
- `runtime/` — the five DLLs the demos load at run time plus the copy script; `runtime/README.md` explains how to stage `sam3_service.exe` and the model files.

## Shared conventions

- One directory per project, named `_3xx_Sam3_Topic`. A Lazarus directory holds four files (`.lpi`, `.lpr`, `*Form.pas`, `*Form.lfm`); a Delphi directory holds five (`.dproj`, `.dpr`, `*_Frm.pas`, `*_Frm.fmx`, `.res`).
- Project files carry **repository-relative search paths**: `OtherUnitFiles="..\Common;..\..\..\src;..\..\..\dep"` in `.lpi`, `DCC_UnitSearchPath` in `.dproj`. No global library path is required. Lazarus writes executables to `lazarus/binary/<demo>.exe` and intermediates to `lazarus/Temp/dcu/<demo>/`; Delphi writes Release/Win64 executables to `delphi/binary/<demo>.exe`.
- Every window states its purpose on the first intro line and its click path on the second; body text is at least 12 pt.
- Every demo accepts `--auto` (run unattended, write its artifacts, close) and `--auto=<prompt>` (override the default prompt). `_310` to `_319` also accept `--morph=denoise,morph,prune,smooth`, `--noboot` and `--no-shot`.
- Each demo probes the service endpoint (default `ipc:sam3_svc`, override with the `SAM3_ENDPOINT` environment variable). If nothing answers it starts `binary\sam3_service.exe`, waits for readiness and logs how long that took; an already running service is reused (`_313` and `_320` demonstrate this).
- Artifacts live beside the executable and are named `<exe base>_<what>.<ext>`: input photo `_data.jpg`, `_result.json`, masks and renders `_out.png` and friends, `_run.log`, `_screen.png`.

## The 31 topics

- **`_310_Sam3_Text_Segment`** — text prompt to mask, the reference port; `_result.json`, mask PNG.
- **`_311_Sam3_Point_Prompt`** — point and box prompts instead of text; `_result.json`.
- **`_312_Sam3_Prompt_Sweep`** — one photo, three prompts, three previews; `_sheet.png`.
- **`_313_Sam3_Service_Monitor`** — polls `sam3_info` and paints the answer with Z.DrawEngine; `_run.log`.
- **`_314_Sam3_Mask_Geometry`** — mask becomes a Z polygon graph, measured nine ways; `_result.json`.
- **`_315_Sam3_Geometry_Sweep`** — same mask stream at three tolerances; `_result.json`.
- **`_316_Sam3_Geometry_Roi`** — geometry drives the next step (an ROI crop, not the mask); `_roi.png`.
- **`_317_Sam3_Rich_Presence`** — rich prompt: presence, semantic map, top-k instances; `_result.json`.
- **`_318_Sam3_Rich_Geometry`** — rich prompt with geometry combinations and session reuse; `_result.json`.
- **`_319_Sam3_Morph_Compare`** — clean-up chain, five stages side by side with IoU per stage; `_compare.png`.
- **`_320_Sam3_Session_Bench`** — session reuse benchmark; `_bench.csv`.
- **`_321_Sam3_Export_Pack`** — one inference, a complete deliverable pack; `_321_pack\`.
- **`_322_Sam3_Threshold_Sweep`** — confidence threshold sweep, five inferences; `_sweep.csv`.
- **`_323_Sam3_Semantic_Map`** — coarse semantic map next to the exact mask; `_map.png`.
- **`_324_Sam3_Geometry_SVG`** — mask to vector SVG, all regions, holes preserved; `_outline.svg`.
- **`_325_Sam3_Instance_Crops`** — one shot, one folder of instance crops; `_325_crops\`.
- **`_326_Sam3_HTML_Report`** — one segmentation, one self-contained HTML report; `_326_report\`.
- **`_327_Sam3_Mask_Intersect`** — two concepts, two masks, one set diagram; `_set.png`.
- **`_328_Sam3_Semantic_vs_Mask`** — coarse semantic map against the exact mask; `_result.json`.
- **`_329_Sam3_Batch_Prompts`** — prompt list in, labelled batch out; `_329_batch\`.
- **`_330_Sam3_Api_Smoke`** — deployment self-check for the whole chain; `_result.json`.
- **`_331_Sam3_Geometry_Simplify`** — polygon simplification ladder for one mask; `_ladder.png`.
- **`_332_Sam3_Mask_Union`** — every instance of one prompt merged into one union mask; `_union.png`.
- **`_333_Sam3_Geo_SVG_Light`** — light SVG export measured against the mask; `_result.json`.
- **`_334_Sam3_Overlay_Tint`** — mask tinting at four opacities; `_tint.png`.
- **`_335_Sam3_Mask_Morph`** — binary morphology erode / dilate / open / close with IoU; `_result.json`.
- **`_336_Sam3_Dataset_Labels`** — mask to training labels, then the files are read back; `_check.png`.
- **`_337_Sam3_Multi_Labels`** — point prompt, several objects, COCO / YOLO labels for each; `_coco_multi.json`.
- **`_338_Sam3_Cutout_Pack`** — matte: RGBA cutout, green plate, white plate; `_sheet.png`.
- **`_339_Sam3_Label_Review`** — YOLO / COCO label files read back and audited; `_review.png`.
- **`_340_Sam3_Geo_Islands`** — synthetic ring plus an island in the hole plus a square, every region measured; `_render.png` (Lazarus only).

## Screenshot index

- `screenshots/lazarus/`: one JPG per demo, `_310` to `_340`, named `<demo>_screen.jpg`.
- `screenshots/delphi/`: one JPG per demo, `_310` to `_316` and `_319` to `_339`, same naming; `_317`, `_318`, `_340` have no Delphi capture.
- Images are the demos' own screen captures converted to JPG (quality 50); absolute and shared-drive paths in the log panes were masked before the images entered the repository.

## Known limits

- The Delphi suite has no `_340`, and no Delphi captures exist for `_317` and `_318`.
- Both suites are fully Release-built (Lazarus 31/31, Delphi 30/30) and `_330_Sam3_Api_Smoke.exe --auto` was executed end-to-end with `sam3_service.exe` and the F16 model staged: 6/6 PASS on each suite (see `docs/verification_en.md`). The other 29 topics are build-verified with captures only, not run one by one.
- Text prompts use the CLIP BPE English vocabulary; Chinese prompts are not supported.
- See `lazarus/README_en.md`, `delphi/README_en.md` and `runtime/README_en.md` for build and run details.