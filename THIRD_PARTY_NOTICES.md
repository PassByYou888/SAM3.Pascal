# THIRD_PARTY_NOTICES — 第三方归属、许可与残余风险

本仓库的原创整理部分（Pascal 客户端接口、演示、文档、导出脚本与整理工作）按根目录 `LICENSE` 的 MIT 许可发布（Copyright (c) 2026 老张）。`src/`、`dep/`、`demos/`、`demos/runtime/` 中的第三方派生文件、字体资源、运行时 DLL 与历史整理代码不改变其原归属与许可；`cpp/` 整体是上游 `ropoctl/sam3cpp`（Apache-2.0）的派生整理树，随附上游 `cpp/LICENSE` 全文。本文件按来源逐项说明。**本文件不是法律意见，也不构成权利无瑕疵担保。**

## 1. 逐项来源与许可（Pascal 侧）

### 1.1 Anti-Grain Geometry 2.4 / AggPasMod

- 文件：`dep/Z.Agg.*`（134 个 `.pas` + 24 个 `.inc`，共 158 个文件）。
- 版权与上游：Anti-Grain Geometry 2.4，原由 Maxim Shemanarev 创作；Pascal 现代化分支 AggPasMod 由 Christian-W. Budde 维护；原始文件头保留了版权说明。
- 许可：AGG 2.4 Public License，全文见 `LICENSES/AGG-2.4.txt`。
- 修改声明：发布树只统一换行与 `include` 路径到 `Z.Define.inc`，未改变算法；文件头保持原归属。

### 1.2 pascal_jls 与 CharLS 参考

- 文件：`dep/Z.JLS.*`（9 个 `.pas`），含 `BaseCodec`、`BitIO`、`Codec`、`Decoder`、`Encoder`、`Global`、`Jpegmark`、`Lossless`、`Melcode` 等。
- 版权与上游：pascal_jls（MIT）；JPEG-LS 算术编码缓存逻辑参考 CharLS（BSD-3-Clause）。
- 许可：`LICENSES/MIT.txt`、`LICENSES/BSD-3-Clause-CharLS.txt`。
- 修改声明：发布树统一换行与 include 路径；未删除原版权说明。

### 1.3 IJG JPEG

- 文件：`dep/Z.MemoryRaster.JPEG.*`（11 个 `.pas`，含 `DICT`、`BitStream`、`Coder`、`Huffman`、`Marker`、`Type_LIB` 等）。
- 版权与上游：Independent JPEG Group，Thomas G. Lane 等；基于 IJG JPEG 工作的算法与表。
- 许可：IJG License，全文见 `LICENSES/IJG.txt`。
- 修改声明：Pascal 移植与发布树 include/换行调整；原文件归属按上游保留；分发二进制时须在文档中注明基于 IJG 工作。

### 1.4 libwebp 参考派生

- 文件：`dep/Z.MemoryRaster.WEBP.*`（1 个 `.pas` + 11 个 `.inc`，共 12 个文件）。
- 版权与上游：Google Inc. libwebp 参考实现派生（VP8/VP8L/容器与位流逻辑）。
- 许可：BSD-3-Clause，全文见 `LICENSES/BSD-3-Clause-libwebp.txt`。
- 修改声明：纯 Pascal 重写/移植与 include 路径调整；不得使用 Google 名称背书。

### 1.5 JsonDataObjects

- 文件：`dep/Z.Delphi.JsonDataObjects.pas`。
- 版权与上游：Copyright (c) 2015-2016 Andreas Hausladen。
- 许可：MIT，文件头自带许可文本，全文见 `LICENSES/MIT.txt`。
- 修改声明：仅 include 路径与换行规范化，保留文件头。

### 1.6 mbed TLS Blowfish 与其它密码实现

- 文件：`dep/Z.Cipher.imp_TBlowfish.inc`（及其所属 `Z.Cipher.pas` 家族，共 23 个文件）。
- 版权与上游：mbed TLS 的 Blowfish 实现（Apache-2.0）。
- 许可：`LICENSES/Apache-2.0.txt`。
- **残余风险**：`dep/Z.Cipher.imp_TSerpent.inc` 注释称参考 Anderson/Biham/Knudsen 的官方 Serpent 参考实现，原参考代码未附单独许可；`Z.Cipher` 中 MARS、Twofish、RC6 等历史实现未逐一追溯上游许可。要求授权链完全可证时，请在商业发布前补证或替换。

### 1.7 FastMD5 / MD5_Transform-x64

