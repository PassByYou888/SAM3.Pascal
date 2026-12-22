# Z.Sam3.* client library API

The six units under `src/`:

- `Z.Sam3.API` — protocol and client (`TSam3_Client`); no UI and no raster dependency, safe to call from a worker thread.
- `Z.Sam3.Runtime` — probing, starting, waiting for and shutting down the service process.
- `Z.Sam3.Raster` — turns returned PNG artifacts and the source photo into `TMRaster`, blends masks, draws boxes, composes previews.
- `Z.Sam3.Morph` — mask clean-up chain (denoise, smooth, open/close, fill holes, drop islands, contour smoothing).
- `Z.Sam3.Post` — connected-component statistics, rule verdicts and reports on the cleaned mask.
- `Z.Sam3.Geometry` — mask to Z polygon graph (`T2DPolygonGraph`), measurements, JSON, drawing and rasterisation.

Every unit builds with both FPC (Lazarus) and Delphi (`{$DEFINE FPC_DELPHI_MODE}` + `{$I Z.Define.inc}`, no third-party dependency; JSON goes through `Z.Json`).

## 1. Wire contract (`Z.Sam3.API` constants)

- Request magic numbers (little endian): `C_Sam3_Magic_Text = $53414754` ('SAGT'), `C_Sam3_Magic_Seg = $53414753` ('SAGS'), `C_Sam3_Magic_Rich = $53414752` ('SAGR'), notification `C_Sam3_Magic_Notify = $53414E50` ('SANP').
- LingoFuse names: application `sam3_api`; APIs `sam3_info`, `sam3_text_segment`, `sam3_segment`, `sam3_rich`; default notify callback `sam3_notify_from_service`.
- Prompt modes: `C_Sam3_Mode_Point = 0`, `C_Sam3_Mode_Box = 1`.
- Rich prompt flags: `C_Sam3_Rich_Want_Masks = $1`, `Want_Semantic = $2`, `Want_Overlay = $4`, `Want_Det_Png = $8`; `C_Sam3_Rich_Default = Masks or Overlay or Det_Png`. Session modes: `C_Sam3_Session_None = 0`, `Open = 1`, `Close = 2`.
- `C_Sam3_Default_Endpoint = '127.0.0.1:32768'` is the default parameter of `TSam3_Client.Create`; `Z.Sam3.Runtime.Sam3_Endpoint` defaults to `ipc:sam3_svc` and honours `SAM3_ENDPOINT`.

## 2. Records

- `TSam3_Detection` — one instance: `Score`, `Box_XYXY[0..3]` (pixels), `Mask_BBox[0..3]`, `Mask_Area`, `Mask_Index`.
- `TSam3_Artifact` — one complete PNG pushed by the service: `Name` (e.g. `overlay.png`, `det_0.mask.png`), `Data: TBytes`.
- `TSam3_Rich_Prompt` — one rich prompt: `Text`, `Points_XY` (normalised x1,y1,x2,y2,...) + `Point_Labels` (1 positive, 0 negative), `Boxes_CXCYWH` (normalised cx,cy,w,h) + `Box_Labels`, `Threshold` (<0 lets the service pick the per-modality default), `Max_Keep` (0 keeps all), `Want_Semantic` / `Want_Detection_Masks` / `Want_Overlay` / `Want_Det_Png`, `Session_Mode`, `Session_ID` (0 = service allocates).
- `TSam3_Job` — everything one call produced: `Ok`, `Task_ID`, `Width`, `Height`, `Error_`, `Detections: TSam3_Detections`, `Artifacts: TSam3_Artifacts`; rich-only: `Presence` (0..1 probability that the concept is in the image at all, already folded into `Score`), `Threshold`, `Max_Keep`, `Session_ID`, `Cached`, `Encode_MS`, `Infer_MS`, `Semantic_W`, `Semantic_H`, `Notify_Attempted`. Methods: `Find_Artifact(Name_)`, `Find_Detection_Mask(Index)` (`det_<n>.mask.png`), `Find_Semantic`.
- `TSam3_Client_State` — `scs_Idle`, `scs_Preparing`, `scs_Ready`, `scs_Closed`.

## 3. `TSam3_Client`

- `Create(Endpoint_ = C_Sam3_Default_Endpoint; App_Name = 'sam3_client'; Notify_Api = C_Sam3_Default_Notify_Api)` / `Destroy`.
- `Start(out Error_: string): Boolean` — prepares the LingoFuse runtime, opens the client tunnel and binds the local notify app; once per process. `Stop` closes it.
- `Query_Info(out Json: string): Boolean` — cheap status probe returning the raw service JSON (model path, busy flag, last inference time ...).
- `Segment_Text(Prompt, Image_Bytes, Timeout_Ms, Artifact_Wait_Ms, out Job): Boolean` — text prompt (CLIP BPE English vocabulary, e.g. `person`, `red car`).
- `Segment_Point(Points, Image_Bytes, Timeout_Ms, Artifact_Wait_Ms, out Job): Boolean` — `Points = 'x1,y1,x2,y2,...'` in pixels.
- `Segment_Box(Box, Image_Bytes, Timeout_Ms, Artifact_Wait_Ms, out Job): Boolean` — `Box = 'x1,y1,x2,y2'` in pixels.
- `Segment_Rich(Prompt: TSam3_Rich_Prompt, Image_Bytes, Timeout_Ms, Artifact_Wait_Ms, out Job): Boolean` — text + points + boxes + negatives + threshold + top-k + semantic map + session reuse, the unified entry.
- Properties: `State`, `Last_Error`, `Endpoint`, `App_Name`.
- Artifact collection: PNGs arrive asynchronously over the UID notification and are gathered per `Task_ID` into `Job.Artifacts`; `Artifact_Wait_Ms` bounds the wait.

