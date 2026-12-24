# SAM3.Pascal

> **Z 系开源项目导航**：本项目属于 Z 系开源生态。项目入口 [zpascal.net/capability/sam3-pascal.html](https://zpascal.net/capability/sam3-pascal.html) · 能力与下载总览 [zpascal.net](https://zpascal.net/) · 桌面工作台 [Z-Studio](https://zpascal.net/zstudio.html) · 开源主页 [GitHub @PassByYou888](https://github.com/PassByYou888) · 问题反馈 [Issues](https://github.com/PassByYou888/SAM3.Pascal/issues)


> **开发理念：以人类为中心，借助 AI 的力量。** 老张的所有项目都坚持这一原则：离开 AI 之后，人类仍然可以胜任并接手现有的开发。例如，你现在使用一个仓库的代码继续开发，可以完全脱离 AI，依靠源码、文档和常规工程流程独立完成；AI 只是加速开发的力量，不是接手项目的门槛。

**纯 Pascal 的 SAM3 分割客户端 + C++ 引擎源码 + 两套共 61 台演示**——把 Meta SAM 3 的 C++ 推理引擎（基于 ggml 的 GGUF 实现，附 LingoFuse IPC 服务层）与 Delphi / Free Pascal 客户端库 `Z.Sam3.*` 整理为可独立编译、可复现、可发布的仓库：31 台 Lazarus LCL 演示、30 台 Delphi FMX 演示、59 张实拍截图。面向 **Delphi 37** 与 **Free Pascal 3.2.2 / Lazarus 4.8**（Windows x64）。

- 仓库：<https://github.com/PassByYou888/SAM3.Pascal>（镜像：<https://gitee.com/passbyyou888/SAM3.Pascal>）
- 中文文档即本页；英文对应 [`README_en.md`](README_en.md)；机器可读摘要 [`llms.txt`](llms.txt)；平台与编译器兼容性 [`PLATFORM_COMPATIBILITY.md`](PLATFORM_COMPATIBILITY.md)
- 许可：原创部分 MIT；`cpp/` 为 Apache-2.0 派生树（附上游 `LICENSE`）；第三方组件保留各自许可，见 [`LICENSE_OVERVIEW.md`](LICENSE_OVERVIEW.md)、[`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) 与 [`LICENSES/`](LICENSES/)
- 文档索引：[`docs/README.md`](docs/README.md)

---

## 这是什么

SAM3.Pascal 是 Meta SAM 3（Segment Anything with Concepts）的 Pascal 侧发行树，同时把 C++ 推理引擎源码一并随仓整理。它把“推理”和“使用推理结果”分成两个进程：

- **C++ 引擎进程 `sam3_service.exe`**（由 `cpp/` 构建）：加载一次 GGUF 权重、常驻内存，通过 LingoFuse 应用名 `sam3_api` 提供 `sam3_info`、`sam3_text_segment`、`sam3_segment`、`sam3_rich` 四个 API（文本提示 / 点提示 / 框提示 / rich 组合提示与粗语义图）。
- **Pascal 客户端进程**：任意使用 `Z.Sam3.API` / `Z.Sam3.Runtime` 的程序（两套演示或你自己的应用），通过 LingoFuse 桥接 `lingofuse_import`（`LF_Call`）发二进制请求，拿回 JSON 结果、检测框与 PNG 掩膜产物；再借 `Z.Sam3.Raster` / `Z.Sam3.Post` / `Z.Sam3.Morph` / `Z.Sam3.Geometry` 做叠加预览、去噪、形态学、掩膜转多边形 / SVG / 训练标签。

- **6 个客户端单元**：`Z.Sam3.API`、`Z.Sam3.Runtime`、`Z.Sam3.Raster`、`Z.Sam3.Post`、`Z.Sam3.Morph`、`Z.Sam3.Geometry`（约 3,805 物理行）。
- **C++ 引擎与 IPC 服务**：`cpp/` 含 ggml 推理源码、GGUF 加载器、SAM3 管线（vision trunk / text encoder / fusion / decoder / heads）、`sam3_service_lf` 服务层、Windows 构建脚本、Python / Rust 绑定与随仓只读的 `third_party/ggml`。
- **完整依赖闭包**：`dep/` 320 个文件（约 64 MB），含 Z 基础库、MemoryRaster 光栅 / AGG / JPEG / JPEG-LS / WebP、JSON、IPC、字体资源；两套编译器都不依赖全局单元路径。
- **两套 61 台演示**：Lazarus LCL 31 台（`_310`–`_340` 无缺号）与 Delphi FMX 30 台（`_310`–`_339`，不含 `_340`）。
- **59 张实拍截图**：全部由演示在 `--auto` 模式下自己抓取窗口，OCR 遮蔽日志区路径后以质量 50 转成 JPG，逐张附说明并直接嵌入本页文末图库。

---

## 上游来源与整理工作量

本仓库由母体工作盘导出后整理为独立发行树，所有源文件保留原名，过程可复核：

- **C++ 主体**：`cpp/` 是上游 [`ropoctl/sam3cpp`](https://github.com/ropoctl/sam3cpp)（Apache-2.0）的派生整理树；作者在此基础上新增了 LingoFuse 服务层 `sam3_service_lf/`、若干构建脚本、中文实现文档（`SAM3CPP_知识库.md`、`SAM3CPP_CAPABILITY_REPORT.md`、`MODELS.md`）与对外 API。模型权重（约 6.2 GB）不进 Git。
- **Pascal 库**：`src/` 6 个单元来自母体库目录，仅注释中的本机路径做了脱敏，逻辑未改。
- **依赖闭包**：静态递归扫描 `src/`、两套演示及其 `Common` 的 `uses` 与 `{$I}` 得到 320 个文件；`dep/Z.AES.pas`、`dep/Z.Int128.pas` 换成 Z-H265 的 clean-room 实现（接口不变，双编译器复验通过）。
- **演示整理**：Lazarus 套件 31 台来自原 Lazarus 演示目录，Delphi 套件 30 台来自原 Delphi 演示目录；去掉旧 `Binary/`、`Temp/` 与构建产物后归集，保留每台工程目录与 `Common` 公共单元。Delphi 套件在发布前修了三类历史缺陷：`_319`–`_339` 的 `.dproj` 工程名残留 `_310`、`_317`/`_318` 的绝对搜索路径、以及窗体只调 `Sam3_Boot`（只连不拉起服务）——现统一经 `Z.Sam3.FMX.Sam3BootOrLaunch` 探测 / 拉起 / 等待就绪，与 Lazarus 一致。
- **编译与实跑**：两套套件全量 Release 冷编译（Lazarus 31/31、Delphi 30/30），并在部署了 `sam3_service.exe` 与 F16 权重后实跑 `_330_Sam3_Api_Smoke --auto`，两套各 6/6 PASS（见 `docs/verification.md`）。
- **统计口径**：发布树（不含 `.git`、构建产物、权重）合计约 2,640 个文件、101.4 MB；其中 `cpp/` 1,933 文件 19.8 MB、`dep/` 320 文件 64.0 MB、`src/` 6 文件 0.1 MB、`demos/lazarus` 129 文件 1.1 MB、`demos/delphi` 154 文件 7.6 MB、截图 59 文件 5.2 MB、运行时 9 文件 3.4 MB。

---

## 拿来就能用

- **Pascal Make 统一入口**：`pmmake demos\pmmake.pms` 生成/矫正 31 个 Lazarus `.lpi` 与 30 个 Delphi `.dproj`，`pmmake demos\pmmake.pms --build --mode=Release` 通过 `lazbuild` / `msbuild` 批量构建；所有路径均为仓库相对路径。
- **直接编译演示**：克隆后打开 `demos/lazarus/` 或 `demos/delphi/` 下任一工程（`.lpi` / `.dproj` 已写仓库相对搜索路径），或用 `lazbuild` / `msbuild` 批量编译；所有依赖都在 `src/` 与 `dep/`。
- **接入自己的工程**：把 `src/` 与 `dep/` 加入搜索路径（Delphi：`DCC_UnitSearchPath`；FPC：`-Fu` 或 `.lpi` 的 `OtherUnitFiles`），`uses Z.Sam3.API, Z.Sam3.Runtime;` 即可开始；需要“没服务就拉起”时借用 `demos/lazarus/Common/Sam3Port.Kit.pas`（或 Delphi 的 `demos/delphi/Common/Z.Sam3.FMX.pas`）里的 `Sam3BootOrLaunch`。
- **本地服务对接**：模型与 `sam3_service.exe` 不随仓库分发；用 `python download_models.py` 取权重，用 `cpp/sam3_service_lf/build_service.ps1` 编服务，再把 `demos/runtime` 的 5 个 DLL 与服务、模型放到演示 exe 同目录即可运行。
- **31 题示例**：从文本分割、点 / 框提示、rich 提示与会话复用，到掩膜几何、形态学、SVG 导出、实例裁剪、HTML 报告、COCO / YOLO 训练标签、抠图与整条链路冒烟自检，两套 UI 各写一遍，直观展示协议调用、结果处理与界面反馈。

---

## 仓库结构

- `src/` — 6 个 `Z.Sam3.*.pas` 客户端单元（API、服务生命周期、光栅、后处理、形态学、几何）。
- `cpp/` — C++17 + CMake 引擎源码：`src/`、`include/`、`LF/`、`sam3_service_lf/`、`scripts/`、`tools/`、`bindings/`（Python / Rust）、`assets/`（BPE 词表）、`zlib_static/`（仅头文件与构建脚本）、`third_party/ggml/`（上游只读副本）、`build_cpu.ps1` / `build_cuda.ps1` 等构建脚本与 4 份说明文档。
- `dep/` — 编译期真实依赖闭包（320 文件，扁平存放，include 统一为 `Z.Define.inc`）；分族与来源见 [`docs/module-map.md`](docs/module-map.md) 与 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)。
- `demos/lazarus/`、`demos/delphi/` — 两套 31 / 30 台演示工程、各自的 `Common` 与中英文 README。
- `demos/screenshots/` — 59 张 JPG 截图（`lazarus/` 31、`delphi/` 28）。
- `demos/runtime/` — 5 个运行时 DLL（`LingoFuse64.dll`、`z_ipc_64.dll`、`mimalloc64.dll`、`mimalloc-redirect.dll`、`z.dll`）与 `copy_runtime.ps1` / `copy_runtime.cmd`。
- `docs/` — `architecture`、`build-cpp`、`build-pascal`、`api`、`module-map`、`verification`、`screenshots` 及各自 `*_en.md`。
- `download_models.py` — 仓库根统一下载入口（包装 `cpp/scripts/fetch_models.py`，支持 `--deploy-dir` 直接部署成服务所需固定文件名）。
- `LICENSES/`、`LICENSE`、`LICENSE_OVERVIEW.md`、`THIRD_PARTY_NOTICES.md` — 原创许可、第三方许可全文、统一说明与残余风险披露。
- `.gitignore`、`.gitattributes` — 排除权重与构建产物，固定文本 / 二进制属性。

---

## SAM3 C++ 引擎与模型下载

`cpp/` 是 SAM 3 的 GGUF / ggml C++ 实现（上游 `ropoctl/sam3cpp`，Apache-2.0）加作者新增的 LingoFuse 服务层。模型权重不进入 Git，统一从本账号 ModelScope 公开仓库或上游 HuggingFace 获取。

- **权重三种精度**：F16（约 1.8 GB，默认）、Q8_0（约 1.0 GB）、F32（约 3.2 GB）；每个精度包含 `sam3_model.gguf`、sidecar 清单 `sam3_model.gguf.tensor_map.json` 与 `sam3_bpe.txt.gz`（BPE 词表来自 `cpp/assets`）。文件名、大小与 SHA256 见 `cpp/MODELS.md`。
- **下载来源**：ModelScope <https://www.modelscope.cn/models/PassByYou888/sam3-gguf>；上游 HuggingFace <https://huggingface.co/rob-laz/sam3-gguf>；原始模型 Meta SAM 3 <https://github.com/facebookresearch/sam3>。公开仓库下载不需要在仓库里写入任何账号密码或 Token。
- **统一下载入口**：`python download_models.py`（默认 F16 到 `cpp/gguf`，走 ModelScope 镜像；`--variant all` 或 `f16|q8_0|f32` 选择精度，`--check` 只校验，`--deploy-dir DIR` 复制成 `sam3_model.gguf` / `sam3_model.gguf.tensor_map.json` / `sam3_bpe.txt.gz` 到指定运行目录）。等价于 `python cpp/scripts/fetch_models.py`（纯标准库，断点续传 + SHA256 校验）。
- **构建 C++ 引擎**：Windows x64 + Visual Studio 2022（C++ 桌面工作负载）+ CMake + zlib（vcpkg 或 `ZLIB_ROOT`，也可用 `cpp/zlib_static/build_zlib.bat` 自编静态 zlib）；可选 CUDA Toolkit。在 `cpp\` 下执行 `pwsh .\build_cpu.ps1` 或 `pwsh .\build_cuda.ps1`，产物在 `build-cpu\Release\` / `build-cuda\Release\`。
- **构建 IPC 服务**：`cd cpp\sam3_service_lf` 后 `pwsh .\build_service.ps1`（加 `-Cuda` 开 CUDA，`-Deploy ..\deploy` 顺带部署）；源码为 `cpp/sam3_service_lf/src/sam3_service.cpp`，说明见 `cpp/sam3_service_lf/README.md`。非 Windows 主机该目标自动跳过。
- **其他平台**：沿用上游 CMake 路径（`cmake -S . -B build && cmake --build build -j`），本仓库没有 Linux / macOS 的验证记录。

---

## 快速开始

环境要求：Windows x64；Delphi Studio 37.0 或 Lazarus 4.8 / FPC 3.2.2；运行需要可用的 `sam3_service.exe` 与模型三件套。

1. 克隆仓库：`git clone https://github.com/PassByYou888/SAM3.Pascal.git`。
2. 编译演示（可选，仓库已带全部工程文件）：
   - Lazarus：`cd demos\lazarus\_310_Sam3_Text_Segment` 后 `lazbuild _310_Sam3_Text_Segment.lpi`；或对全部 31 个 `.lpi` 循环执行 `lazbuild -B`。
   - Delphi：先 `call "<Studio>\bin\rsvars.bat"`，再对 30 个 `.dproj` 执行 `msbuild /nologo /t:Build /p:Config=Release /p:Platform=Win64 <工程>.dproj`。
3. 部署运行时到编译输出目录（`demos\lazarus\binary` 或 `demos\delphi\binary`）：`python download_models.py --deploy-dir <输出目录>` 取得模型三件套，`.\demos\runtime\copy_runtime.ps1 -ServiceExe <sam3_service.exe 路径>` 复制 5 个 DLL 与服务；除 `_313`、`_340` 外每台演示还需要一张与 exe 同名的输入图 `<演示名>_data.jpg`（原套件 29 台用同一张普通照片，仓库不带，自备任意 JPG 改名即可）。
4. 运行：`.\_330_Sam3_Api_Smoke.exe --auto`（六项部署自检）或任意 `.\_310_Sam3_Text_Segment.exe`（交互）。没有服务时演示经 `Sam3BootOrLaunch` 拉起同目录的 `sam3_service.exe` 并等加载完成；已有服务直接复用。端点默认 `ipc:sam3_svc`，可用环境变量 `SAM3_ENDPOINT` 覆盖。
- 说明：`<Studio>` 指 Embarcadero Studio 37.0 的安装目录（默认位于 `Program Files (x86)\Embarcadero\Studio\37.0`，按本机实际位置替换）；`lazbuild` 需在 PATH 中或写成 Lazarus 安装目录下的完整路径。

---

## 单元地图

- 客户端核心（`src/`）：`Z.Sam3.API`（协议常量、请求构造、`TSam3_Client`、`TSam3_Job` 响应解析）、`Z.Sam3.Runtime`（端点、进程探测、服务拉起、`Sam3_Boot` / 异步启动、`Sam3_Shutdown`）、`Z.Sam3.Raster`（图像解码、掩膜与叠加预览）、`Z.Sam3.Post`（置信过滤、框合并、NMS 式后处理）、`Z.Sam3.Morph`（去噪 / 腐蚀 / 膨胀 / 开闭 / 平滑清理链）、`Z.Sam3.Geometry`（掩膜转多边形图、简化、SVG 导出、区域与孔洞度量）。
- 演示公共单元：Lazarus `Common`（`Sam3Port.Kit.pas` 日志 / 截屏 / 启动助手等）；Delphi `Common`（`Z.Sam3.FMX.pas` 窗口抓取与 `Sam3BootOrLaunch`、`Z.Sam3.MorphUI.pas` 掩膜清理开关）。
- 依赖闭包（`dep/`，320 文件）：AGG 158、字体资源 6、Z.Core 20、其余 Z 系 59（含 2 个 `.zFont`）、Z.Cipher 23、WEBP 12、JPEG 11、PNG 9、JLS 9、ZDB 7、MD5 5、DrawEngine 3；去重后合计 320。完整分族与来源见 [`docs/module-map.md`](docs/module-map.md)。
- C++ 引擎（`cpp/`）：ggml 推理后端、GGUF 加载与张量别名、SAM3 管线（vision trunk / text encoder / fusion / decoder / heads）、`sam3_api` 协议、LingoFuse 服务层、Python / Rust 绑定；结构见 `cpp/README.md` 与 [`docs/architecture.md`](docs/architecture.md)。

---

## Demo 清单

31 个题目，Lazarus 全部 31 台，Delphi 30 台（无 `_340`）。每台支持 `--auto`（无人值守跑完、写出产物、关闭）与 `--auto=<提示词>`；窗口首行写明用途、第二行写明点击路径，正文不小于 12pt。逐台说明、截图索引与已知限制见 [`demos/README.md`](demos/README.md)。

- `_310`–`_319`：文本分割、点 / 框提示、提示词扫描、服务监控、掩膜几何九种度量、容差扫描、几何驱动 ROI、rich presence、rich 几何与会话复用、清理链五档并排 IoU。
- `_320`–`_330`：会话复用基准、整套交付包、阈值扫描、语义图对比、SVG 导出、实例裁剪包、HTML 报告、掩膜集合图、语义图 vs 掩膜、批量提示词、整条链路冒烟自检。
- `_331`–`_340`：简化阶梯、并集掩膜、轻量 SVG 对照、透明度叠加、形态学带 IoU、数据集标签、多目标 COCO / YOLO、抠图（RGBA / 绿幕 / 白底）、标签回读审计、合成岛屿逐区域度量（仅 Lazarus）。

---

## 构建验证记录

- **Lazarus 4.8 / FPC 3.2.2，Release**：31/31 全量冷编译通过（5 路并行 162 s，31 份日志 0 Error/Fatal）。
- **Delphi Studio 37.0，Release / Win64**：30/30 全量冷编译通过（8 路并行 61 s；补启动助手后复验 60 s）。
- **端到端冒烟**：部署 `sam3_service.exe`（CPU）与 F16 权重后运行 `_330_Sam3_Api_Smoke.exe --auto`，Lazarus 版与 Delphi 版均 **6 / 6 PASS**（各 171 s；`sam3_info`、文本、点、框、rich 掩膜、几何六项，掩膜 904x600、顶点 2651、孔洞 151、面积 216,809 px²）。
- **门禁**：隐私脱敏校验 543 个文本文件 0 违规（只读上游 `cpp/third_party` 中 1 个文件 3 条已披露）；Markdown 排版校验 0 违规；59 张截图 OCR 遮蔽后 0 残留。
- 详细数据、命令与未覆盖项见 [`docs/verification.md`](docs/verification.md)。

---

## 命名与迁移说明

- **编号**：两套演示沿用原套件编号 `_310`–`_340`；Lazarus 31 台完整，Delphi 30 台缺 `_340_Sam3_Geo_Islands`。截图 `_317`、`_318`、`_340` 没有 Delphi 版，不补造。
- **工程文件**：`.lpi` 的 `OtherUnitFiles="..\Common;..\..\..\src;..\..\..\dep"`；`.dproj` 的 `DCC_UnitSearchPath` 同序，且 `_319`–`_339` 的工程名与主源已从 `_310` 改回各自名称，`_317`/`_318` 的绝对搜索路径已删除。全部工程可用 IDE 直接打开，不依赖母体库或全局搜索路径。
- **启动方式统一**：`Z.Sam3.Runtime.Sam3_Boot` 只做一次连接 + `sam3_info` 轮询（15 s 超时），不创建进程；`Sam3_Launch_Service` 只创建进程、立即返回。演示统一经 `Sam3BootOrLaunch`（Lazarus `Sam3Port.Kit.pas`，Delphi `Z.Sam3.FMX.pas`）完成“探测 → 需要时拉起 → 等 `ready: app=` → 连接最多 3 次”。Delphi 演示退出后不结束它拉起的服务（常驻复用）；Lazarus 演示退出时会结束自己拉起的服务。
- **盘符与路径**：源码注释、脚本与文档中的母体盘符、共享目录、本机绝对路径已全部改为相对路径或通用描述；截图日志区已打码。
- **界面口径**：演示窗口首行用途、第二行点击路径、正文 ≥ 12pt 的规则两套一致；产物统一命名为 `<exe 基名>_<用途>.<扩展>`。

---

## 授权与法律风险自评清单

- **原创部分**：Pascal 客户端库 `src/`、两套演示源码与公共单元、`sam3_service_lf/` 服务层及其脚本、文档与整理工作 —— MIT，© 2026 老张，见 [`LICENSE`](LICENSE) 与 [`LICENSE_OVERVIEW.md`](LICENSE_OVERVIEW.md)。
- **C++ 上游**：`cpp/` 是 `ropoctl/sam3cpp` 的派生树，保留 Apache-2.0 许可与 `cpp/LICENSE`；`cpp/third_party/ggml/` 为 ggml（MIT）的只读副本，保留其 `LICENSE`。
- **模型与词表**：权重不随仓库分发；Meta SAM 3 模型与 CLIP BPE 词表遵循各自上游许可与使用条款，商用或再分发前请自行核对。
- **Pascal 依赖闭包**：AGG 2.4、pascal_jls / CharLS 参考、IJG JPEG、libwebp 派生、JsonDataObjects、mbed TLS Blowfish 与其它密码实现、FastMD5、LingoFuse 桥接、字体资源等逐项归属与许可见 [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md)，许可全文在 [`LICENSES/`](LICENSES/README.md)。
- **运行时 DLL**：`demos/runtime/` 的 5 个 DLL 来自 LingoFuse / Z 系运行时，随仓库提供用于运行演示，归属见 `THIRD_PARTY_NOTICES.md` 第 4 节。
- **残余风险摘要**：内嵌字体资源、部分历史密码实现与派生光栅代码的许可边界需要在高压合规商用前自证或替换；SIMD 汇编（MD5）为历史片段；本文件不构成法律意见。
- **专利与商标**：SAM 3 / Segment Anything 名称与相关专利归 Meta 及其权利人所有，本仓库仅为独立工程实现与客户端适配，不主张任何商标或专利权利。

---

## 已知限制

- 仅验证 Windows x64 上的 Delphi 37 与 Lazarus 4.8 / FPC 3.2.2；Linux / macOS 未验证。
- 只对 `_330_Sam3_Api_Smoke` 做了端到端实跑，其余 30 题只做编译验证与截图整理。
- Delphi 套件不含 `_340`；`_317`、`_318`、`_340` 无 Delphi 截图。
- 文本提示使用 CLIP BPE 英文词表，不支持中文提示词。
- 冒烟仅使用 CPU 构建与 F16 权重；CUDA / Vulkan / Metal 后端未实测。
- 演示所需的 `<演示名>_data.jpg` 输入照片不随仓库分发。

---

## 相关 Z 系项目

- [LayaForPascal](https://gitee.com/passbyyou888/LayaForPascal) — 决策引擎 Pascal 客户端与 250 台双套件演示，本仓库的发布结构、许可组织与双语文档体例与其同源。
- Z-H265 — `dep/Z.AES.pas` 与 `dep/Z.Int128.pas` clean-room 实现的来源。
- Z 系其它开源项目：<https://github.com/PassByYou888>。

---

## 技术体系构成

- **Pascal**：Delphi Studio 37.0（FMX，Release / Win64）与 Lazarus 4.8 / FPC 3.2.2（LCL，Release）双编译器兼容；客户端库与两套演示共用同一份 `src/` 与 `dep/`。
- **C++17 / CMake / ggml**：SAM3 管线、GGUF 权重加载、CPU / CUDA / Vulkan / Metal 后端（后三者未在本仓库验证）；LingoFuse 服务层把引擎封装成 `sam3_api` 应用。
- **Python 3 / Rust**：权重下载器 `cpp/scripts/fetch_models.py` 与 `download_models.py`（纯标准库）；`cpp/bindings/` 下 Python / Rust 绑定与 API 服务示例。
- **PowerShell / Batch**：`cpp/` 下 `build_cpu.ps1`、`build_cuda.ps1`、`check_env.ps1`、`clean.ps1`、`generate_vs_*.ps1`、`sam3_service_lf/build_service.ps1`、`zlib_static/build_zlib.bat` 与 `demos/runtime/copy_runtime.ps1/.cmd`。
- **通信**：LingoFuse IPC（`ipc:sam3_svc` 或 `SAM3_ENDPOINT`，默认 `sam3_api` 应用名）；图像与提示按 `sam3_api.hpp` 固定二进制布局打包，响应为 JSON，掩膜与叠加图以 PNG 经 LingoFuse UID 通知推送。

---

## 代码量统计

- 自有整理部分（`src/`、两套演示、`cpp/` 自有源码与脚本，不含 `dep/` 与 `third_party/ggml`）：代码行 87,559 行；物理行 115,361 行；代码文件 263 个。
- 语言构成：Pascal 48,542 行（`src/` 2,879 + 演示 45,663）；C/C++ 31,057 行；CMake 3,479 行；Python 2,608 行；PowerShell 1,528 行；Rust 292 行；TOML 30 行；Batch 23 行。
- 另计（随仓分发但不属于自写代码）：`dep/` Pascal 233,077 代码行 / 310 文件；`cpp/third_party/ggml` C/C++ 227,080 代码行 / 654 文件。
- 统计口径：代码行为非空且非注释行，不统计二进制、窗体（`.fmx`/`.lfm`）、工程描述文件（`.dproj`/`.lpi`）、Markdown 与 JSON 配置。

---

## AI 重生成成本假设估算

> 说明：本仓库代码不一定是全部由 AI 生成，很多可能由人工编写，且 `cpp/` 为上游项目的派生；以下仅为“如果自有整理部分的全部代码由 AI 从零重新生成”的假设性估算，不代表实际发生费用。价格按 2026 年 12 月 API 标价（1 美元 ≈ 7.1 元人民币）；假设白天工作（不使用 DeepSeek 夜间空闲折扣），按统计学估算，平均每个项目会失败 3 次以上；这里按 3 次失败保守计算（1 次成功 + 3 次失败重试，共 4 次尝试），每轮尝试按源码 token 的输入 5 倍、输出 2 倍计算，不含缓存与 Batch 折扣。

- 源码规模：约 1,168,697 tokens（按 3.34 字符/token 换算，自有整理部分 3,903,449 字符）
- 假设 token 消耗：输入约 23,373,946 tokens、输出约 9,349,578 tokens
- DeepSeek（白天价）：约 ¥463（$65）
- Claude：约 ¥996（$140）
- GPT：约 ¥996（$140）

---

## 截图图库（59 张）

全部截图来自两套演示在 `--auto` 运行时的窗口抓取（原始 PNG），日志区路径经 OCR 遮蔽后按质量 50 转成 JPG；每张图上方一行说明标明题目、演示名与产物类型。图片路径相对于本 README。脱敏说明见 [`docs/screenshots.md`](docs/screenshots.md)。

### Lazarus LCL 套件（31 张）

文本提示出掩膜，参考实现；产物 `_result.json`、掩膜 PNG —— _310_Sam3_Text_Segment · 最小窗口
![_310_Sam3_Text_Segment screen](demos/screenshots/lazarus/_310_Sam3_Text_Segment_screen.jpg)

点提示与框提示代替文本；产物 `_result.json` —— _311_Sam3_Point_Prompt · 最小窗口
![_311_Sam3_Point_Prompt screen](demos/screenshots/lazarus/_311_Sam3_Point_Prompt_screen.jpg)

同一张图、三个提示词、三张预览；产物 `_sheet.png` —— _312_Sam3_Prompt_Sweep · 最小窗口
![_312_Sam3_Prompt_Sweep screen](demos/screenshots/lazarus/_312_Sam3_Prompt_Sweep_screen.jpg)

轮询 `sam3_info`，用 Z.DrawEngine 画服务状态；产物 `_run.log` —— _313_Sam3_Service_Monitor · 最小窗口
![_313_Sam3_Service_Monitor screen](demos/screenshots/lazarus/_313_Sam3_Service_Monitor_screen.jpg)

掩膜转 Z 多边形图，九种度量；产物 `_result.json` —— _314_Sam3_Mask_Geometry · 最小窗口
![_314_Sam3_Mask_Geometry screen](demos/screenshots/lazarus/_314_Sam3_Mask_Geometry_screen.jpg)

同一掩膜流，三种容差；产物 `_result.json` —— _315_Sam3_Geometry_Sweep · 最小窗口
![_315_Sam3_Geometry_Sweep screen](demos/screenshots/lazarus/_315_Sam3_Geometry_Sweep_screen.jpg)

几何结果驱动下一步（ROI 裁剪而非掩膜）；产物 `_roi.png` —— _316_Sam3_Geometry_Roi · 最小窗口
![_316_Sam3_Geometry_Roi screen](demos/screenshots/lazarus/_316_Sam3_Geometry_Roi_screen.jpg)

rich 提示：presence、语义图、top-k 实例；产物 `_result.json` —— _317_Sam3_Rich_Presence · 最小窗口
![_317_Sam3_Rich_Presence screen](demos/screenshots/lazarus/_317_Sam3_Rich_Presence_screen.jpg)

rich 提示的几何组合与会话复用；产物 `_result.json` —— _318_Sam3_Rich_Geometry · 最小窗口
![_318_Sam3_Rich_Geometry screen](demos/screenshots/lazarus/_318_Sam3_Rich_Geometry_screen.jpg)

清理链五档并排，逐档 IoU；产物 `_compare.png` —— _319_Sam3_Morph_Compare · 最小窗口
![_319_Sam3_Morph_Compare screen](demos/screenshots/lazarus/_319_Sam3_Morph_Compare_screen.jpg)

会话复用基准；产物 `_bench.csv` —— _320_Sam3_Session_Bench · 最小窗口
![_320_Sam3_Session_Bench screen](demos/screenshots/lazarus/_320_Sam3_Session_Bench_screen.jpg)

一次推理一整套交付包；产物 `_321_pack\` —— _321_Sam3_Export_Pack · 最小窗口
![_321_Sam3_Export_Pack screen](demos/screenshots/lazarus/_321_Sam3_Export_Pack_screen.jpg)

置信阈值扫描，五次推理；产物 `_sweep.csv` —— _322_Sam3_Threshold_Sweep · 最小窗口
![_322_Sam3_Threshold_Sweep screen](demos/screenshots/lazarus/_322_Sam3_Threshold_Sweep_screen.jpg)

粗语义图与精确掩膜对比；产物 `_map.png` —— _323_Sam3_Semantic_Map · 最小窗口
![_323_Sam3_Semantic_Map screen](demos/screenshots/lazarus/_323_Sam3_Semantic_Map_screen.jpg)

掩膜转矢量 SVG，全区域含洞；产物 `_outline.svg` —— _324_Sam3_Geometry_SVG · 最小窗口
![_324_Sam3_Geometry_SVG screen](demos/screenshots/lazarus/_324_Sam3_Geometry_SVG_screen.jpg)

一次推理，一文件夹实例裁剪；产物 `_325_crops\` —— _325_Sam3_Instance_Crops · 最小窗口
![_325_Sam3_Instance_Crops screen](demos/screenshots/lazarus/_325_Sam3_Instance_Crops_screen.jpg)

一次分割生成自包含 HTML 报告；产物 `_326_report\` —— _326_Sam3_HTML_Report · 最小窗口
![_326_Sam3_HTML_Report screen](demos/screenshots/lazarus/_326_Sam3_HTML_Report_screen.jpg)

两个概念两张掩膜，集合图；产物 `_set.png` —— _327_Sam3_Mask_Intersect · 最小窗口
![_327_Sam3_Mask_Intersect screen](demos/screenshots/lazarus/_327_Sam3_Mask_Intersect_screen.jpg)

粗语义图 vs 精确掩膜；产物 `_result.json` —— _328_Sam3_Semantic_vs_Mask · 最小窗口
![_328_Sam3_Semantic_vs_Mask screen](demos/screenshots/lazarus/_328_Sam3_Semantic_vs_Mask_screen.jpg)

提示词列表进、带标签批量出；产物 `_329_batch\` —— _329_Sam3_Batch_Prompts · 最小窗口
![_329_Sam3_Batch_Prompts screen](demos/screenshots/lazarus/_329_Sam3_Batch_Prompts_screen.jpg)

整条链路部署自检；产物 `_result.json` —— _330_Sam3_Api_Smoke · 最小窗口
![_330_Sam3_Api_Smoke screen](demos/screenshots/lazarus/_330_Sam3_Api_Smoke_screen.jpg)

单掩膜多边形简化阶梯；产物 `_ladder.png` —— _331_Sam3_Geometry_Simplify · 最小窗口
![_331_Sam3_Geometry_Simplify screen](demos/screenshots/lazarus/_331_Sam3_Geometry_Simplify_screen.jpg)

同一提示的全部实例合并为并集掩膜；产物 `_union.png` —— _332_Sam3_Mask_Union · 最小窗口
![_332_Sam3_Mask_Union screen](demos/screenshots/lazarus/_332_Sam3_Mask_Union_screen.jpg)

轻量 SVG 导出并与掩膜对照度量；产物 `_result.json` —— _333_Sam3_Geo_SVG_Light · 最小窗口
![_333_Sam3_Geo_SVG_Light screen](demos/screenshots/lazarus/_333_Sam3_Geo_SVG_Light_screen.jpg)

四档透明度掩膜叠加；产物 `_tint.png` —— _334_Sam3_Overlay_Tint · 最小窗口
![_334_Sam3_Overlay_Tint screen](demos/screenshots/lazarus/_334_Sam3_Overlay_Tint_screen.jpg)

二值形态学 erode / dilate / open / close 带 IoU；产物 `_result.json` —— _335_Sam3_Mask_Morph · 最小窗口
![_335_Sam3_Mask_Morph screen](demos/screenshots/lazarus/_335_Sam3_Mask_Morph_screen.jpg)

掩膜转训练标签并回读；产物 `_check.png` —— _336_Sam3_Dataset_Labels · 最小窗口
![_336_Sam3_Dataset_Labels screen](demos/screenshots/lazarus/_336_Sam3_Dataset_Labels_screen.jpg)

点提示多目标，逐个出 COCO / YOLO 标签；产物 `_coco_multi.json` —— _337_Sam3_Multi_Labels · 最小窗口
![_337_Sam3_Multi_Labels screen](demos/screenshots/lazarus/_337_Sam3_Multi_Labels_screen.jpg)

抠图：RGBA 抠图、绿幕、白底；产物 `_sheet.png` —— _338_Sam3_Cutout_Pack · 最小窗口
![_338_Sam3_Cutout_Pack screen](demos/screenshots/lazarus/_338_Sam3_Cutout_Pack_screen.jpg)

YOLO / COCO 标签文件回读审计；产物 `_review.png` —— _339_Sam3_Label_Review · 最小窗口
![_339_Sam3_Label_Review screen](demos/screenshots/lazarus/_339_Sam3_Label_Review_screen.jpg)

合成环 + 洞中岛 + 方块，逐区域度量；产物 `_render.png`（仅 Lazarus） —— _340_Sam3_Geo_Islands · 最小窗口
![_340_Sam3_Geo_Islands screen](demos/screenshots/lazarus/_340_Sam3_Geo_Islands_screen.jpg)

### Delphi FMX 套件（28 张）

文本提示出掩膜，参考实现；产物 `_result.json`、掩膜 PNG —— _310_Sam3_Text_Segment · 最小窗口
![_310_Sam3_Text_Segment screen](demos/screenshots/delphi/_310_Sam3_Text_Segment_screen.jpg)

点提示与框提示代替文本；产物 `_result.json` —— _311_Sam3_Point_Prompt · 最小窗口
![_311_Sam3_Point_Prompt screen](demos/screenshots/delphi/_311_Sam3_Point_Prompt_screen.jpg)

同一张图、三个提示词、三张预览；产物 `_sheet.png` —— _312_Sam3_Prompt_Sweep · 最小窗口
![_312_Sam3_Prompt_Sweep screen](demos/screenshots/delphi/_312_Sam3_Prompt_Sweep_screen.jpg)

轮询 `sam3_info`，用 Z.DrawEngine 画服务状态；产物 `_run.log` —— _313_Sam3_Service_Monitor · 最小窗口
![_313_Sam3_Service_Monitor screen](demos/screenshots/delphi/_313_Sam3_Service_Monitor_screen.jpg)

掩膜转 Z 多边形图，九种度量；产物 `_result.json` —— _314_Sam3_Mask_Geometry · 最小窗口
![_314_Sam3_Mask_Geometry screen](demos/screenshots/delphi/_314_Sam3_Mask_Geometry_screen.jpg)

同一掩膜流，三种容差；产物 `_result.json` —— _315_Sam3_Geometry_Sweep · 最小窗口
![_315_Sam3_Geometry_Sweep screen](demos/screenshots/delphi/_315_Sam3_Geometry_Sweep_screen.jpg)

几何结果驱动下一步（ROI 裁剪而非掩膜）；产物 `_roi.png` —— _316_Sam3_Geometry_Roi · 最小窗口
![_316_Sam3_Geometry_Roi screen](demos/screenshots/delphi/_316_Sam3_Geometry_Roi_screen.jpg)

清理链五档并排，逐档 IoU；产物 `_compare.png` —— _319_Sam3_Morph_Compare · 最小窗口
![_319_Sam3_Morph_Compare screen](demos/screenshots/delphi/_319_Sam3_Morph_Compare_screen.jpg)

会话复用基准；产物 `_bench.csv` —— _320_Sam3_Session_Bench · 最小窗口
![_320_Sam3_Session_Bench screen](demos/screenshots/delphi/_320_Sam3_Session_Bench_screen.jpg)

一次推理一整套交付包；产物 `_321_pack\` —— _321_Sam3_Export_Pack · 最小窗口
![_321_Sam3_Export_Pack screen](demos/screenshots/delphi/_321_Sam3_Export_Pack_screen.jpg)

置信阈值扫描，五次推理；产物 `_sweep.csv` —— _322_Sam3_Threshold_Sweep · 最小窗口
![_322_Sam3_Threshold_Sweep screen](demos/screenshots/delphi/_322_Sam3_Threshold_Sweep_screen.jpg)

粗语义图与精确掩膜对比；产物 `_map.png` —— _323_Sam3_Semantic_Map · 最小窗口
![_323_Sam3_Semantic_Map screen](demos/screenshots/delphi/_323_Sam3_Semantic_Map_screen.jpg)

掩膜转矢量 SVG，全区域含洞；产物 `_outline.svg` —— _324_Sam3_Geometry_SVG · 最小窗口
![_324_Sam3_Geometry_SVG screen](demos/screenshots/delphi/_324_Sam3_Geometry_SVG_screen.jpg)

一次推理，一文件夹实例裁剪；产物 `_325_crops\` —— _325_Sam3_Instance_Crops · 最小窗口
![_325_Sam3_Instance_Crops screen](demos/screenshots/delphi/_325_Sam3_Instance_Crops_screen.jpg)

一次分割生成自包含 HTML 报告；产物 `_326_report\` —— _326_Sam3_HTML_Report · 最小窗口
![_326_Sam3_HTML_Report screen](demos/screenshots/delphi/_326_Sam3_HTML_Report_screen.jpg)

两个概念两张掩膜，集合图；产物 `_set.png` —— _327_Sam3_Mask_Intersect · 最小窗口
![_327_Sam3_Mask_Intersect screen](demos/screenshots/delphi/_327_Sam3_Mask_Intersect_screen.jpg)

粗语义图 vs 精确掩膜；产物 `_result.json` —— _328_Sam3_Semantic_vs_Mask · 最小窗口
![_328_Sam3_Semantic_vs_Mask screen](demos/screenshots/delphi/_328_Sam3_Semantic_vs_Mask_screen.jpg)

提示词列表进、带标签批量出；产物 `_329_batch\` —— _329_Sam3_Batch_Prompts · 最小窗口
![_329_Sam3_Batch_Prompts screen](demos/screenshots/delphi/_329_Sam3_Batch_Prompts_screen.jpg)

整条链路部署自检；产物 `_result.json` —— _330_Sam3_Api_Smoke · 最小窗口
![_330_Sam3_Api_Smoke screen](demos/screenshots/delphi/_330_Sam3_Api_Smoke_screen.jpg)

单掩膜多边形简化阶梯；产物 `_ladder.png` —— _331_Sam3_Geometry_Simplify · 最小窗口
![_331_Sam3_Geometry_Simplify screen](demos/screenshots/delphi/_331_Sam3_Geometry_Simplify_screen.jpg)

同一提示的全部实例合并为并集掩膜；产物 `_union.png` —— _332_Sam3_Mask_Union · 最小窗口
![_332_Sam3_Mask_Union screen](demos/screenshots/delphi/_332_Sam3_Mask_Union_screen.jpg)

轻量 SVG 导出并与掩膜对照度量；产物 `_result.json` —— _333_Sam3_Geo_SVG_Light · 最小窗口
![_333_Sam3_Geo_SVG_Light screen](demos/screenshots/delphi/_333_Sam3_Geo_SVG_Light_screen.jpg)

四档透明度掩膜叠加；产物 `_tint.png` —— _334_Sam3_Overlay_Tint · 最小窗口
![_334_Sam3_Overlay_Tint screen](demos/screenshots/delphi/_334_Sam3_Overlay_Tint_screen.jpg)

二值形态学 erode / dilate / open / close 带 IoU；产物 `_result.json` —— _335_Sam3_Mask_Morph · 最小窗口
![_335_Sam3_Mask_Morph screen](demos/screenshots/delphi/_335_Sam3_Mask_Morph_screen.jpg)

掩膜转训练标签并回读；产物 `_check.png` —— _336_Sam3_Dataset_Labels · 最小窗口
![_336_Sam3_Dataset_Labels screen](demos/screenshots/delphi/_336_Sam3_Dataset_Labels_screen.jpg)

点提示多目标，逐个出 COCO / YOLO 标签；产物 `_coco_multi.json` —— _337_Sam3_Multi_Labels · 最小窗口
![_337_Sam3_Multi_Labels screen](demos/screenshots/delphi/_337_Sam3_Multi_Labels_screen.jpg)

抠图：RGBA 抠图、绿幕、白底；产物 `_sheet.png` —— _338_Sam3_Cutout_Pack · 最小窗口
![_338_Sam3_Cutout_Pack screen](demos/screenshots/delphi/_338_Sam3_Cutout_Pack_screen.jpg)

YOLO / COCO 标签文件回读审计；产物 `_review.png` —— _339_Sam3_Label_Review · 最小窗口
![_339_Sam3_Label_Review screen](demos/screenshots/delphi/_339_Sam3_Label_Review_screen.jpg)

---

## 作者

老张（PassByYou888）— 2026。仓库与反馈：<https://github.com/PassByYou888/SAM3.Pascal>（镜像：<https://gitee.com/passbyyou888/SAM3.Pascal>）。