# 构建验证记录

本页记录 SAM3.Pascal 发布树在导出整理阶段实际执行过的核对与验证，全部在 Windows x64 上完成。凡是未执行的项目都明确写在「未覆盖项」，不把编译通过说成运行通过。

## 1. 发布树盘点

- 发布树共 2,640 个文件、约 101.4 MB（不含 `.git`、构建产物、模型权重与可执行文件）。
- `cpp/`：1,933 个文件、19.8 MB（其中 `third_party/ggml` 为上游只读副本 1,821 个文件）。
- `src/`：6 个 Pascal 单元、0.1 MB。
- `dep/`：320 个文件、64.0 MB（编译依赖闭包，见 `docs/module-map.md`）。
- `demos/lazarus/`：129 个文件、1.1 MB（31 个工程 + `Common` + 两份 README）。
- `demos/delphi/`：154 个文件、7.6 MB（30 个工程 + `Common` + 两份 README）。
- `demos/screenshots/`：59 张 JPG、5.2 MB（Lazarus 31 张、Delphi 28 张）。
- `demos/runtime/`：9 个文件、3.4 MB（5 个 DLL + 复制脚本 + 两份 README）。
- `docs/`、`LICENSES/`、根目录文档与脚本：约 0.3 MB。
- 排除项：模型权重（`.gguf`，F16 约 1.8 GB）、`sam3_service.exe` 等编译产物、`build-*/`、`Temp/`、`binary/` 均未进入仓库。

## 2. 源码与工程整理

- **注释与脚本脱敏**：把 22 个文件注释与脚本文本中的本机盘符、共享目录和母体库路径换成通用描述，涉及若干 Delphi `.dproj/.dpr`、Lazarus 与 Delphi 的 `Common` 及窗体源码、`demos/runtime/copy_runtime.ps1`、`dep/Z.JLS.Global.pas`、`dep/Z.MemoryRaster.Font.inc`、`src/Z.Sam3.Runtime.pas`（仅注释）。源码行为不变。
- **Delphi 工程文件修复**：
  - `_319` ~ `_339` 原 `.dproj` 是 `_310` 的复制品，`<MainSource>`、`<ProjectName>`、`DCCReference`、`<Form>` 仍写 `_310_Sam3_Text_Segment`，已逐个改回各自工程名。
  - `_317`、`_318` 原 `.dproj` 第 2 行含本机绝对搜索路径，已删除。
  - 30 个 `.dproj` 统一在首个含 `<AppType>Application</AppType>` 的 PropertyGroup 写入 `<DCC_UnitSearchPath>..\Common;..\..\..\src;..\..\..\dep</DCC_UnitSearchPath>`，全部为仓库相对路径。
- **Delphi 演示补自动拉起服务**：原 Delphi 窗体只调用 `Z.Sam3.Runtime.Sam3_Boot`，该函数只做一次连接与 `sam3_info` 轮询、不创建进程，所以新拷贝的目录必须先手工启动 `sam3_service.exe`，未启动时 `_330` 冒烟会报「已连上端点 ipc:sam3_svc，但 15000 ms 内 sam3_info 未返回 ok」。发布前在 `demos/delphi/Common/Z.Sam3.FMX.pas` 增加 `Sam3BootOrLaunch(Client, Endpoint, out Error)`：已有服务则复用；没有服务但部署文件齐全时调用 `Sam3_Launch_Service`（日志写到临时目录的 `sam3_service_boot.log`），等日志出现 `ready: app=` 后再连接，最多 3 次；29 个窗体的启动调用改为它，`_317`、`_318` 同时补上 `Z.Sam3.FMX` 引用。Lazarus 套件的同类逻辑一直在 `demos/lazarus/Common/Sam3Port.Kit.pas` 的 `Sam3BootOrLaunch` 里。
- **依赖闭包替换**：`dep/Z.AES.pas`（148 KB 旧版 → 23.7 KB）与 `dep/Z.Int128.pas`（64 KB 旧版 → 43.5 KB）换成 Z-H265 的 clean-room 实现，接口不变，两套编译器复验通过。
- **C++ 树**：`cpp/` 内 6 份 Markdown 文档把表格改写为列表；构建脚本中的本机候选路径改为通用写法；`zlib_static/` 只保留 `include/` 与 `build_zlib.bat`。上游 `third_party/ggml` 保持只读原样。

## 3. 两道门禁

