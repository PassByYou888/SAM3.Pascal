# demos/runtime — 演示运行时组件

本目录存放演示程序运行所需的预编译 DLL（老张原创 LingoFuse 运行时与 mimalloc 分配器），**不含**模型权重和 `sam3_service.exe`（两者体积大且属独立产物，需自行下载/构建后复制）。

## 文件

- `LingoFuse64.dll` — LingoFuse IPC 运行时（Pascal 客户端与服务通信的底层，MIT）。
- `z_ipc_64.dll` — LingoFuse 的本地 IPC 传输层（MIT）。
- `mimalloc64.dll`、`mimalloc-redirect.dll` — mimalloc 分配器（Microsoft，MIT）。
- `z.dll` — Z 系辅助运行库（MIT）。
- `copy_runtime.ps1` / `copy_runtime.cmd` — 把上述 DLL 复制到演示输出目录 `demos/lazarus/binary` 与 `demos/delphi/binary`；带参数时一并复制 `sam3_service.exe` 与模型三件套。

## 复制 DLL

```powershell
cd demos\runtime
.\copy_runtime.ps1
```

等价于把 5 个 DLL 复制到 `demos\lazarus\binary\` 和 `demos\delphi\binary\`（目录不存在会自动创建）。

## 加上服务与模型

```powershell
# 模型先下到 cpp\gguf（见根 README「模型下载」）
.\copy_runtime.ps1 -ServiceExe ..\..\cpp\deploy\sam3_service.exe -ModelDir ..\..\cpp\gguf -Variant f16
```

脚本会把 `sam3_service.exe`、`sam3_model.gguf`、`sam3_model.gguf.tensor_map.json`、`sam3_bpe.txt.gz` 复制到演示输出目录（与 exe 同目录，服务按固定文件名查找）。也可用根目录的 `download_models.py --deploy-dir demos/lazarus/binary` 一步完成模型文件的部署。

## 参数

- `-ServiceExe <路径>` — 复制为 `sam3_service.exe`。
- `-ModelDir <目录>` — 含 `sam3-image-<variant>.gguf` 与 `.tensor_map.json` 的目录（`cpp\gguf`）。
- `-Variant f16|q8_0|f32` — 选用精度，默认 `f16`。
- `-Target <目录>` — 只复制到一个指定目录（默认两套演示目录各一份）。
- `-LazarusOnly` / `-DelphiOnly` — 只处理其中一套。

许可：LingoFuse 与 z_ipc、z 为 MIT（`LICENSES/LingoFuse-MIT.txt`），mimalloc 为 MIT（`LICENSES/mimalloc-MIT.txt`），详见 `THIRD_PARTY_NOTICES.md` 第 4 节。