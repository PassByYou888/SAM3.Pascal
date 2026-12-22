# demos/delphi — 30 台 Delphi（FMX）演示

`_310` ~ `_339` 共 30 个独立工程（**不含 `_340_Sam3_Geo_Islands`**，该题只有 Lazarus 版）。每个目录 5 个文件。

## 目录结构

- `<演示名>/<演示名>.dproj` — Delphi 工程文件，`msbuild` 的输入。
- `<演示名>/<演示名>.dpr` — 程序入口。
- `<演示名>/<演示名>_Frm.pas` / `_Frm.fmx` — 窗体逻辑与 FMX 窗体布局。
- `<演示名>/<演示名>.res` — 工程资源（二进制，不转码）。
- `Common/Z.Sam3.FMX.pas` — FMX 侧公共设施：演示在无人值守时抓取自己窗口并存到 exe 旁边（GDI `PrintWindow` 封装），以及 `Sam3BootOrLaunch`（探测/拉起/等待就绪的一站式启动助手）。
- `Common/Z.Sam3.MorphUI.pas` — 掩膜清理开关的 FMX 半件（四个勾选框 + 一句说明，绑定 `Z.Sam3.Morph` 的四个阶段）。

## 构建

工程内已写入仓库相对搜索路径 `DCC_UnitSearchPath = ..\Common;..\..\..\src;..\..\..\dep`；输出目录 `DCC_ExeOutput = ..\binary`，单元输出 `DCC_DcuOutput = ..\Temp\dcu\$(Platform)\$(Config)`。推荐 Release / Win64。

```cmd
cd demos\delphi\_310_Sam3_Text_Segment
call "<Studio>\bin\rsvars.bat"
msbuild /nologo /t:Build /p:Config=Release /p:Platform=Win64 _310_Sam3_Text_Segment.dproj
```

（`<Studio>` 指 Embarcadero Studio 37.0 的安装目录，默认位于 `Program Files (x86)\Embarcadero\Studio\37.0`，按本机实际安装位置替换。）

全部 30 台（顺序）：

```powershell
Get-ChildItem demos\delphi\_3* -Directory | ForEach-Object {
    msbuild /nologo /t:Build /p:Config=Release /p:Platform=Win64 (Join-Path $_.FullName ($_.Name + '.dproj'))
}
```

- 实测：Delphi Studio 37.0，Release / Win64，30/30 全部编译通过，8 路并行约 61 秒；单台约 15 秒。可执行文件输出到 `demos\delphi\binary\`（约 20 MB/台）。
- 并行编译时为每个工程传入独立的 `DCC_DcuOutput`（`/p:DCC_DcuOutput=..\Temp\dcu\<演示名>`），避免共享 dcu 目录；不并行时用工程默认值即可。
- 说明：原始 Delphi 工程文件里 `_319`~`_339` 的 `<MainSource>` / `<ProjectName>` / `DCCReference` 曾残留 `_310_Sam3_Text_Segment`，`_317`、`_318` 曾带本机绝对搜索路径；发布前已逐个修正为各自工程名与仓库相对路径（见根 README「命名与迁移说明」）。
- 说明：原始 Delphi 窗体只调用 `Z.Sam3.Runtime.Sam3_Boot`，而该函数只连接、不创建服务进程，新部署目录必须先手工启动 `sam3_service.exe`；发布前在 `Common/Z.Sam3.FMX.pas` 增加与 Lazarus 同契约的 `Sam3BootOrLaunch`，并把 29 个窗体的启动调用改用它（`_313` 走自己的轮询逻辑，`_317`、`_318` 顺带补上对该单元的引用）。现在两套套件行为一致：已有服务复用，没有就拉起同目录的 `sam3_service.exe`、等日志出现 `ready: app=` 后再连接。Delphi 演示退出时不结束它拉起的服务（服务常驻，后续演示直接复用）。

## 运行

```powershell
cd demos\delphi\binary
.\_310_Sam3_Text_Segment.exe            # 交互
.\_310_Sam3_Text_Segment.exe --auto     # 无人值守
```

与 Lazarus 套件相同的约定：探测端点 `ipc:sam3_svc`（或 `SAM3_ENDPOINT`），没有服务就经 `Z.Sam3.FMX.Sam3BootOrLaunch` 拉起同目录的 `sam3_service.exe` 并等加载完成；每台（`_313` 除外）需要同名输入图 `<演示名>_data.jpg`；所需 DLL、服务与模型文件的放置方式见 `demos/runtime/README.md`。

## 截图

28 张，位于 `demos/screenshots/delphi/`，文件名 `<演示名>_screen.jpg`。**`_317`、`_318`、`_340` 没有 Delphi 截图**（`_340` 无 Delphi 版；`_317`、`_318` 的截图只有 Lazarus 版）。完整清单见 `demos/README.md`。