# 单元地图

## 1. `src/` — 客户端库（6 个单元，3,805 物理行 / 2,879 代码行）

- **`Z.Sam3.API.pas`**（988 行）— 协议与客户端。二进制请求布局（`Sam3_Build_*`）、JSON 响应解析（`Sam3_Parse_Response`，走 `Z.Json`）、文本↔字节转换、UID 通知产物归集、`TSam3_Client`（`Start` / `Stop` / `Query_Info` / `Segment_Text` / `Segment_Point` / `Segment_Box` / `Segment_Rich`）。不依赖 UI 与光栅。
- **`Z.Sam3.Runtime.pas`**（663 行）— 服务生命周期：`Sam3_Exe_Dir`、`Sam3_Service_Exe_Path`、`Sam3_Service_Files_Present`、`Sam3_Endpoint`（读 `SAM3_ENDPOINT`，默认 `ipc:sam3_svc`）、`Sam3_Service_Find` / `Sam3_Service_Process_Running`、`Sam3_Launch_Service`、`Sam3_Boot` 与异步 `Sam3_Boot_Async*`、`Sam3_Shutdown`。通过 `Sam3_Boot_Hook` 注入 `Z.Sam3.API`，保持依赖单向。
- **`Z.Sam3.Raster.pas`**（294 行）— 服务 PNG 产物与输入图 → `TMRaster`（`Sam3_Raster_From_Bytes/File`）、掩膜叠加（`Sam3_Blend_Mask`）、画框（`Sam3_Draw_Box`）、合成预览（`Sam3_Compose_Preview` + `TSam3_Compose_Options`）。纯 `Z.MemoryRaster`，无 FMX 依赖。
- **`Z.Sam3.Morph.pas`**（677 行）— 掩膜清理链：中值去噪、高斯平滑+阈值、开/闭运算、填洞、去小岛、轮廓样条平滑（`TSam3_Morph_Options`、`C_Sam3_Morph_Off` / `C_Sam3_Morph_Clean`、`Sam3_Morph_Apply`、`Sam3_Morph_Smooth_Graph`、`TSam3_Morph_Timing`）。像素算子自带，不依赖 Z 的形态学对象。
- **`Z.Sam3.Post.pas`**（514 行）— 清理后处理：连通域统计（`TSam3_Blob`）、规则判定（`TSam3_Post_Rules`、`C_Sam3_Post_Rules_Any/Object`）、`Sam3_Post_Run`、报告与绘制、规则文本解析（`Sam3_Post_Rules_Parse`）。
- **`Z.Sam3.Geometry.pas`**（669 行）— 掩膜 → 二值 → 分割 → 多边形图（`Sam3_Geometry_From_Mask` / `_Multi`）、度量（`TSam3_Geo_Stats`、`Sam3_Geo_Stats_Of` / `_Multi`）、去小洞、绘制、JSON、栅格化回图（`Sam3_Geo_Render` / `_Multi`）。

## 2. `dep/` — 依赖闭包（320 个文件，64.0 MB，扁平）

按文件族统计（括号内为文件数，合计 320）：