- **隐私脱敏校验**（`check-submit-privacy.ps1`，排除只读的 `cpp\third_party\`）：`OK: 543 text file(s) checked, 0 privacy violations.`
- 不排除时仅剩 `cpp/third_party/ggml/src/ggml-cuda/CMakeLists.txt` 3 条命中：2 条为上游注释里的 RTX 型号文字，1 条为正则片段 `\1a\2` 的误报；该文件属上游只读副本，未改动，在此披露。
- **Markdown 排版校验**（`check-md-layout.ps1`）：仓库内全部 Markdown 文件通过，0 条违规（无表格、无框线字符、无文本拼图、无 Tab 缩进）。
- 截图 59 张均经 OCR 检查并遮蔽画面日志区中的盘符与共享路径后转成 JPG（质量 50），复核命中 0 条残留。

## 4. 编译验证（从发布树副本冷编译）

把最终暂存树完整同步到独立目录后，全部使用仓库内相对搜索路径、无全局库路径：

- **Lazarus 4.8 / FPC 3.2.2，Release**：31/31 个 `.lpi` 用 `lazbuild -B` 5 路并行构建，耗时 162 s；31 个 `build.log` 均含 Linking/success 且 0 Error/Fatal，31 个 exe 时间戳落在 20:36:39 ~ 20:38:58 的连续窗口内，31 个 exe 合计 418.5 MB。
- **Delphi Studio 37.0，Release / Win64**：30/30 个 `.dproj` 用 `msbuild`（`/t:Build /p:Config=Release /p:Platform=Win64`）8 路并行构建，每台独立 `DCC_DcuOutput`，耗时 61 s（单台约 15 s）；结果 `DONE OK=30 FAIL=0 elapsed=61s`，30 个 exe 合计 595 MB。
- 注：一次并行脚本的结果汇总曾把 Lazarus 的 `ExitCode` 读成空值而误报 `FAIL exit=`，属 PowerShell 5.1 在 `HasExited` 后未 `WaitForExit()` 的写法问题；以 31 份编译日志与 31 个 exe 的时间戳、大小为准确认 31/31 成功，校验脚本已改为先 `WaitForExit()` 再读 `ExitCode`。Delphi 的复验脚本采用修正后的写法。
- 最终代码状态（含 Delphi 启动助手与文档修订）复验：Delphi 30/30 再次全部通过（60 s）；Lazarus 侧未再改动源码。

## 5. 端到端实跑（冒烟）

部署环境：把 `demos/runtime` 的 5 个 DLL、`sam3_service.exe`（CPU 构建）、F16 模型三件套（`sam3_model.gguf` 1,804,858,464 B、`sam3_model.gguf.tensor_map.json`、`sam3_bpe.txt.gz`）以及同名输入图 `_330_Sam3_Api_Smoke_data.jpg` 放到编译输出目录，运行 `_330_Sam3_Api_Smoke.exe --auto`。该程序依次检查六项：`sam3_info`、`sam3_text_segment`、`sam3_segment(point)`、`sam3_segment(box)`、`sam3_rich(mask)`、`geometry`。

- **Lazarus 版 `_330`**：`exit=0`，总耗时 171 s，结果 **6 / 6 PASS**。
  - 启动：日志显示 `launched sam3_service.exe pid 9748 | ready in 8000 ms, connected on attempt 1`，`sam3_info` 110 ms。
  - 推理：`sam3_text_segment` 30,547 ms（1 个实例）；`sam3_segment(point)` 32,265 ms（3 个实例）；`sam3_segment(box)` 60,781 ms（3 个实例）；`sam3_rich(mask)` 30,563 ms（掩膜 904x600，2 个 artifact）；`geometry` 453 ms（顶点 2651、孔洞 151、面积 216,809 px²）。
  - 演示退出后它自己拉起的 `sam3_service` 也随之结束。
  - 注意：缺少 `_330_Sam3_Api_Smoke_data.jpg` 时程序会立即退出并打印 `source image missing`。
- **Delphi 版 `_330`**：补启动助手前两次均失败（`exit=0` 但业务失败，耗时约 27 s）：`探测: 端点 ipc:sam3_svc` → `探测失败: 已连上端点 ipc:sam3_svc，但 15000 ms 内 sam3_info 未返回 ok`。补 `Sam3BootOrLaunch` 并重编 30 台后重跑：`exit=0`，总耗时 171 s，结果 **6 / 6 PASS**。
  - 启动：日志显示 `launched sam3_service.exe pid 13228 | ready in 8400 ms, connected on attempt 1: 端点就绪，用时 2531 ms`，探测阶段总用时 11,125 ms。
  - 推理：`sam3_info` 101 ms；`sam3_text_segment` 30,652 ms（1 个实例）；`sam3_segment(point)` 31,747 ms（3 个实例）；`sam3_segment(box)` 62,145 ms（3 个实例）；`sam3_rich(mask)` 30,145 ms（掩膜 904x600，2 个 artifact）；`geometry` 177 ms（顶点 2651、孔洞 151、面积 216,809 px²）；自检合计 155,012 ms。
  - 演示退出后 `sam3_service` 保持常驻（Delphi 版不结束服务进程），再次运行演示会直接复用。
- 两台 `_330` 的 `_result.json` 与 `_run.log` 均在各自目录生成，实例数与几何度量一致，说明两套客户端走的是同一条服务链路。
- 输入图说明：其余 29 台演示所需的 `<演示名>_data.jpg` 在原始套件中是同一张 87,574 B 的普通照片（`_313`、`_340` 不需要），仓库未附带该照片，请自备任意 JPG 改名。

## 6. 未覆盖项

- 只对 `_330_Sam3_Api_Smoke` 做了端到端实跑；其余 30 题（Lazarus 30 题、Delphi 29 题）只做了编译验证与截图整理，未逐台实跑。
- C++ 侧构建脚本与 `sam3_service.exe` 来自已编译、已调试的 C++ 母树；本仓库没有在验证机上重新执行 `build_cpu.ps1` / `build_service.ps1` 的完整日志，构建步骤以 `cpp/` 自带脚本和 `docs/build-cpp.md` 为准。
- Delphi 套件不含 `_340`，`_317`、`_318`、`_340` 没有 Delphi 截图。
- 未测试 CUDA / Vulkan / Metal 后端下的服务；冒烟使用 CPU 构建与 F16 权重。
- Linux、macOS 未验证。