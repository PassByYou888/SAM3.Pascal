# demos/lazarus — 31 台 Lazarus / FPC（LCL）演示

`_310` ~ `_340` 共 31 个独立工程，每个目录 4 个文件，构建产物与运行时依赖不进仓库。

## 目录结构

- `<演示名>/<演示名>.lpi` — Lazarus 工程文件，`lazbuild` 的输入。
- `<演示名>/<演示名>.lpr` — 程序入口。
- `<演示名>/<演示名>Form.pas` / `<演示名>Form.lfm` — 窗体逻辑与窗体布局（UI 只在 `.lfm` 里）。
- `Common/Sam3Port.Kit.pas` — 公共设施：`Sam3ExeDir` / `Sam3ExeBase` / `Sam3SideFile`（与 exe 同目录的旁路文件命名）、命令行解析（`HasCmd` / `CmdValue` / `CmdInt`）、运行日志（`OpenStream` / `Note` / `CloseFile` / `DrainTo`）、窗体截屏（`Sam3CaptureForm`，内部调 `PrintWindow`）、`Sam3PaintRaster` 把 `TMRaster` 画到 `TDrawEngine`、`Sam3BootOrLaunch` 启动或复用服务、以及不抛异常的读写助手。
- `Common/Sam3Port.Audit.pas` — 窗体自检：遍历控件、核对锚点、把窗口放大再缩小并比对控件坐标，日志里那句 `restored 1280x820, 0 mismatch(es) in total` 由它写出。
- `Common/Sam3Port.MorphUI.pas` — 掩膜清理开关的 LCL 半件（四个勾选框 + 一句说明）；与 Delphi 版 `Z.Sam3.MorphUI` 同题。

## 构建

工程内已写死仓库相对搜索路径：

- `OtherUnitFiles="..\Common;..\..\..\src;..\..\..\dep"`
- `UnitOutputDirectory="..\Temp\dcu\<演示名>"`
- `TargetFilename="..\binary\<演示名>.exe"`（`.lpi` 内为相对路径）

因此不依赖任何全局库路径，整棵树可拷到任何位置直接编译：

```powershell
cd demos\lazarus\_310_Sam3_Text_Segment
lazbuild _310_Sam3_Text_Segment.lpi
```

（`lazbuild` 需在 PATH 中，或写成 Lazarus 安装目录下的完整路径。）

全部 31 台（顺序编译，一台约 20 秒）：

```powershell
Get-ChildItem demos\lazarus\_3* -Directory | ForEach-Object {
    & lazbuild -B (Join-Path $_.FullName ($_.Name + '.lpi'))
}
```

- 可执行文件输出到 `demos\lazarus\binary\`，中间单元输出到 `demos\lazarus\Temp\dcu\<演示名>\`（两者都在 `.gitignore` 中）。
- 首次冷编译会把 `dep/` 的依赖单元一起编进本工程的 dcu 目录，单台约 22 秒；31 台在 5 路并行下约 3 分钟完成。

## 运行

```powershell
cd demos\lazarus\binary
.\_310_Sam3_Text_Segment.exe             # 交互：点窗口里的运行按钮
.\_310_Sam3_Text_Segment.exe --auto      # 无人值守：跑完、写产物、自动关闭
.\_310_Sam3_Text_Segment.exe --auto="red car"   # 覆盖默认提示词
.\_310_Sam3_Text_Segment.exe --morph=denoise,morph,prune,smooth --noboot --no-shot
```

- 服务不是前置条件：演示探测端点（默认 `ipc:sam3_svc`，环境变量 `SAM3_ENDPOINT` 可覆盖），无人应答就拉起同目录的 `sam3_service.exe` 并记下启动耗时；已有服务直接复用。
- 运行所需文件与 exe 同目录：`LingoFuse64.dll`、`z_ipc_64.dll`、`mimalloc64.dll`、`mimalloc-redirect.dll`、`z.dll`（从 `demos/runtime` 复制，或运行 `demos\runtime\copy_runtime.ps1`）；`sam3_service.exe`、`sam3_model.gguf`、`sam3_model.gguf.tensor_map.json`、`sam3_bpe.txt.gz`（自行构建/下载后放入）。
- 除 `_313`（只看服务状态）与 `_340`（合成图）外，其余 29 台都需要与 exe 同目录的输入图 `<演示名>_data.jpg`（默认提示词指向的素材）。这 29 张原本就是同一张约 87 KB 的普通照片，仓库未附带（版权不明），请自备任意一张 JPG 复制成对应文件名即可，例如 `Copy-Item my.jpg _310_Sam3_Text_Segment_data.jpg`。缺图时演示会在窗口与日志里报 `source image missing` 并直接结束。

## 截图

31 张，均在 `demos/screenshots/lazarus/`，文件名 `<演示名>_screen.jpg`。完整清单与说明见 `demos/README.md`，图库见根目录 `README.md`。

## 已知差异

- 带 `--morph=` / `--noboot` / `--no-shot` 额外开关的是 `_310`~`_319`，它们直接解析 `ParamStr`；`_320`~`_340` 使用 `Sam3Port.Kit` 的 `HasCmd` / `CmdValue`，只认 `--auto` 与 `--auto=<提示词>`。两套解析并存是移植历史，不是缺陷。
- 文本提示词走 CLIP BPE 英文词表，不支持中文提示词。