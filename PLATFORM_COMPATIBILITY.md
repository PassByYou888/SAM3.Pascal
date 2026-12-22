# SAM3.Pascal 平台、编译器与兼容性统一规范

> 适用项目：`SAM3.Pascal`（GitHub：`PassByYou888/SAM3.Pascal`，镜像：`gitee.com/passbyyou888/SAM3.Pascal`）
> 规范版本：Z 系 GitHub 开源项目《平台与编译器兼容性统一规范》v1.0（2026-12-21）
> 整理基线：首次公开发布（v1.0.0）；证据来自仓库 README、`docs/verification.md`、`THIRD_PARTY_NOTICES.md` 与本次文件扫描。

## 1. 规范摘要

- 项目定位：Meta SAM 3 的 Pure Pascal 客户端 + C++17/ggml 推理引擎与 LingoFuse IPC 服务 + 61 台双套件演示
- 实现语言：Object Pascal（客户端库与演示）；C++17 / CMake（引擎与服务）；Python 3 与 Rust（下载脚本与绑定示例）；PowerShell / Batch（构建与部署脚本）
- 已验证平台与编译器：见第 3 节（只列仓库有记录者）。
- 源码设计或可移植目标：1 条，见第 4 节。
- 明确不支持或未实测：3 条，见第 4 节。
- 统一结论：Windows x64 上 Delphi 37 与 Lazarus 4.8 / FPC 3.2.2 对 Pascal 侧 61/61 全量 Release 编译通过，`_330` 端到端冒烟两套各 6/6 PASS；C++ 引擎只有 Windows 构建路径（`cpp/*.ps1`），服务依赖 winsock 与 `windows.h`，其他平台未验证。

## 2. 兼容性分级图例

- L1 运行级验证：已在目标 OS/CPU 上编译并实际运行测试、演示或自测通过。
- L2 编译级验证：已在目标 OS/CPU 上编译链接通过，但未运行或仅少量运行。
- L3 源码可用、未记录实测：源码或构建脚本面向该目标，但仓库内没有可核实的构建/运行记录；对外不宣称已支持。
- L4 明确不支持/不适用：编译期拒绝、文档明确不支持或不在项目职责范围。

## 3. 已验证环境

- Pascal 客户端与 Lazarus 套件：Windows x64；Lazarus 4.8 / FPC 3.2.2（Release），31/31 冷编译通过（L2），`_330_Sam3_Api_Smoke --auto` 6/6 PASS（L1）。
- Pascal 客户端与 Delphi 套件：Windows x64；Delphi Studio 37.0（Release / Win64），30/30 冷编译通过（L2），`_330_Sam3_Api_Smoke --auto` 6/6 PASS（L1）。
- C++ 引擎与服务：Windows x64，作者母树上已用 Visual Studio 2022 + CMake 构建并调试 `sam3_service.exe`（CPU / F16 权重）并被 Pascal 侧实跑调用（L1，证据为冒烟日志）；本仓库验证机未重新执行 `build_cpu.ps1` / `build_service.ps1` 的完整构建日志（见 `docs/verification.md` 第 6 节）。
- 模型下载器：Windows x64 + Python 3.13 实测（L1）；只用标准库，Python 3.8+ 理论可用（L3）。

## 4. 源码设计目标、未验证平台与不支持项

源码设计或可移植目标：

- C++ 引擎沿上游 CMake 支持 Linux / macOS；LingoFuse 服务目标 `sam3_service` 明确限定 Windows（依赖 winsock 与 `windows.h`，非 Windows 主机自动跳过），Pascal 侧运行依赖 Windows DLL。

未验证或明确不支持：

- Linux、macOS、移动端上的 Pascal 客户端与演示：未验证（L3/L4）。
- CUDA / Vulkan / Metal 服务后端：仓库带构建脚本与后端源码，但本仓库只用 CPU 构建冒烟，后三者未实测（L3）。
- 无法加载 LingoFuse 原生 DLL 的受限平台（iOS / Android / WASM / 嵌入式）不能运行本仓库的客户端与演示（L4）。

## 5. 编译器、语言模式与构建链

