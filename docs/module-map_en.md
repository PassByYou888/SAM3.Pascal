# Unit map

## 1. `src/` — client library (6 units, 3,805 physical lines / 2,879 code lines)

- **`Z.Sam3.API.pas`** (988 lines) — protocol and client: binary request layout (`Sam3_Build_*`), JSON response parsing (`Sam3_Parse_Response` via `Z.Json`), text/bytes conversion, UID-notification artifact collection, `TSam3_Client` (`Start`, `Stop`, `Query_Info`, `Segment_Text`, `Segment_Point`, `Segment_Box`, `Segment_Rich`). No UI or raster dependency.
- **`Z.Sam3.Runtime.pas`** (663 lines) — service lifecycle: `Sam3_Exe_Dir`, `Sam3_Service_Exe_Path`, `Sam3_Service_Files_Present`, `Sam3_Endpoint` (`SAM3_ENDPOINT` or `ipc:sam3_svc`), `Sam3_Service_Find` / `Sam3_Service_Process_Running`, `Sam3_Launch_Service`, `Sam3_Boot` and the async `Sam3_Boot_Async*` family, `Sam3_Shutdown`. Installs `Sam3_Boot_Hook` into `Z.Sam3.API` so the dependency stays one-way.
- **`Z.Sam3.Raster.pas`** (294 lines) — service PNG artifacts and source photos to `TMRaster` (`Sam3_Raster_From_Bytes` / `_File`), mask blending (`Sam3_Blend_Mask`), box drawing (`Sam3_Draw_Box`), composed preview (`Sam3_Compose_Preview` + `TSam3_Compose_Options`). Pure `Z.MemoryRaster`, no FMX.
- **`Z.Sam3.Morph.pas`** (677 lines) — mask clean-up chain: median denoise, Gaussian + threshold, open/close, hole fill, island prune, spline contour smoothing (`TSam3_Morph_Options`, `C_Sam3_Morph_Off` / `C_Sam3_Morph_Clean`, `Sam3_Morph_Apply`, `Sam3_Morph_Smooth_Graph`, `TSam3_Morph_Timing`). Operators are self-contained.
- **`Z.Sam3.Post.pas`** (514 lines) — post-processing: connected-component statistics (`TSam3_Blob`), rule verdicts (`TSam3_Post_Rules`, `C_Sam3_Post_Rules_Any/Object`), `Sam3_Post_Run`, reports and drawing, rule text parsing (`Sam3_Post_Rules_Parse`).
- **`Z.Sam3.Geometry.pas`** (669 lines) — mask to binary to segmentation to polygon graph (`Sam3_Geometry_From_Mask` / `_Multi`), measurements (`TSam3_Geo_Stats`, `Sam3_Geo_Stats_Of` / `_Multi`), hole pruning, drawing, JSON, rasterising back to an image (`Sam3_Geo_Render` / `_Multi`).

## 2. `dep/` — dependency closure (320 files, 64.0 MB, flat)

By family (file counts, total 320):

- **AGG 2.4 / AggPasMod (`Z.Agg.*`)** — 158 files (134 `.pas` + 24 `.inc`): 2D anti-aliased vector rasteriser behind polygon graphs and rendering.
- **`Z.Core.*` core (20)** — `Z.Core`, `Z.Core.API`, `Z.Core.Atomic`, `Z.Core.AtomVar`, `Z.Core.BigList`, `Z.Core.Compatible`, `Z.Core.ComputeThread`, `Z.Core.CPS`, `Z.Core.Critical`, `Z.Core.DelphiParallelFor`, `Z.Core.Endian`, `Z.Core.FPCParallelFor`, `Z.Core.Hash_Pair`, `Z.Core.Hash_Tool`, `Z.Core.Intermediate`, `Z.Core.MT19937`, `Z.Core.OrderData`, `Z.Core.SoftSynchronize`, `Z.Core.ThreadPost`, `Z.Core.Timer`.
- **Other Z base and helper units (59)** — `Z.Json` / `Z.Json_delphi` / `Z.Json_fpc`, `Z.MemoryRaster` with `RasterClass` / `SequenceClass` / `API` / `Vertex` / `Font*` / `Morphology*` / `SigmaGaussian`, `Z.Geometry2D` / `Z.Geometry3D`, `Z.Geometry.Low` / `RectPacking` / `Split.*`, `Z.PascalStrings` / `Z.UPascalStrings` / `Z.UnicodeMixedLib`, `Z.TextDataEngine`, `Z.Expression`, `Z.DFE`, `Z.Compress` / `Z.LZ4_Pas` / `Z.Snappy_Pas`, `Z.HashList.Templet` / `Z.Line2D.Templet`, `Z.ListEngine`, `Z.MemoryStream`, `Z.FragmentBuffer`, `Z.Define`, `Z.Delphi.JsonDataObjects`, `lingofuse_import`, `Z.AES`, `Z.Int128`, `Z.IOThread`, `Z.Cadencer`, `Z.BulletMovementEngine`, `Z.Instance.Tool`, `Z.OpCode`, `Z.Parsing`, `Z.Notify`, `Z.Number`, `Z.Status*`, `Z.UReplace`, `Z.FPC.GenericList`, `MemoryRasterFont.zFont`, `MemoryRasterLargeFont.zFont`, and so on.
- **`Z.Cipher.*` (23)** — `Z.Cipher.pas`, `Z.Cipher.intf`, 21 `Z.Cipher.imp_*.inc` (Blowfish, Serpent, ...).
- **libwebp derivative (`Z.MemoryRaster.WEBP.*`)** — 12 (1 `.pas` + 11 `.inc`).
- **IJG JPEG (`Z.MemoryRaster.JPEG.*`)** — 11.
- **PNG codec (`Z.MemoryRaster.PNG.*`)** — 9.
- **pascal_jls (`Z.JLS.*`)** — 9.
- **ZDB persistence (`Z.ZDB*`)** — 7 (`Z.ZDB`, `Z.ZDB.HashField_LIB`, `Z.ZDB.HashItem_LIB`, `Z.ZDB.ItemStream_LIB`, `Z.ZDB.ObjectData_LIB`, `Z.ZDB2`, `Z.ZDB2.FileEncoder`; needed by the Delphi drawing chain).
- **MD5 assembly (`Z.MD5*`)** — 5 (`Z.MD5.pas`, `Z.MD5_32/64.asm`, `Z.MD5_32/64.obj`).
- **Font resources** — 6: `MemoryRaster_DefaultFont.RES`, `MemoryRaster_LargeFont.RES`, two `.rc`, two `.zFont` (the two `.zFont` files are counted among the 59 units above; see THIRD_PARTY_NOTICES section 1.10).
- **Z.DrawEngine (3)** — `Z.DrawEngine.pas`, `Z.DrawEngine.LCL.OpenGL.pas`, `Z.DrawEngine.SlowFMX.pas`.

