# Z.Sam3.* 客户端库 API

`src/` 下 6 个单元的分工：

- `Z.Sam3.API` — 协议与客户端（`TSam3_Client`），不依赖 UI 也不依赖光栅，可在工作线程调用。
- `Z.Sam3.Runtime` — 服务进程与端点的探测、启动、等待与关闭。
- `Z.Sam3.Raster` — 把服务返回的 PNG 产物与输入图变成 `TMRaster`，叠加掩膜、画框、合成预览。
- `Z.Sam3.Morph` — 掩膜清理链（去噪、平滑、开闭运算、填洞、去小岛、轮廓样条平滑）。
- `Z.Sam3.Post` — 清理后的连通域统计、业务规则判定与报告。
- `Z.Sam3.Geometry` — 掩膜转 Z 多边形图（`T2DPolygonGraph`）、度量、JSON、绘制与栅格化。

所有单元同时兼容 FPC（Lazarus）与 Delphi（`{$DEFINE FPC_DELPHI_MODE}` + `{$I Z.Define.inc}`，无第三方依赖，JSON 走 `Z.Json`）。

## 1. 传输契约（`Z.Sam3.API` 常量）

- 二进制请求魔数（小端）：`C_Sam3_Magic_Text = $53414754`（'SAGT'）、`C_Sam3_Magic_Seg = $53414753`（'SAGS'）、`C_Sam3_Magic_Rich = $53414752`（'SAGR'）、通知 `C_Sam3_Magic_Notify = $53414E50`（'SANP'）。
- 服务端 LingoFuse 应用名：`sam3_api`；API 名：`sam3_info`、`sam3_text_segment`、`sam3_segment`、`sam3_rich`；通知回调：`sam3_notify_from_service`（默认）。
- 提示模式：`C_Sam3_Mode_Point = 0`、`C_Sam3_Mode_Box = 1`。
- rich 提示的 `Want_*` 标志：`C_Sam3_Rich_Want_Masks = $1`、`Want_Semantic = $2`、`Want_Overlay = $4`、`Want_Det_Png = $8`；`C_Sam3_Rich_Default = Masks or Overlay or Det_Png`。会话模式：`C_Sam3_Session_None = 0`、`Open = 1`、`Close = 2`。
- 默认端点常量 `C_Sam3_Default_Endpoint = '127.0.0.1:32768'`（`TSam3_Client.Create` 默认参数）；`Z.Sam3.Runtime.Sam3_Endpoint` 则默认 `ipc:sam3_svc` 并优先读环境变量 `SAM3_ENDPOINT`。

## 2. 记录类型

- `TSam3_Detection` — 一个检测实例：`Score`、`Box_XYXY[0..3]`（模型返回的框，像素坐标）、`Mask_BBox[0..3]`（二值掩膜紧包围盒）、`Mask_Area`、`Mask_Index`。
- `TSam3_Artifact` — 服务推送的一个完整 PNG 文件：`Name`（如 `overlay.png`、`det_0.mask.png`）、`Data: TBytes`。
- `TSam3_Rich_Prompt` — 一次 rich 提示：`Text`、`Points_XY`（归一化 x1,y1,x2,y2,…）+ `Point_Labels`（1 正 0 负）、`Boxes_CXCYWH`（归一化 cx,cy,w,h）+ `Box_Labels`、`Threshold`（<0 用服务端按模态的默认值）、`Max_Keep`（0 保留全部）、`Want_Semantic` / `Want_Detection_Masks` / `Want_Overlay` / `Want_Det_Png`、`Session_Mode`、`Session_ID`（0 由服务端分配）。
- `TSam3_Job` — 一次推理的全部产出：`Ok`、`Task_ID`、`Width`、`Height`、`Error_`、`Detections: TSam3_Detections`、`Artifacts: TSam3_Artifacts`；rich 专有：`Presence`（该概念是否存在于图中的 0..1 概率，已并入 `Score`）、`Threshold`、`Max_Keep`、`Session_ID`、`Cached`、`Encode_MS`、`Infer_MS`、`Semantic_W`、`Semantic_H`、`Notify_Attempted`。方法：`Find_Artifact(Name_)`、`Find_Detection_Mask(Index)`（按索引找 `det_<n>.mask.png`）、`Find_Semantic`。
- `TSam3_Client_State` — `scs_Idle`、`scs_Preparing`、`scs_Ready`、`scs_Closed`。