- 文件：`dep/Z.MD5.pas`、`dep/Z.MD5_32.obj`、`dep/Z.MD5_64.obj`、`dep/Z.MD5_32.asm`、`dep/Z.MD5_64.asm`。
- 版权与上游：FastMD5 与 MD5_Transform-x64 的汇编/实现（历史文件头与注释保留）。
- 许可：MPL-2.0 或 LGPL-3.0-or-later 双许可，本仓库按 LGPL-3.0-or-later 使用，全文见 `LICENSES/LGPL-3.0.txt`；目标文件 `.obj` 与 `.asm` 源码成对随仓库提供，使用者可重新链接。

### 1.8 LingoFuse Pascal 桥接

- 文件：`dep/lingofuse_import.pas`（导入单元，MIT）；`cpp/LF/LingoFuse.c`、`LingoFuse.h`、`LingoFuse.hpp` 为 C/C++ 运行时源码，Copyright (c) 2026 老张，MIT，全文见 `LICENSES/LingoFuse-MIT.txt`。
- 用途：Pascal 客户端经此单元调用 `LF_Call`，与 `sam3_service.exe` 在 LingoFuse 应用 `sam3_api` 上通信。

### 1.9 Z 体系原创与洁净替换

- 文件：`dep/Z.Core.*`、`dep/Z.Json*.pas`、`dep/Z.MemoryRaster.pas` 及其 PNG 编解码（`dep/Z.MemoryRaster.PNG.*`，9 个文件）、`dep/Z.Geometry*.pas`、`dep/Z.DrawEngine.SlowFMX.pas`、`dep/Z.MediaCenter.pas`、`dep/Z.ZDB*.pas`、`dep/Z.ZDB2.FileEncoder.pas`、`dep/Z.Expression.pas`、`dep/Z.UnicodeMixedLib.pas`、`dep/Z.TextDataEngine.pas`、`dep/Z.HashList.pas`、`dep/Z.DFE.pas`、`dep/Z.ListEngine.pas`、`dep/Z.FragmentBuffer.pas`、`dep/Z.Compress.pas`、`dep/Z.LZ4_Pas.pas`、`dep/Z.Snappy_Pas.pas`、`dep/Z.Cadencer.pas`、`dep/Z.BulletMovementEngine.pas`、`dep/Z.IOThread.pas` 等：老张 Z 系原创基础库，MIT。
- `dep/Z.AES.pas`、`dep/Z.Int128.pas`：采用 Z-H265 的 clean-room 实现（AES 为 FIPS-197，Int128 为无第三方代码的兼容布局实现），不使用母体旧版来源不明实现。
- `src/Z.Sam3.*`（6 个单元）为本仓库原创，MIT。

### 1.10 字体资源与残余风险

- 文件：`dep/MemoryRaster_DefaultFont.RES`、`dep/MemoryRaster_LargeFont.RES`、`dep/MemoryRaster_DefaultFont.rc`、`dep/MemoryRaster_LargeFont.rc`、`dep/MemoryRaster_DefaultFont.zFont`（`MemoryRasterFont.zFont`）、`dep/MemoryRaster_LargeFont.zFont`（`MemoryRasterLargeFont.zFont`）。
- 来源：母体光栅库字体生成流程，原始字体名称与许可记录未留档。
- 处理：保留运行所需资源并在本文件与 README 风险清单明确披露；商业发布前应补充授权证明，或换用许可明确的开源字体重新生成。

## 2. C++ 引擎（`cpp/`，Apache-2.0 派生树）