- **AGG 2.4 / AggPasMod（`Z.Agg.*`）** — 158 个（134 `.pas` + 24 `.inc`），2D 抗锯齿矢量光栅化，多边形图与渲染的基础。
- **Z.Core 前缀核心（20 个）** — `Z.Core`、`Z.Core.API`、`Z.Core.Atomic`、`Z.Core.AtomVar`、`Z.Core.BigList`、`Z.Core.Compatible`、`Z.Core.ComputeThread`、`Z.Core.CPS`、`Z.Core.Critical`、`Z.Core.DelphiParallelFor`、`Z.Core.Endian`、`Z.Core.FPCParallelFor`、`Z.Core.Hash_Pair`、`Z.Core.Hash_Tool`、`Z.Core.Intermediate`、`Z.Core.MT19937`、`Z.Core.OrderData`、`Z.Core.SoftSynchronize`、`Z.Core.ThreadPost`、`Z.Core.Timer`。
- **其余 Z 系基础与工具单元（59 个）** — `Z.Json` / `Z.Json_delphi` / `Z.Json_fpc`、`Z.MemoryRaster` 及 `RasterClass` / `SequenceClass` / `API` / `Vertex` / `Font*` / `Morphology*`（分割与几何构建）/ `SigmaGaussian`、`Z.Geometry2D` / `Z.Geometry3D`、`Z.Geometry.Low` / `RectPacking` / `Split.*`、`Z.PascalStrings` / `Z.UPascalStrings` / `Z.UnicodeMixedLib`、`Z.TextDataEngine`、`Z.Expression`、`Z.DFE`、`Z.Compress` / `Z.LZ4_Pas` / `Z.Snappy_Pas`、`Z.HashList.Templet` / `Z.Line2D.Templet`、`Z.ListEngine`、`Z.MemoryStream`、`Z.FragmentBuffer`、`Z.Define`、`Z.Delphi.JsonDataObjects`、`lingofuse_import`、`Z.AES`、`Z.Int128`、`Z.IOThread`、`Z.Cadencer`、`Z.BulletMovementEngine`、`Z.Instance.Tool`、`Z.OpCode`、`Z.Parsing`、`Z.Notify`、`Z.Number`、`Z.Status*`、`Z.UReplace`、`Z.FPC.GenericList`、`MemoryRasterFont.zFont`、`MemoryRasterLargeFont.zFont` 等。
- **Z.Cipher 密码实现（`Z.Cipher.*`）** — 23 个（`Z.Cipher.pas`、`Z.Cipher.intf`、21 个 `Z.Cipher.imp_*.inc`，含 Blowfish、Serpent 等）。
- **libwebp 派生（`Z.MemoryRaster.WEBP.*`）** — 12 个（1 `.pas` + 11 `.inc`）。
- **IJG JPEG（`Z.MemoryRaster.JPEG.*`）** — 11 个。
- **PNG 编解码（`Z.MemoryRaster.PNG.*`）** — 9 个。
- **pascal_jls（`Z.JLS.*`）** — 9 个。
- **ZDB 持久化（`Z.ZDB*`）** — 7 个（`Z.ZDB`、`Z.ZDB.HashField_LIB`、`Z.ZDB.HashItem_LIB`、`Z.ZDB.ItemStream_LIB`、`Z.ZDB.ObjectData_LIB`、`Z.ZDB2`、`Z.ZDB2.FileEncoder`，Delphi 绘制链需要）。
- **MD5 汇编（`Z.MD5*`）** — 5 个（`Z.MD5.pas`、`Z.MD5_32/64.asm`、`Z.MD5_32/64.obj`）。
- **字体资源** — 6 个：`MemoryRaster_DefaultFont.RES`、`MemoryRaster_LargeFont.RES`、对应两个 `.rc`、两个 `.zFont`（见 THIRD_PARTY_NOTICES 第 1.10 节；其中 2 个 `.zFont` 计入上面的 59 个单元文件里）。
- **Z.DrawEngine 绘制（3 个）** — `Z.DrawEngine.pas`、`Z.DrawEngine.LCL.OpenGL.pas`、`Z.DrawEngine.SlowFMX.pas`。
导出规则：`{$I ..\Z.Define.inc}` 一律改为 `{$I Z.Define.inc}`；无子目录；`Z.AES` / `Z.Int128` 为 Z-H265 clean-room 版本。逐项来源与许可见 `THIRD_PARTY_NOTICES.md`。

## 3. `demos/` — 演示与公共单元