## 3. `TSam3_Client`

- `Create(Endpoint_ = C_Sam3_Default_Endpoint; App_Name = 'sam3_client'; Notify_Api = C_Sam3_Default_Notify_Api)` / `Destroy`。
- `Start(out Error_: string): Boolean` — 准备 LingoFuse 运行时、打开客户端通道、绑定本地通知应用；每进程调用一次即可。`Stop` 关闭。
- `Query_Info(out Json: string): Boolean` — 轻量状态探测，返回服务端原始 JSON（模型路径、是否忙、上次推理耗时等）。
- `Segment_Text(Prompt, Image_Bytes, Timeout_Ms, Artifact_Wait_Ms, out Job): Boolean` — 文本提示（英文 CLIP BPE 词表，如 `person`、`red car`）。
- `Segment_Point(Points, Image_Bytes, Timeout_Ms, Artifact_Wait_Ms, out Job): Boolean` — 点提示，`Points = 'x1,y1,x2,y2,...'` 像素坐标。
- `Segment_Box(Box, Image_Bytes, Timeout_Ms, Artifact_Wait_Ms, out Job): Boolean` — 框提示，`Box = 'x1,y1,x2,y2'` 像素坐标。
- `Segment_Rich(Prompt: TSam3_Rich_Prompt, Image_Bytes, Timeout_Ms, Artifact_Wait_Ms, out Job): Boolean` — 文本 + 点 + 框 + 负样本 + 阈值 + top-k + 语义图 + 会话复用，统一入口。
- 属性：`State`、`Last_Error`、`Endpoint`、`App_Name`。
- 产物归集：服务的 PNG 经 UID 通知异步到达，客户端按 `Task_ID` 收集到 `Job.Artifacts`；`Artifact_Wait_Ms` 是等待通知到位的最长时间。

### 低层辅助（同一单元）

- `Sam3_Build_Text_Request(Task_ID, Prompt_UTF8, Image_Bytes)`、`Sam3_Build_Seg_Request(Task_ID, Mode, Coords, Image_Bytes)`、`Sam3_Build_Rich_Request(Task_ID, Prompt_UTF8, Points_XY, Point_Labels, Boxes_CXCYWH, Box_Labels, Threshold, Max_Keep, Flags, Session_Mode, Session_ID, Image_Bytes)` — 原始 payload 构造器，可用于手工回放。
- `Sam3_Default_Rich_Prompt` — 中立默认值（自动阈值、保留全部、掩膜 + 叠加图、语义图关）。
- `Sam3_New_Task_ID` — 进程启动滴答 + 计数器，保证同毫秒内唯一。
- `Sam3_Parse_Response(Json_Text, var Job)` — 把一份响应 JSON 解析进 `TSam3_Job`。
- `Sam3_Boot_Hook` — 由 `Z.Sam3.Runtime` 在单元初始化时安装（指向 `Sam3_Boot`）；存在时，客户端第一次未连接就被调用时执行一次连接 + 探测。它只连不拉服务，拉起逻辑在演示公共单元的 `Sam3BootOrLaunch`（Lazarus `Sam3Port.Kit` / Delphi `Z.Sam3.FMX`）。

## 4. `Z.Sam3.Runtime`

