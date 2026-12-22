# 系统架构

SAM3.Pascal 把“推理”和“使用推理结果”分成两个进程：

- **C++ 引擎进程**：`sam3_service.exe`（由 `cpp/` 构建）加载一次 GGUF 权重，常驻内存，通过 LingoFuse 应用名 `sam3_api` 对外提供 `sam3_info`、`sam3_text_segment`、`sam3_segment`、`sam3_rich` 四个 API。
- **Pascal 客户端进程**：任意使用 `Z.Sam3.API` / `Z.Sam3.Runtime` 的程序（31 台 Lazarus 演示、30 台 Delphi 演示或你自己的应用），通过 LingoFuse 导入单元 `lingofuse_import`（`LF_Call`）发请求，拿回 JSON 结果、检测框与 PNG 掩膜产物。

## 组件关系

```mermaid
flowchart LR
  subgraph APP["Pascal 客户端进程（演示 / 你的应用）"]
    UI["LCL / FMX 窗体"] --> RT["Z.Sam3.Runtime<br/>启动或复用服务"]
    UI --> API["Z.Sam3.API<br/>TSam3_Client"]
    RT --> API
    API --> RASTER["Z.Sam3.Raster<br/>图像解码 / 叠加预览"]
    API --> GEO["Z.Sam3.Geometry<br/>掩膜转多边形图 / SVG"]
    API --> POST["Z.Sam3.Post + Z.Sam3.Morph<br/>去噪 / 形态学 / 后处理"]
    GEO --> DEP["dep/ + src/<br/>Z 系基础库"]
    POST --> DEP
    RASTER --> DEP
    API --> LF["lingofuse_import<br/>LF_Call"]
  end

  subgraph SVC["sam3_service.exe 进程"]
    SAPI["sam3_api.hpp / sam3_service.cpp<br/>协议编解码"] --> PIPE["sam3 管线<br/>vision trunk + text encoder + fusion + decoder + heads"]
    PIPE --> GGML["ggml 后端<br/>CPU / CUDA / Vulkan / Metal"]
    PIPE --> W["sam3_model.gguf<br/>+ tensor_map.json"]
    PIPE --> B["sam3_bpe.txt.gz<br/>CLIP BPE 词表"]
  end

  LF <-->|"LingoFuse IPC：请求 payload / JSON 响应"| SAPI
  SAPI -.->|"UID 通知：overlay.png、det_0.mask.png 等 PNG 产物"| API
```

- 请求方向：客户端把图像字节与提示（文本 / 点 / 框 / rich 组合）按固定二进制布局打包，经 `LF_Call` 发到服务应用 `sam3_api`；服务同步返回 JSON（`ok`、耗时、检测框、掩膜 bbox、presence、session 等字段）。产物 PNG 由服务通过 LingoFuse 的 UID 通知反向推给客户端，客户端按 `Task_ID` 归集。
- 默认端点：`TSam3_Client.Create` 的默认参数是 `127.0.0.1:32768`（LingoFuse 直连）；`Z.Sam3.Runtime.Sam3_Endpoint`（演示程序都走它）默认 `ipc:sam3_svc`（本机 IPC 名），并优先读取环境变量 `SAM3_ENDPOINT`。
- 模型只在服务启动时加载一次；所有请求共享同一份已加载权重，适合连续多次提示（会话复用、阈值扫描等演示）。

## 一次文本提示的时序

```mermaid
sequenceDiagram
  participant D as 演示（LCL / FMX）
  participant C as TSam3_Client（Z.Sam3.API）
  participant R as Z.Sam3.Runtime
  participant S as sam3_service.exe
  D->>C: Start()
  D->>R: Sam3BootOrLaunch(Client, Endpoint)（内部调 Sam3_Boot）
  R->>S: 探测进程 / 端点，没有则创建 sam3_service.exe 并等 ready
  S-->>R: sam3_info 就绪（模型加载完成）
  R-->>D: 启动耗时
  D->>C: Segment_Text("person", jpegBytes, Timeout, ArtifactWait)
  C->>S: LF_Call("sam3_text_segment", payload)
  S->>S: 解码图像 → 文本编码 → 融合 → 检测 → 分割
  S-->>C: JSON 响应（detections / bbox / score）
  S--)C: 通知推送 overlay.png、det_0.mask.png
  C-->>D: TSam3_Job（Detections + Artifacts）
  D->>D: Z.Sam3.Raster / Post / Morph / Geometry 展示与测量
```

## 部署目录（运行期）

```text
<你的运行目录>\
  <demo>.exe                 演示或你的程序
  LingoFuse64.dll            LingoFuse IPC 运行时（demos/runtime 提供）
  z_ipc_64.dll               本地 IPC 传输（demos/runtime 提供）
  mimalloc64.dll             分配器（demos/runtime 提供）
  mimalloc-redirect.dll      分配器重定向（demos/runtime 提供）
  z.dll                      Z 系辅助运行库（demos/runtime 提供）
  sam3_service.exe           服务（由 cpp/sam3_service_lf 构建）
  sam3_model.gguf            权重（f16 约 1.8 GB / q8_0 约 1.0 GB / f32 约 3.2 GB）
  sam3_model.gguf.tensor_map.json   张量别名表（必需）
  sam3_bpe.txt.gz            BPE 词表（来自 cpp/assets）
```

服务按固定文件名在**自身所在目录**查找模型与词表；客户端按自身 exe 目录定位 `sam3_service.exe`。因此“所有东西放同一目录”是最省事的用法。

## 三层代码边界

- `src/`（6 个单元，约 3,800 行）：与业务无关的客户端库。`Z.Sam3.API` 不依赖 UI 也不依赖光栅，可在工作线程中调用；`Z.Sam3.Runtime` 负责进程与端点；其余四个单元是结果处理。
- `dep/`（320 个文件）：`src/` 与 `demos/` 的传递依赖闭包（Z 系基础库 + 图形/JSON/IPC/光栅 + 字体资源），扁平存放，所有 `include` 统一为 `Z.Define.inc`。
- `cpp/`：C++ 引擎与 IPC 服务；与 Pascal 侧唯一的契约是 `sam3_api.hpp` 定义的二进制请求布局与 JSON 响应字段（`Z.Sam3.API.pas` 头部注释与之一一对应）。

## 为什么用独立服务进程

- **一份权重、多客户端**：模型 1.8 GB，加载一次即可服务任意数量的客户端与连续请求（`_313`、`_320` 演示监控与复用）。
- **编译器无关**：Delphi 与 FPC 共用同一个服务二进制，Pascal 侧只需 LingoFuse 运行时 DLL。
- **语言无关**：任何能说 LingoFuse 或 HTTP 桥的客户端（含 Python / Rust 绑定所用的 `sam3-api-service`）都能复用同一套协议。