- Pascal：Delphi Studio 37.0 或 Lazarus 4.8 / FPC 3.2.2；`.dproj` / `.lpi` 可直接被 IDE 或 `msbuild` / `lazbuild` 使用，搜索路径全部为仓库相对路径（`..\Common;..\..\..\src;..\..\..\dep`）。
- C++：C++17，CMake，VS2022 MSVC，zlib（vcpkg / `ZLIB_ROOT` / `zlib_static/build_zlib.bat`），CUDA Toolkit 可选；构建脚本要求 PowerShell 7（`pwsh`）。
- 编译期依赖闭包在 `dep/`：320 个文件（含 `.pas`、`.inc`、`.rc`、`.RES`、`.zFont`、`.asm`、`.obj`），扁平存放，include 统一为 `Z.Define.inc`；不依赖全局单元路径。
- 源码兼容约束：`src/` 与 `dep/` 单元必须同时被 Delphi 与 FPC 编译通过；`dep/Z.AES.pas`、`dep/Z.Int128.pas` 采用 Z-H265 clean-room 实现。

## 6. 运行时与外部依赖

- 把 `demos/runtime/copy_runtime.ps1/.cmd` 的 5 个 DLL（`LingoFuse64.dll`、`z_ipc_64.dll`、`mimalloc64.dll`、`mimalloc-redirect.dll`、`z.dll`）放到 exe 同目录。
- 服务 `sam3_service.exe` 与模型三件套（`sam3_model.gguf`、`sam3_model.gguf.tensor_map.json`、`sam3_bpe.txt.gz`）放到同一目录；权重用 `python download_models.py --deploy-dir <目录>` 下载部署。
- 除 `_313`、`_340` 外每台演示需要同名输入图 `<演示名>_data.jpg`（仓库不带）。
- 端点默认 `ipc:sam3_svc`（环境变量 `SAM3_ENDPOINT` 可覆盖）；演示经 `Sam3BootOrLaunch` 复用已有服务或拉起同目录的 `sam3_service.exe`。
- 冒烟使用 F16 权重约 1.8 GB；服务启动加载约 8 秒，`sam3_info` 就绪后单次推理 30–62 秒（CPU）。

## 7. 兼容性边界与已知限制

- 只对 `_330_Sam3_Api_Smoke` 做了端到端实跑，其余 30 题只做编译验证与截图整理。
- Delphi 套件不含 `_340`；`_317`、`_318`、`_340` 无 Delphi 截图。
- 文本提示使用 CLIP BPE 英文词表，不支持中文提示词。
- 模型权重与 `sam3_service.exe` 不随仓库分发；仓库不含构建产物与 `.dcu` / `.ppu`。
- 上游 `cpp/third_party/ggml` 为只读副本，不保证与本仓库验证环境之外的编译器组合兼容。

## 8. 构建与验证入口

- Pascal Make：`pmmake demos\pmmake.pms` 生成/矫正 31 个 `.lpi` 与 30 个 `.dproj`；`pmmake demos\pmmake.pms --build --mode=Release` 驱动全量构建。
- Lazarus：`cd demos\lazarus\_310_Sam3_Text_Segment` 后 `lazbuild _310_Sam3_Text_Segment.lpi`；或对 31 个 `.lpi` 批量 `lazbuild -B`。
- Delphi：`call "<Studio>\bin\rsvars.bat"` 后 `msbuild /nologo /t:Build /p:Config=Release /p:Platform=Win64 <工程>.dproj`；并行构建时为每个工程传入独立 `DCC_DcuOutput`。其中 `<Studio>` 为 Embarcadero Studio 37.0 安装目录（默认 `Program Files (x86)\Embarcadero\Studio\37.0`）。
- C++ 引擎：`cd cpp` 后 `pwsh .\build_cpu.ps1` 或 `pwsh .\build_cuda.ps1`；服务：`cd cpp\sam3_service_lf` 后 `pwsh .\build_service.ps1`（`-Cuda` 开 CUDA）。
- 模型：仓库根 `python download_models.py [--variant all] [--check] [--deploy-dir DIR]`。
- 验证记录：`docs/verification.md`（构建、门禁、冒烟、未覆盖项）。

## 9. 复核记录与维护规则

- 本文件整理日期：2026-12-22；对应发布版本 v1.0.0。
- 本次整理只新增说明文档，不改动上游 `cpp/third_party/ggml`，不把 L2 结论升级为运行级验证。
- 若在目标平台完成真实运行验证，请补充：OS 与版本、CPU 架构、编译器与版本、构建命令、运行或自测结果、日期，再把相应目标从 L2/L3 上调。
- 新增目标平台、编译器版本或条件编译分支时，须同步更新本文件与 README；若只记录理论可移植性，必须明确标注 L3 而非“已支持”。