Export rules: `{$I ..\Z.Define.inc}` became `{$I Z.Define.inc}`; no subdirectories; `Z.AES` / `Z.Int128` are the Z-H265 clean-room versions. Per-file origin and licenses: `THIRD_PARTY_NOTICES.md`.

## 3. `demos/` — demos and shared units

- `demos/lazarus/Common/` — `Sam3Port.Kit.pas` (side-file naming, switches, log, capture, paint, boot helper, safe file IO), `Sam3Port.Audit.pas` (form self-check: control walk, anchors, grow/shrink/restore comparison), `Sam3Port.MorphUI.pas` (LCL clean-up switches).
- `demos/delphi/Common/` — `Z.Sam3.FMX.pas` (window capture via `PrintWindow`), `Z.Sam3.MorphUI.pas` (FMX clean-up switches).
- `demos/lazarus/_3xx_*` — 31 LCL projects (`_310` to `_340`).
- `demos/delphi/_3xx_*` — 30 FMX projects (`_310` to `_339`).
- `demos/screenshots/{lazarus,delphi}/` — 59 JPGs (see `docs/screenshots_en.md`).
- `demos/runtime/` — 5 DLLs + `copy_runtime.ps1` / `.cmd` + bilingual README.

## 4. `cpp/` — C++ engine (1,933 files, 19.8 MB; of which `third_party/ggml` is 1,821)

- `src/` (14) — pipeline implementation: vision trunk, text encoder, encoder fusion, decoder, grounding / segmentation heads, gguf_model, tokenizer.
- `include/` (14) — matching headers and `sam3/pipeline.h`.
- `LF/` (11, 1.3 MB) — LingoFuse C runtime (`LingoFuse.c/.h/.hpp`), `sam3_api.hpp`, `sam3_segment.cpp`, `sam3_verify.cpp`, `sam3-api-service.cpp`, `sam3-api-test.cpp`, `lf_io.hpp`, `lf_http_bridge_client.hpp`, `json.hpp`.
- `sam3_service_lf/` — IPC service: `src/sam3_service.cpp`, `CMakeLists.txt`, `build_service.ps1`, `README.md`.
- `tools/` (33) — C++ CLI tools (`sam3_inspect`, `sam3_profile`, `sam3_rich_probe`, `sam3_vision_trunk`, `sam3_decoder`, ...) and Python reference scripts (`export_*_reference.py`, `compare_*_reference.py`, `convert_mlx_sam3_to_gguf.py`, `hybrid_grounding.py`, `fidelity.py`, ...).
- `scripts/` — `fetch_models.py` (ModelScope download, stdlib only, resumable, SHA256).
- `assets/` — `bpe_simple_vocab_16e6.txt.gz` (CLIP BPE vocabulary).
- `gguf/` — tensor sidecar JSONs (`tensor_map.json`, `tensor_info.json`, `quant_report.json`, 951 KB) and `README.md`; no `.gguf`.
- `bindings/python/` (5), `bindings/rust/` (4) — Python (pybind11) and Rust bindings.
- `third_party/ggml/` (1,821) — read-only copy of upstream ggml (MIT).
- `zlib_static/` — `include/zlib.h`, `include/zconf.h`, `build_zlib.bat`.
- Root scripts: `build_cpu.ps1`, `build_cuda.ps1`, `generate_vs_cpu.ps1`, `generate_vs_cuda.ps1`, `check_env.ps1`, `clean.ps1`.
- Documents: `README.md` (English), `MODELS.md`, `SAM3CPP_知识库.md`, `SAM3CPP_CAPABILITY_REPORT.md`.

## 5. Repository root

- `README.md` / `README_en.md` — Chinese / English overview with the 59-screenshot gallery.
- `llms.txt` — compact repository index for language models.
- `LICENSE` (MIT, Copyright (c) 2026 老张), `LICENSE_OVERVIEW.md`, `THIRD_PARTY_NOTICES.md`, `LICENSES/`, `cpp/LICENSE` (Apache-2.0).
- `PLATFORM_COMPATIBILITY.md` — platform, compiler and compatibility specification.
- `download_models.py` — root entry for model download and staging.
- `.gitignore`, `.gitattributes`.
- `docs/` — bilingual documentation (this directory).