- `Sam3_Exe_Dir`（exe 所在目录，所有资源的唯一根）、`Sam3_Service_Exe_Path`（`<exe 目录>\sam3_service.exe`）、`Sam3_Service_Files_Present(out Missing)`（检查运行所需文件是否就位并把缺项写入 Missing）。
- `Sam3_Endpoint` — 读取 `SAM3_ENDPOINT`，否则 `ipc:sam3_svc`。`Sam3_Endpoint_Is_Local(Endpoint)` 判定是否本机端点。
- `Sam3_Service_Find(out Pid: Cardinal, out Exe_Path: string)` / `Sam3_Service_Process_Running` — 进程表探测；按镜像名以 `sam3_service` 开头匹配，因此也认 `sam3_service_cuda.exe` 这类变体构建。
- `Sam3_Launch_Service(Endpoint, out Info: TSam3_Service_Launch, Log_File_= '')` — 用 `CreateProcessW` 创建 `sam3_service.exe`（传入 `Log_File_` 时把服务 stdout/stderr 重定向到该文件，可见加载器 `ready: app=` 横幅），立即返回、不等待模型加载；`TSam3_Service_Launch = record Ok; Error_; Started_By_Us; Pid end`。
- `Sam3_Boot(Client, Endpoint, out Error_): Boolean` — 单次连接 + 在 `Sam3_Probe_Timeout_Ms`（15 s）内轮询 `sam3_info` 直到 `"ok":true`；不负责创建服务进程，连不上时返回带手动启动命令的错误文本（`TSam3_Client` 可先 `Create` 再 `Sam3_Boot`）。需要“没服务就拉起”的调用方请用演示公共单元封装的 `Sam3BootOrLaunch`。
- 异步版：`Sam3_Boot_Async`、`Sam3_Boot_Async_Done(out Error_)`、`Sam3_Boot_Async_Ok`、`Sam3_Boot_Async_Running`、`Sam3_Boot_Async_Release` — 在后台线程探测，供 UI 不卡顿。
- `Sam3_Probe_Timeout_Ms`、`Sam3_Shutdown`。

## 5. `Z.Sam3.Raster`

- `TSam3_Compose_Options`：`Mask_Alpha`（0..255）、`Draw_Boxes`、`Box_Thickness`、`Dim_Outside`、`Morph: TSam3_Morph_Options`；默认 `C_Sam3_Default_Compose`（Alpha 110，画框）。
- `Sam3_RGBA(r,g,b,a=255)`（AARRGGBB）、`Sam3_Det_Color(Index)`（按索引取稳定配色）。
- `Sam3_Raster_From_Bytes(Data, out Error_)` / `Sam3_Raster_From_File(FileName, out Error_)` — 解码 PNG/JPEG 等为 `TMRaster`。
- `Sam3_Blend_Mask(Dst, Mask, Color, Alpha)` — 二值掩膜按 alpha 叠到 Dst（尺寸不同自动缩放）。
- `Sam3_Draw_Box(Dst, X1,Y1,X2,Y2, Color, Thickness=2)`。
- `Sam3_Compose_Preview(Base, Job, Options): TMRaster` — 原图 + 全部检测掩膜 + 全部框，返回新光栅（调用方拥有）。

## 6. `Z.Sam3.Morph`

- `TSam3_Morph_Options`：`Enabled`、`Threshold`（0..255）、`Median_Passes`（3×3 中值，0..4）、`Gaussian_Sigma`、`Kernel`（奇数 3..15）、`Open_Iter`、`Close_Iter`、`Min_Island_Area`、`Fill_Holes`、`Max_Hole_Area`、`Smooth_Contour`。预置：`C_Sam3_Morph_Off`、`C_Sam3_Morph_Clean`（完整链）。
- `Sam3_Morph_Active(Opt)`、`Sam3_Morph_Summary(Opt)`（"off" / "denoise+morph+smooth" 之类的短说明）。
- `Sam3_Morph_Apply(Mask, Opt): TMRaster`（及带 `out Timing: TSam3_Morph_Timing` 的重载）— 返回新掩膜，不改输入。
- `Sam3_Morph_Smooth_Graph(G, Reduce_Epsilon=0.75)` — 原地平滑多边形的外轮廓与洞并做 Ramer-Douglas-Peucker 简化。
- `TSam3_Morph_Timing`：`Median_Ms`、`Blur_Ms`、`Morph_Ms`、`Fill_Ms`、`Prune_Ms`、`Total_Ms`。

## 7. `Z.Sam3.Post`