- 上游：`ropoctl/sam3cpp`（Apache-2.0），全文见 `cpp/LICENSE` 与 `LICENSES/Apache-2.0.txt`。原项目基于 `ggml` 推理框架实现 SAM 3 图像编码器、文本编码器、检测头与解码器的 C++/GGUF 推理管线。
- 本仓库在上游基础上新增/修改的部分（同样按 Apache-2.0 发布）：`cpp/LF/`（LingoFuse IPC 绑定与 `sam3_api.hpp` 协议层，`sam3_segment.cpp`、`sam3_verify.cpp`、`sam3-api-service.cpp`、`sam3-api-test.cpp` 由老张编写）、`cpp/sam3_service_lf/src/sam3_service.cpp` 与 `cpp/sam3_service_lf/`（IPC 服务封装与构建脚本）、`cpp/scripts/fetch_models.py`（ModelScope 下载脚本）、`cpp/zlib_static/`（zlib 放置目录与通用构建脚本）、`cpp/*.ps1` 构建脚本、`cpp/MODELS.md`、`cpp/README.md` 中译本、`cpp/SAM3CPP_知识库.md`、`cpp/SAM3CPP_CAPABILITY_REPORT.md`。`cpp/third_party/ggml` 下的 `.md` 上游文档与预编译产物未随仓库分发。
- `cpp/third_party/ggml`：ggml 张量库，MIT，许可全文见 `cpp/third_party/ggml/LICENSE`。
- `cpp/LF/json.hpp`：nlohmann/json，MIT（文件头保留原许可声明）。
- `cpp/LF/LingoFuse.c/.h/.hpp`：LingoFuse IPC 运行时，Copyright (c) 2026 老张，MIT。
- `cpp/third_party/ggml/examples` 随带的 `stb_image.h` / `stb_image_write.h`：public domain 或 MIT（文件头自带声明）。
- `cpp/zlib_static/include/zlib.h` 与 `zconf.h`：zlib，Copyright (C) 1995-2017 Jean-loup Gailly and Mark Adler，zlib License（文件头自带声明）；构建时可链接系统或 vcpkg 提供的 zlib。
- `cpp/assets/bpe_simple_vocab_16e6.txt.gz`：CLIP BPE 词表（与 sage / CLIP 实现随附的词表相同，MIT 口径），供 `sam3_service.exe` 文本分词读取。
- `cpp/bindings/python`（pybind11 绑定）与 `cpp/bindings/rust`（C ABI 绑定）：上游 sam3cpp 原有，未声明单独许可，沿用 Apache-2.0；Python 构建依赖 pybind11（BSD-3-Clause）与 scikit-build-core（Apache-2.0），Rust 绑定依赖 `ndarray`（MIT/Apache-2.0），均为构建期/运行期外部 crate 或包，不随仓库复制源码。
- 上游参考实现：`tool` 目录下的 `export_*_reference.py` / `compare_*_reference.py` 参考 Meta `facebookresearch/sam3`（Apache-2.0）导出数值；原始模型与权重来自 Meta FAIR，Apache-2.0。

## 3. 模型权重与下载

- 权重文件名：`sam3-image-f16.gguf`（1,804,858,464 字节）、`sam3-image-q8_0.gguf`（1,080,296,608 字节）、`sam3-image-f32.gguf`（3,393,317,728 字节），及其张量 sidecar（`.tensor_map.json`、`.tensor_info.json`、`.quant_report.json`）。
- 发布镜像：ModelScope `PassByYou888/sam3-gguf`；上游 `rob-laz/sam3-gguf`（HuggingFace）；原始模型 Meta SAM 3（Apache-2.0）。
- 本仓库**不包含**任何 `.gguf` 权重文件；`cpp/gguf/` 仅随仓库提供 sidecar 元数据与说明，权重由 `download_models.py` / `cpp/scripts/fetch_models.py` 下载。权重沿用上游 Apache-2.0 标注。

## 4. Demo 运行时 DLL 与许可

- 文件：`demos/runtime/LingoFuse64.dll`、`z_ipc_64.dll`、`mimalloc64.dll`、`mimalloc-redirect.dll`、`z.dll`。
- 来源：LingoFuse 官方 Windows x64 运行时产物；LingoFuse 与 z_ipc 为老张原创，MIT（全文见 `LICENSES/LingoFuse-MIT.txt`）；`z.dll` 为演示运行目录随带的 Z 系辅助运行库（老张原创，MIT）；mimalloc 为 Microsoft Corporation 的 MIT 许可实现（全文见 `LICENSES/mimalloc-MIT.txt`）。
- 用途：供已编译 demo 在同目录加载 LingoFuse IPC 与分配器；`demos/runtime/copy_runtime.ps1` 可将 DLL 与 `sam3_service.exe` 复制到 `demos/lazarus/binary` 与 `demos/delphi/binary`。

## 5. 残余风险清单（摘要）

- 含 LGPL-3.0-or-later 的 MD5 组件（`dep/Z.MD5.pas` + `.asm`/`.obj`）。以源码与目标文件形式随仓库提供，使用者可重新链接；分发二进制时应随附对应源码、LGPL 全文和修改说明。
- `dep/Z.Cipher.imp_TSerpent.inc` 等历史密码实现的授权链未能完全追溯。
- 内置默认/大字体 `.RES`、`.zFont` 的原始字体许可未留档。
- `cpp/third_party/ggml` 是上游 ggml 的完整只读副本，按 MIT 许可使用；其中个别注释含上游作者机器的硬件字样，属上游原文，与本仓库无关。
- 权重为第三方模型派生的 GGUF 文件，仅通过下载脚本获取，使用前请阅读上游模型卡与许可。
- 任何新增第三方代码、表、资源或二进制：同步更新本文件、`LICENSES/`、源文件版权头与 README 风险清单。