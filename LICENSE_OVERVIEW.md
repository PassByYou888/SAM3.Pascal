# SAM3.Pascal 许可协议统一说明

> 适用项目：`SAM3.Pascal`（GitHub：`PassByYou888/SAM3.Pascal`；Gitee：`passbyyou888/SAM3.Pascal`）
> 配套文件：根目录 `LICENSE`（MIT）、`THIRD_PARTY_NOTICES.md`（逐项归属与残余风险）、`LICENSES/`（第三方许可全文）、`cpp/LICENSE`（上游 Apache-2.0）。

## 1. 结论速览

- 原创整理部分（`src/` 6 个单元、`demos/` 演示与窗体、`docs/`、导出脚本、`dep/` 中的 Z 系基础库）：**MIT**，Copyright (c) 2026 老张。
- `cpp/`（SAM3 C++ 引擎整理树）：上游 `ropoctl/sam3cpp` 派生的 **Apache-2.0**，保留上游 `cpp/LICENSE` 与全部版权头。
- `dep/` 中第三方派生库（AGG、JLS、IJG JPEG、libwebp 派生、JsonDataObjects、MD5 汇编、Blowfish、pascal_jls 等）：保留各自原许可，清单见 `THIRD_PARTY_NOTICES.md`。
- 模型权重：不随仓库分发，经下载脚本从 ModelScope `PassByYou888/sam3-gguf` 获取；沿用上游 SAM 3（Meta FAIR）的 Apache-2.0 标注。
- `demos/runtime/` 的 5 个 DLL：LingoFuse / z_ipc / z 为 MIT，mimalloc 为 MIT。

## 2. 原创部分与许可范围

- `src/Z.Sam3.API.pas`、`Z.Sam3.Geometry.pas`、`Z.Sam3.Morph.pas`、`Z.Sam3.Post.pas`、`Z.Sam3.Raster.pas`、`Z.Sam3.Runtime.pas`：SAM3 服务的 Pascal 客户端库，MIT。
- `demos/lazarus/`（31 个 LCL 演示 + `Common/Sam3Port.*`）与 `demos/delphi/`（30 个 FMX 演示 + `Common/Z.Sam3.*`）：演示源码随仓库，MIT。
- `cpp/LF/sam3_api.hpp`、`sam3_segment.cpp`、`sam3_verify.cpp`、`sam3-api-service.cpp`、`sam3-api-test.cpp`、`cpp/sam3_service_lf/`、`cpp/scripts/fetch_models.py`、`cpp/*.ps1`、`cpp/zlib_static/build_zlib.bat`、`cpp/MODELS.md`、`cpp/SAM3CPP_*.md`：在 Apache-2.0 派生树中按 Apache-2.0 发布。
- `dep/Z.Core.*`、`dep/Z.Json*.pas`、`dep/Z.MemoryRaster.pas`、`dep/Z.Geometry*.pas`、`dep/Z.ZDB*` 等 Z 系基础库：老张原创，MIT；`dep/Z.AES.pas`、`dep/Z.Int128.pas` 采用 Z-H265 的 clean-room 实现。

## 3. 第三方组件与派生来源

- AGG 2.4 / AggPasMod（`dep/Z.Agg.*`，158 文件）— AGG 2.4 Public License。
- pascal_jls（`dep/Z.JLS.*`，9 文件）— MIT；JPEG-LS 缓存逻辑参考 CharLS — BSD-3-Clause。
- IJG JPEG（`dep/Z.MemoryRaster.JPEG.*`，11 文件）— IJG License。
- libwebp 派生（`dep/Z.MemoryRaster.WEBP.*`，12 文件）— BSD-3-Clause。
- JsonDataObjects（`dep/Z.Delphi.JsonDataObjects.pas`）— MIT。
- mbed TLS Blowfish（`dep/Z.Cipher.imp_TBlowfish.inc`）— Apache-2.0；其余历史密码实现见残余风险。
- FastMD5 / MD5_Transform-x64（`dep/Z.MD5.pas`、`Z.MD5_32/64.obj`、`Z.MD5_32/64.asm`）— MPL-2.0 或 LGPL-3.0-or-later，本仓库按 LGPL-3.0-or-later 使用。
- LingoFuse C 运行时与 Pascal 桥接（`cpp/LF/LingoFuse.*`、`dep/lingofuse_import.pas`、`demos/runtime/{LingoFuse64,z_ipc_64}.dll`）— MIT。
- 上游 `ropoctl/sam3cpp` 及其 `third_party/ggml`（MIT）、`json.hpp`（MIT）、`stb_image*`（public domain/MIT）、zlib（zlib License）— 见 `cpp/LICENSE` 与各文件头。

## 4. 非代码资产、预编译产物与外部依赖

- `demos/screenshots/` 59 张 JPG：由演示程序自身截屏转换并遮蔽绝对路径，随仓库文档使用。
- `demos/runtime/` 5 个 DLL：运行演示所需的预编译运行时，许可见 `THIRD_PARTY_NOTICES.md` 第 4 节。
- `dep/*.RES`、`*.zFont`、`*.obj`、`*.asm`：编译/运行所需资源与目标文件，许可见 `THIRD_PARTY_NOTICES.md` 第 1.7、1.10 节。
- `cpp/assets/bpe_simple_vocab_16e6.txt.gz`：CLIP BPE 词表，MIT 口径。
- `cpp/gguf/*.json`：GGUF 权重的张量元数据 sidecar（不含权重本身）。
- 仓库不包含 `.gguf`、`sam3_service.exe`、任何演示 `.exe`、编译中间产物。

## 5. 专利、标准与名称

- 本仓库不授予任何专利权；SAM 3 模型、ggml 推理方法等可能涉及上游权利人的专利或权利要求，使用者自行评估。
- "SAM"、"SAM 3"、"Meta" 为各自权利人商标，本仓库仅作兼容性说明，不表示背书。

## 6. 分发义务与使用前自评

- 分发二进制时：随附 MIT 声明、Apache-2.0 全文与 NOTICE（若有）、LGPL-3.0 全文及对应 MD5 源码（已随仓库）、IJG 声明（基于 IJG 工作）。
- 商用前：确认 `dep/Z.Cipher` 历史实现的许可来源，或换用许可明确的开源密码库；字体资源补证或替换。
- 使用权重前：阅读 ModelScope 模型卡与 SAM 3 上游许可，遵守 Apache-2.0 的再分发要求。

## 7. 残余风险与待办

- 字体资源原始许可未留档（见 `THIRD_PARTY_NOTICES.md` 第 1.10 节）。
- `Z.Cipher.imp_TSerpent.inc` 等历史密码实现授权链未完全追溯。
- `cpp/third_party/ggml` 为上游只读副本，个别注释含上游作者机器字样，属上游原文。

## 8. 维护规则

- 新增或替换任何第三方文件、资源、二进制时，同步更新 `THIRD_PARTY_NOTICES.md`、`LICENSES/` 与本文件，并在 README 风险清单中体现。
- 本文件与 `THIRD_PARTY_NOTICES.md` 的更新须与代码同一次提交。

## 9. 声明

本文件是仓库维护者对许可状态的整理与说明，**不是法律意见**，也不构成权利无瑕疵担保。