- `demos/lazarus/Common/` — `Sam3Port.Kit.pas`（旁路文件命名、参数、日志、截屏、绘制、启动助手、文件读写）、`Sam3Port.Audit.pas`（窗体自检：控件遍历、锚点、放大缩小复位比对）、`Sam3Port.MorphUI.pas`（清理开关的 LCL 版）。
- `demos/delphi/Common/` — `Z.Sam3.FMX.pas`（窗口截屏 `PrintWindow`）、`Z.Sam3.MorphUI.pas`（清理开关的 FMX 版）。
- `demos/lazarus/_3xx_*` — 31 个 LCL 工程（`_310` ~ `_340`）。
- `demos/delphi/_3xx_*` — 30 个 FMX 工程（`_310` ~ `_339`）。
- `demos/screenshots/{lazarus,delphi}/` — 59 张 JPG（见 `docs/screenshots.md`）。
- `demos/runtime/` — 5 个 DLL + `copy_runtime.ps1` / `.cmd` + 中英 README。

## 4. `cpp/` — C++ 引擎（1,933 个文件，19.8 MB；其中 `third_party/ggml` 1,821 个）

- `src/`（14 个）— 管线实现：vision trunk、text encoder、encoder fusion、decoder、grounding / segmentation heads、gguf_model、tokenizer 等。
- `include/`（14 个）— 对应头文件与 `sam3/pipeline.h`。
- `LF/`（11 个，1.3 MB）— LingoFuse C 运行时（`LingoFuse.c/.h/.hpp`）、`sam3_api.hpp`（协议）、`sam3_segment.cpp`、`sam3_verify.cpp`、`sam3-api-service.cpp`、`sam3-api-test.cpp`、`lf_io.hpp`、`lf_http_bridge_client.hpp`、`json.hpp`。
- `sam3_service_lf/` — IPC 服务：`src/sam3_service.cpp`、`CMakeLists.txt`、`build_service.ps1`、`README.md`。
- `tools/`（33 个）— C++ 命令行工具（`sam3_inspect`、`sam3_profile`、`sam3_rich_probe`、`sam3_vision_trunk`、`sam3_decoder` 等）与 Python 对拍脚本（`export_*_reference.py`、`compare_*_reference.py`、`convert_mlx_sam3_to_gguf.py`、`hybrid_grounding.py`、`fidelity.py` 等）。
- `scripts/` — `fetch_models.py`（ModelScope 下载，标准库，断点续传 + SHA256）。
- `assets/` — `bpe_simple_vocab_16e6.txt.gz`（CLIP BPE 词表）。
- `gguf/` — 权重的张量 sidecar JSON（`tensor_map.json` / `tensor_info.json` / `quant_report.json`，共 951 KB）与 `README.md`；不含 `.gguf`。
- `bindings/python/`（5 个）、`bindings/rust/`（4 个）— Python（pybind11）与 Rust 绑定。
- `third_party/ggml/`（1,821 个）— 上游 ggml 只读副本（MIT）。
- `zlib_static/` — `include/zlib.h`、`include/zconf.h`、`build_zlib.bat`。
- 根脚本：`build_cpu.ps1`、`build_cuda.ps1`、`generate_vs_cpu.ps1`、`generate_vs_cuda.ps1`、`check_env.ps1`、`clean.ps1`。
- 文档：`README.md`（英文）、`MODELS.md`（中文）、`SAM3CPP_知识库.md`（中文）、`SAM3CPP_CAPABILITY_REPORT.md`（中文）。

## 5. 根目录文件

- `README.md` / `README_en.md` — 中文 / 英文总说明（含 59 张截图图库）。
- `llms.txt` — 面向大模型阅读的精简仓库索引。
- `LICENSE`（MIT，Copyright (c) 2026 老张）、`LICENSE_OVERVIEW.md`、`THIRD_PARTY_NOTICES.md`、`LICENSES/`、`cpp/LICENSE`（Apache-2.0）。
- `PLATFORM_COMPATIBILITY.md` — 平台、编译器与兼容性统一规范。
- `download_models.py` — 根级模型下载/部署入口。
- `.gitignore`、`.gitattributes`。
- `docs/` — 中英双语文档（本目录）。