- `TSam3_Post_Rules`：`Min_Area`、`Max_Area`、`Min_Fill`、`Max_Count`；预置 `C_Sam3_Post_Rules_Any`、`C_Sam3_Post_Rules_Object`（面积 ≥ 64 px、填充率 ≥ 0.1）。
- `TSam3_Blob`：`Area`、`X1..Y2`、`Cx,Cy`、`Boundary`、`Fill`、`Verdict`（`bv_Pass` / `bv_Too_Small` / `bv_Too_Large` / `bv_Too_Thin`）。
- `Sam3_Post_Run(Source, Opt, Rules): TSam3_Post_Result` — 清理 → 连通域测量 → 规则判定；不抛异常。结果含 `Mask`、`Blobs`、`Dropped`、`Pass`、`Notes`、`Timing`。用 `Sam3_Post_Dispose(var R)` 释放。
- `Sam3_Post_Report(R)`（多行报告）、`Sam3_Post_Verdict_Text(V)`、`Sam3_Post_Draw(Dst, R, Tint)`。
- 规则文本：`Sam3_Post_Rules_Parse(S, var Rules)` 支持 `any` / `object` 预置与 `minarea:64,minfill:0.1,max:3` 这种键值写法；`Sam3_Post_Rules_Summary` / `Sam3_Post_Rules_Short` 输出可读摘要。

## 8. `Z.Sam3.Geometry`

- `C_Sam3_Mask_Gray = 128` — 掩膜 PNG 为 8 位灰度，红通道给出覆盖度。
- `TSam3_Geo_Stats`：`Valid`、`Mask_Px`、`Pool_Px`、`Poly_Area`、`Perimeter`、`Holes`、`Vertices`、`Centroid`、`Bounds`、`Hull_Area`、`Solidity`、`Compactness`、`Rect_Fill`。坐标一律在图像像素空间（原点 = 掩膜左上角）。
- `TSam3_Geo_GraphArray = array of T2DPolygonGraph` — 一个连通区域一个图（一个外环 + 其洞；洞里再套岛则另起一图）。
- `Sam3_Binary_From_Mask(Mask, Gray_Threshold=128)` — 转成形态学引擎用的二值化对象。
- `Sam3_Geometry_From_Mask(Mask, Reduction, Noise_Px, out Graph, out Stats)` — 掩膜 → 二值 → 分割 → 最大池 → 多边形图 + 度量；调用方负责 `DisposeObject(Graph)`。
- `Sam3_Geometry_From_Mask_Multi(Mask, Reduction, Noise_Px, out Graphs, out Stats)` — 保留每个达到 `Noise_Px` 的区域（按面积降序），统计量为聚合值；用 `Sam3_Geo_GraphArray_Free` 释放。
- `Sam3_Geo_Stats_Of(const Graph, Mask_Px, var Stats)` / `Sam3_Geo_Stats_Of_Multi(const Graphs, Mask_Px, var Stats)` — 对已有图重新度量（`Mask_Px < 0` 表示未知、保留原值）。
- `Sam3_Geo_Prune_Small_Holes(Graph, Min_Area): Integer` — 丢掉面积小于阈值的洞，返回去掉的数量。
- `Sam3_Geo_Draw(Engine, Graph, Src, Dst, Line_Color, Hole_Color, Line_Width)` — 经 Z 绘制引擎画出轮廓（`Src` 为图像矩形，`Dst` 为目标矩形）。
- `Sam3_Geo_To_Json(Graph, Stats, Max_Points=0): string` — 图与度量序列化为 JSON（`Max_Points` 限制输出顶点数，0 不限）。
- `Sam3_Geo_Render(Graph, Width, Height, Back, Fill, Edge): TMRaster` / `Sam3_Geo_Render_Multi(Graphs, Width, Height, Back, Fill, Edge): TMRaster` — 把多边形栅格化回与掩膜同尺寸的图像，用于和掩膜对比 IoU。

## 9. 线程与错误约定

- `TSam3_Client` 内部用临界区保护通知槽与通道，`Segment_*` 为阻塞调用；演示把耗时调用放在主线程并保持窗口消息泵，或自行放入工作线程。
- 所有 `Segment_*` 返回 Boolean 并把细节写入 `Job`；失败时 `Job.Error_` 为服务端原话或客户端错误描述。
- `Z.Sam3.Morph` / `Post` / `Geometry` / `Raster` 全部为纯像素/几何运算，不访问服务，也不依赖 FMX/LCL。