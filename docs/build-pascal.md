# Pascal 侧：依赖闭包、构建与运行

## 1. 仓库里的 Pascal 部分

- `src/` — SAM3 客户端库，6 个单元：`Z.Sam3.API`、`Z.Sam3.Runtime`、`Z.Sam3.Raster`、`Z.Sam3.Post`、`Z.Sam3.Morph`、`Z.Sam3.Geometry`（详见 `docs/api.md`）。
- `dep/` — `src/` 与 `demos/` 的传递依赖闭包，共 320 个文件（`.pas` / `.inc` / `.rc` / `.RES` / `.zFont` / `.asm` / `.obj`），全部平铺在一个目录里。
- `demos/lazarus/`、`demos/delphi/` — 两套演示（见各自目录的 `README.md`）。
- `demos/runtime/` — 5 个运行时 DLL 与复制脚本。

## 2. 依赖闭包是怎么导出的

1. 从 `src/*.pas`、`demos/lazarus/**`（含 `Common`）、`demos/delphi/**`（含 `Common`）的 `uses` 子句出发，递归解析到母体库根下的同名单元，得到闭包清单。
2. 闭包里每个单元引用的 `{$I ...}` 包含文件一并纳入；`{$I ..\Z.Define.inc}` 与 `{$I ../Z.Define.inc}` 统一改写为 `{$I Z.Define.inc}`，与 `dep/` 扁平布局一致。
3. LCL 版演示（`demos/lazarus`）只靠 FPC 闭包即可编译；Delphi 版演示与 `Z.Sam3.*` 在 Delphi 下还会用到 FMX 绘制链的一小段单元，因此又补入 9 个 Delphi 侧单元（`Z.DrawEngine.SlowFMX`、`Z.IOThread`、`Z.MediaCenter`、`Z.ZDB`、`Z.ZDB.HashField_LIB`、`Z.ZDB.HashItem_LIB`、`Z.ZDB.ItemStream_LIB`、`Z.ZDB.ObjectData_LIB`、`Z.ZDB2.FileEncoder`）以及字体与 MD5 资源（`MemoryRaster_DefaultFont.RES`、`MemoryRaster_LargeFont.RES`、两个 `.rc`、两个 `.zFont`、`Z.MD5_32.asm`、`Z.MD5_64.asm`、`Z.MD5_32.obj`、`Z.MD5_64.obj`）。
4. 导出后核对：所有单元的 include 目标在 `dep/` 内均能找到，缺失 0；Lazarus 31/31、Delphi 30/30 用仓库内相对路径冷编译通过（见 `docs/verification.md`）。
5. 为降低许可风险，`dep/Z.AES.pas`、`dep/Z.Int128.pas` 换用了同体系 Z-H265 的 clean-room 实现（接口不变，双编译器复验通过）。

`dep/` 的分族清单与来源见 `docs/module-map.md` 与 `THIRD_PARTY_NOTICES.md`。

## 3. 构建演示

### Lazarus（FPC 3.2.2 + Lazarus 4.8）

`.lpi` 已写 `OtherUnitFiles="..\Common;..\..\..\src;..\..\..\dep"`、`UnitOutputDirectory="..\Temp\dcu\<演示名>"`、`TargetFilename="..\binary\<演示名>.exe"`：

```powershell
cd demos\lazarus\_310_Sam3_Text_Segment
lazbuild _310_Sam3_Text_Segment.lpi
```

### Delphi（Studio 37.0，Release / Win64）

`.dproj` 已写 `DCC_UnitSearchPath = ..\Common;..\..\..\src;..\..\..\dep`、`DCC_ExeOutput = ..\binary`、`DCC_DcuOutput = ..\Temp\dcu\$(Platform)\$(Config)`：

```cmd
cd demos\delphi\_310_Sam3_Text_Segment
call "<Studio>\bin\rsvars.bat"
msbuild /nologo /t:Build /p:Config=Release /p:Platform=Win64 _310_Sam3_Text_Segment.dproj
```

细节（整批构建、并行、已知差异）见 `demos\lazarus\README.md` 与 `demos\delphi\README.md`。`<Studio>` 指 Embarcadero Studio 37.0 安装目录（默认 `Program Files (x86)\Embarcadero\Studio\37.0`）；`lazbuild` 需在 PATH 中或写完整路径。