### Low-level helpers (same unit)

- `Sam3_Build_Text_Request(Task_ID, Prompt_UTF8, Image_Bytes)`, `Sam3_Build_Seg_Request(Task_ID, Mode, Coords, Image_Bytes)`, `Sam3_Build_Rich_Request(Task_ID, Prompt_UTF8, Points_XY, Point_Labels, Boxes_CXCYWH, Box_Labels, Threshold, Max_Keep, Flags, Session_Mode, Session_ID, Image_Bytes)` — raw payload builders for manual replay.
- `Sam3_Default_Rich_Prompt` — neutral defaults (auto threshold, keep all, masks + overlay, semantic map off).
- `Sam3_New_Task_ID` — process start tick plus a counter, unique even within one millisecond.
- `Sam3_Parse_Response(Json_Text, var Job)` — parse one response JSON into `TSam3_Job`.
- `Sam3_Boot_Hook` — installed by `Z.Sam3.Runtime` at unit initialisation (points to `Sam3_Boot`); when present, the first call of a not-yet-connected client performs one connect + probe. It only connects and never spawns the service; the spawn logic lives in the demo Common units' `Sam3BootOrLaunch` (Lazarus `Sam3Port.Kit` / Delphi `Z.Sam3.FMX`).

## 4. `Z.Sam3.Runtime`

