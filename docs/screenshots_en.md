# Screenshot index and masking notes

The repository ships 59 demo window screenshots, all under `demos/screenshots/`, and each one is embedded once in the gallery at the end of the root `README.md` and `README_en.md`.

## Layout

- `demos/screenshots/lazarus/` — 31 JPGs, one per demo `_310` to `_340`, named `<demo>_screen.jpg`.
- `demos/screenshots/delphi/` — 28 JPGs, one per demo `_310` to `_316` and `_319` to `_339`, same naming.
- Missing: `_340_Sam3_Geo_Islands` exists in the Lazarus suite only, so it has no Delphi capture; the Delphi captures of `_317_Sam3_Rich_Presence` and `_318_Sam3_Rich_Geometry` never existed in the original suite and are not fabricated here.

## Origin and masking

- Every image is a window capture taken by the demo itself in unattended `--auto` mode (original PNG), not a redrawn mock-up.
- Before entering the repository each image was converted to JPG (quality 50). The bottom of each window is the built-in run log, which on the original machine printed absolute paths and shared-drive paths.
- All 59 PNGs were OCR-scanned; drive-letter path strings in the log panes were masked, then converted to JPG, and a re-check found 0 leftovers. Business content — model settings, timings, instance counts, geometry metrics — is left intact.
- Screenshots illustrate the UI layout and output shape and carry values from the original machine; the actual run on the verification machine is recorded in `docs/verification_en.md`.

## Correspondence with the demo list

- Every caption matches the 31-topic list in `demos/README_en.md`: one caption line per image with topic number, demo name and artifact.
- A Lazarus and a Delphi capture with the same demo name show the same topic in the two UI frameworks: the Lazarus window is built from LCL controls with OpenGL surfaces read back from their framebuffers; the Delphi window is FMX captured with GDI `PrintWindow`.

## File list

- Lazarus (31): `_310_Sam3_Text_Segment`, `_311_Sam3_Point_Prompt`, `_312_Sam3_Prompt_Sweep`, `_313_Sam3_Service_Monitor`, `_314_Sam3_Mask_Geometry`, `_315_Sam3_Geometry_Sweep`, `_316_Sam3_Geometry_Roi`, `_317_Sam3_Rich_Presence`, `_318_Sam3_Rich_Geometry`, `_319_Sam3_Morph_Compare`, `_320_Sam3_Session_Bench`, `_321_Sam3_Export_Pack`, `_322_Sam3_Threshold_Sweep`, `_323_Sam3_Semantic_Map`, `_324_Sam3_Geometry_SVG`, `_325_Sam3_Instance_Crops`, `_326_Sam3_HTML_Report`, `_327_Sam3_Mask_Intersect`, `_328_Sam3_Semantic_vs_Mask`, `_329_Sam3_Batch_Prompts`, `_330_Sam3_Api_Smoke`, `_331_Sam3_Geometry_Simplify`, `_332_Sam3_Mask_Union`, `_333_Sam3_Geo_SVG_Light`, `_334_Sam3_Overlay_Tint`, `_335_Sam3_Mask_Morph`, `_336_Sam3_Dataset_Labels`, `_337_Sam3_Multi_Labels`, `_338_Sam3_Cutout_Pack`, `_339_Sam3_Label_Review`, `_340_Sam3_Geo_Islands`.
- Delphi (28): the same numbers without `_317`, `_318`, `_340`.