## 4. 运行时文件部署

演示或你自己的程序运行前，exe 同目录需要：

1. `demos/runtime` 的 5 个 DLL（`LingoFuse64.dll`、`z_ipc_64.dll`、`mimalloc64.dll`、`mimalloc-redirect.dll`、`z.dll`）：
   ```powershell
   cd demos\runtime
   .\copy_runtime.ps1
   ```
2. `sam3_service.exe`（由 `cpp/sam3_service_lf/build_service.ps1` 构建）与模型三件套（`sam3_model.gguf`、`sam3_model.gguf.tensor_map.json`、`sam3_bpe.txt.gz`）：
   ```powershell
   # 在仓库根：下载 F16 并部署到指定演示目录
   python download_models.py --deploy-dir demos\lazarus\binary
   # 再把服务 exe 与 DLL 一起放进去
   .\demos\runtime\copy_runtime.ps1 -ServiceExe <你的构建输出>\sam3_service.exe
   ```
3. 除 `_313` 与 `_340` 外，每台演示还需要一张与 exe 同名的输入图 `<演示名>_data.jpg`（默认提示词使用的素材；原套件 29 台用的是同一张普通照片，仓库未附带，请自备任意 JPG 改名）。

## 5. 运行

```powershell
cd demos\lazarus\binary
.\_330_Sam3_Api_Smoke.exe --auto      # 六道部署自检：info / 文本 / 点 / 框 / rich 掩膜 / 几何
.\_310_Sam3_Text_Segment.exe --auto   # 文本提示分割
```

- 没有服务时演示自己拉起 `sam3_service.exe` 并等待就绪；已有服务直接复用。
- 端点默认 `ipc:sam3_svc`，环境变量 `SAM3_ENDPOINT` 可覆盖为其他 LingoFuse 端点。
- 产物写在 exe 同目录，命名 `<exe 基名>_<用途>.<扩展>`；运行日志 `_run.log` 记录每一步耗时、窗口自检与服务启动时间。

## 6. 在你自己的程序里使用

在 Delphi 或 Lazarus/FPC 工程里：

- 把 `src` 与 `dep` 加入搜索路径（Delphi：`DCC_UnitSearchPath`；FPC：`-Fu` 或 `.lpi` 的 `OtherUnitFiles`），把 `demos/runtime` 的 DLL 放到 exe 同目录。
- 引用 `Z.Sam3.API`、`Z.Sam3.Runtime`，以及按需引用 `Z.Sam3.Raster` / `Z.Sam3.Post` / `Z.Sam3.Morph` / `Z.Sam3.Geometry`。需要“没服务就拉起”时，借用演示公共单元里的 `Sam3BootOrLaunch`（Lazarus：`demos/lazarus/Common/Sam3Port.Kit.pas`；Delphi：`demos/delphi/Common/Z.Sam3.FMX.pas`）：

```pascal
uses SysUtils, Classes, Z.Sam3.API, Z.Sam3.Runtime, Sam3Port.Kit; // Delphi 换成 Z.Sam3.FMX

var C: TSam3_Client; Job: TSam3_Job; Img: TBytes; Err: string;
begin
  C := TSam3_Client.Create(Sam3_Endpoint);      // 默认 ipc:sam3_svc，可读 SAM3_ENDPOINT
  try
    if not Sam3BootOrLaunch(C, Sam3_Endpoint, Err) then raise Exception.Create(Err);
                                                 // 已有服务直接复用，没有则拉起同目录 sam3_service.exe
    Img := ...;                                  // 任意 JPG/PNG 字节
    if C.Segment_Text('person', Img, 180000, 8000, Job) and Job.Ok then
      // Job.Detections / Job.Artifacts（overlay.png、det_0.mask.png ...）
      ;
  finally
    C.Free;
  end;
end;
```

- 如果服务已经由你（或别的程序）启动，只需 `Z.Sam3.Runtime.Sam3_Boot(C, Sam3_Endpoint, Err)`：它做一次连接并在 15 秒内轮询 `sam3_info`，不负责创建进程；`Sam3_Launch_Service` 只创建进程、立即返回，也不等待加载完成。
- 参数含义与全部方法见 `docs/api.md`；`Sam3Port.Kit` / `Z.Sam3.FMX` 里还有可直接借用的日志、截屏与启动助手。