- `Sam3_Exe_Dir` (the single root for assets), `Sam3_Service_Exe_Path` (`<exe dir>\sam3_service.exe`), `Sam3_Service_Files_Present(out Missing)` (reports missing runtime files).
- `Sam3_Endpoint` — `SAM3_ENDPOINT` or `ipc:sam3_svc`; `Sam3_Endpoint_Is_Local(Endpoint)`.
- `Sam3_Service_Find(out Pid: Cardinal, out Exe_Path: string)` / `Sam3_Service_Process_Running` — process-table probe; matches image names starting with `sam3_service`, so variant builds such as `sam3_service_cuda.exe` are recognised.
- `Sam3_Launch_Service(Endpoint, out Info: TSam3_Service_Launch, Log_File_ = '')` — spawns `sam3_service.exe` with `CreateProcessW` (stdout/stderr redirected to `Log_File_` when given, where the loader's `ready: app=` banner appears) and returns immediately without waiting for the model to load; `TSam3_Service_Launch = record Ok; Error_; Started_By_Us; Pid end`.
- `Sam3_Boot(Client, Endpoint, out Error_): Boolean` — one connect attempt followed by polling `sam3_info` until `"ok":true` within `Sam3_Probe_Timeout_Ms` (15 s). It does not spawn the service process; when nothing answers the error text includes the manual start command. Callers that want spawn-on-demand use the demo Common helper `Sam3BootOrLaunch`.
- Async family: `Sam3_Boot_Async`, `Sam3_Boot_Async_Done(out Error_)`, `Sam3_Boot_Async_Ok`, `Sam3_Boot_Async_Running`, `Sam3_Boot_Async_Release`.
- `Sam3_Probe_Timeout_Ms`, `Sam3_Shutdown`.

## 5. `Z.Sam3.Raster`

- `TSam3_Compose_Options`: `Mask_Alpha` (0..255), `Draw_Boxes`, `Box_Thickness`, `Dim_Outside`, `Morph: TSam3_Morph_Options`; default `C_Sam3_Default_Compose` (alpha 110, boxes on).
- `Sam3_RGBA(r,g,b,a=255)` (AARRGGBB), `Sam3_Det_Color(Index)` (stable colours per index).
- `Sam3_Raster_From_Bytes(Data, out Error_)` / `Sam3_Raster_From_File(FileName, out Error_)` — decode PNG/JPEG into `TMRaster`.
- `Sam3_Blend_Mask(Dst, Mask, Color, Alpha)` — alpha-blend a binary mask onto Dst (scales when sizes differ).
- `Sam3_Draw_Box(Dst, X1,Y1,X2,Y2, Color, Thickness=2)`.
- `Sam3_Compose_Preview(Base, Job, Options): TMRaster` — source photo + every mask + every box; caller owns the result.

## 6. `Z.Sam3.Morph`

- `TSam3_Morph_Options`: `Enabled`, `Threshold` (0..255), `Median_Passes` (3x3 median, 0..4), `Gaussian_Sigma`, `Kernel` (odd 3..15), `Open_Iter`, `Close_Iter`, `Min_Island_Area`, `Fill_Holes`, `Max_Hole_Area`, `Smooth_Contour`. Presets: `C_Sam3_Morph_Off`, `C_Sam3_Morph_Clean` (full chain).
- `Sam3_Morph_Active(Opt)`, `Sam3_Morph_Summary(Opt)` (short caption such as "off" or "denoise+morph+smooth").
- `Sam3_Morph_Apply(Mask, Opt): TMRaster` (overload with `out Timing: TSam3_Morph_Timing`) — returns a new mask, input untouched.
- `Sam3_Morph_Smooth_Graph(G, Reduce_Epsilon=0.75)` — smooths outer contour and holes in place, then Ramer-Douglas-Peucker.
- `TSam3_Morph_Timing`: `Median_Ms`, `Blur_Ms`, `Morph_Ms`, `Fill_Ms`, `Prune_Ms`, `Total_Ms`.

## 7. `Z.Sam3.Post`

- `TSam3_Post_Rules`: `Min_Area`, `Max_Area`, `Min_Fill`, `Max_Count`; presets `C_Sam3_Post_Rules_Any`, `C_Sam3_Post_Rules_Object` (area >= 64 px, fill >= 0.1).
- `TSam3_Blob`: `Area`, `X1..Y2`, `Cx,Cy`, `Boundary`, `Fill`, `Verdict` (`bv_Pass` / `bv_Too_Small` / `bv_Too_Large` / `bv_Too_Thin`).
- `Sam3_Post_Run(Source, Opt, Rules): TSam3_Post_Result` — clean, measure components, apply rules; never raises. Result carries `Mask`, `Blobs`, `Dropped`, `Pass`, `Notes`, `Timing`; dispose with `Sam3_Post_Dispose(var R)`.
- `Sam3_Post_Report(R)`, `Sam3_Post_Verdict_Text(V)`, `Sam3_Post_Draw(Dst, R, Tint)`.
- Rules as text: `Sam3_Post_Rules_Parse(S, var Rules)` accepts presets `any` / `object` and key-value strings such as `minarea:64,minfill:0.1,max:3`; `Sam3_Post_Rules_Summary` / `Sam3_Post_Rules_Short` produce readable summaries.

## 8. `Z.Sam3.Geometry`

- `C_Sam3_Mask_Gray = 128` — mask PNGs are 8-bit grayscale; the red channel carries coverage.
- `TSam3_Geo_Stats`: `Valid`, `Mask_Px`, `Pool_Px`, `Poly_Area`, `Perimeter`, `Holes`, `Vertices`, `Centroid`, `Bounds`, `Hull_Area`, `Solidity`, `Compactness`, `Rect_Fill`. Coordinates stay in image pixel space (origin = mask top-left).
- `TSam3_Geo_GraphArray = array of T2DPolygonGraph` — one graph per connected region (one outer ring plus its holes; an island inside a hole is another graph).
- `Sam3_Binary_From_Mask(Mask, Gray_Threshold=128)` — binarise for the morphology engine.
- `Sam3_Geometry_From_Mask(Mask, Reduction, Noise_Px, out Graph, out Stats)` — mask to binary to segmentation to biggest pool to polygon graph plus measurements; caller disposes `Graph`.
- `Sam3_Geometry_From_Mask_Multi(Mask, Reduction, Noise_Px, out Graphs, out Stats)` — keeps every region reaching `Noise_Px` (largest first); aggregate statistics; free with `Sam3_Geo_GraphArray_Free`.
- `Sam3_Geo_Stats_Of(const Graph, Mask_Px, var Stats)` / `Sam3_Geo_Stats_Of_Multi(const Graphs, Mask_Px, var Stats)` — re-measure existing graphs (`Mask_Px < 0` keeps the known count).
- `Sam3_Geo_Prune_Small_Holes(Graph, Min_Area): Integer` — drops holes below the area threshold, returns how many were removed.
- `Sam3_Geo_Draw(Engine, Graph, Src, Dst, Line_Color, Hole_Color, Line_Width)` — outline through the Z draw engine.
- `Sam3_Geo_To_Json(Graph, Stats, Max_Points=0): string` — graph and measurements as JSON (`Max_Points` caps emitted vertices, 0 = no cap).
- `Sam3_Geo_Render(Graph, Width, Height, Back, Fill, Edge): TMRaster` / `Sam3_Geo_Render_Multi(Graphs, Width, Height, Back, Fill, Edge): TMRaster` — rasterise polygons back to a mask-sized image for IoU comparison against the mask.

## 9. Threading and error conventions

- `TSam3_Client` guards its notification slots and tunnel with a critical section; `Segment_*` are blocking calls. Demos run them on the main thread while pumping window messages, or you can move them to a worker thread.
- Every `Segment_*` returns Boolean and fills `Job`; on failure `Job.Error_` holds the server's own message or the client error text.
- `Z.Sam3.Morph` / `Post` / `Geometry` / `Raster` are pure pixel and geometry code: they never touch the service and do not depend on FMX or LCL.