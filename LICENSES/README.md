# LICENSES — 第三方许可全文与索引

本目录保存 SAM3.Pascal 仓库中非老张原创部分所对应的许可全文或标准许可文本。根目录 `LICENSE` 是按 MIT 发布的原创部分许可；第三方组件保留各自的原许可，本目录不改变任何上游许可。逐项归属、派生关系和兼容性说明见根目录 [`THIRD_PARTY_NOTICES.md`](../THIRD_PARTY_NOTICES.md)。

- `MIT.txt` — pascal_jls（`dep/Z.JLS.*`，MIT）、JsonDataObjects（`dep/Z.Delphi.JsonDataObjects.pas`，MIT）及 LingoFuse 桥接（`dep/lingofuse_import.pas`，MIT）。
- `Apache-2.0.txt` — 上游 SAM3 C++ 引擎 `cpp/`（ropoctl/sam3cpp 派生，Apache-2.0）；SAM 3 原始模型与权重（Meta FAIR，Apache-2.0）；LingoFuse C 运行时的 Blowfish 派生（`dep/Z.Cipher.imp_TBlowfish.inc`）与 ggml 的 Apache-2.0 兼容声明；Python 打包配置中的 scikit-build-core 类工具（构建期依赖，不随仓库分发源码）。
- `LingoFuse-MIT.txt` — LingoFuse 与 z_ipc 的 Pascal 桥接与 Windows x64 运行时 DLL（`demos/runtime/LingoFuse64.dll`、`z_ipc_64.dll`，MIT）。
- `mimalloc-MIT.txt` — mimalloc（`demos/runtime/mimalloc64.dll`、`mimalloc-redirect.dll`，MIT）。
- `BSD-3-Clause-libwebp.txt` — libwebp 参考实现派生部分（`dep/Z.MemoryRaster.WEBP.*`，BSD-3-Clause）。
- `BSD-3-Clause-CharLS.txt` — JPEG-LS 算术编码缓存逻辑参考（CharLS，BSD-3-Clause）。
- `IJG.txt` — Independent JPEG Group JPEG 代码（`dep/Z.MemoryRaster.JPEG.*`，IJG License）。
- `AGG-2.4.txt` — Anti-Grain Geometry 2.4 / AggPasMod（`dep/Z.Agg.*`，AGG 2.4 Public License）。
- `LGPL-3.0.txt` — MD5 x64 汇编与 FastMD5 相关文件（`dep/Z.MD5.pas`、`dep/Z.MD5_32.obj`、`dep/Z.MD5_64.obj`；MPL-2.0 或 LGPL-3.0-or-later 双许可，本仓库按 LGPL-3.0-or-later 使用）。

如果未来新增或替换依赖，请同步更新本目录和 `THIRD_PARTY_NOTICES.md`。