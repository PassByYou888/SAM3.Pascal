# demos — 两套演示套件总览

本目录是 SAM3.Pascal 客户端库（`../src/Z.Sam3.*`）的可运行示例，同一份题目用两套 UI 框架各写了一遍：

- `lazarus/` — 31 个 Lazarus / FPC（LCL）工程，编号 `_310` ~ `_340`，共 31 台（含 `_340_Sam3_Geo_Islands`）。
- `delphi/` — 30 个 Delphi（FMX）工程，编号 `_310` ~ `_339`，**不含 `_340`**（该题只移植了 Lazarus 版）。
- `screenshots/` — 演示窗口截图 59 张：`lazarus/` 31 张、`delphi/` 28 张（Delphi 的 `_317`、`_318`、`_340` 三台无截图）。
- `runtime/` — 运行所需的 5 个 DLL 与复制脚本，模型与 `sam3_service.exe` 的部署方式见 `runtime/README.md`。

## 两套套件的共同约定

- 每个工程一个目录，命名 `_3xx_Sam3_题目名`；Lazarus 每目录 4 个文件（`.lpi` / `.lpr` / `*Form.pas` / `*Form.lfm`），Delphi 每目录 5 个文件（`.dproj` / `.dpr` / `*_Frm.pas` / `*_Frm.fmx` / `.res`）。
- 工程文件已写入**仓库相对搜索路径**：`.lpi` 的 `OtherUnitFiles="..\Common;..\..\..\src;..\..\..\dep"`，`.dproj` 的 `DCC_UnitSearchPath` 同序；不依赖任何全局库路径。Lazarus 输出到 `lazarus/binary/<demo>.exe`，中间文件到 `lazarus/Temp/dcu/<demo>/`；Delphi 输出到 `delphi/binary/<demo>.exe`（Release/Win64）。
- 每个窗口首行写明用途，第二行写明点击路径；正文不小于 12pt。
- 每个演示都支持 `--auto`（无人值守跑完、写出产物、关闭）与 `--auto=<提示词>`（覆盖默认提示词）。`_310`~`_319` 还接受 `--morph=denoise,morph,prune,smooth`、`--noboot`、`--no-shot`。
- 演示自己探测服务端点（默认 `ipc:sam3_svc`，可用环境变量 `SAM3_ENDPOINT` 覆盖）；没有服务时拉起同目录的 `binary\sam3_service.exe`，等待就绪并记录耗时；已有服务则直接复用（`_313`、`_320` 专门演示这一点）。
- 产物与已编译 exe 同目录，命名 `<exe 基名>_<用途>.<扩展>`：输入图 `_data.jpg`、结果 `_result.json`、掩膜/渲染图 `_out.png` 等、运行日志 `_run.log`、截图 `_screen.png`。

## 演示清单（31 题）

- **`_310_Sam3_Text_Segment`** — 文本提示出掩膜，参考实现；产物 `_result.json`、掩膜 PNG。
- **`_311_Sam3_Point_Prompt`** — 点提示与框提示代替文本；产物 `_result.json`。
- **`_312_Sam3_Prompt_Sweep`** — 同一张图、三个提示词、三张预览；产物 `_sheet.png`。
- **`_313_Sam3_Service_Monitor`** — 轮询 `sam3_info`，用 Z.DrawEngine 画服务状态；产物 `_run.log`。
- **`_314_Sam3_Mask_Geometry`** — 掩膜转 Z 多边形图，九种度量；产物 `_result.json`。
- **`_315_Sam3_Geometry_Sweep`** — 同一掩膜流，三种容差；产物 `_result.json`。
- **`_316_Sam3_Geometry_Roi`** — 几何结果驱动下一步（ROI 裁剪而非掩膜）；产物 `_roi.png`。
- **`_317_Sam3_Rich_Presence`** — rich 提示：presence、语义图、top-k 实例；产物 `_result.json`。
- **`_318_Sam3_Rich_Geometry`** — rich 提示的几何组合与会话复用；产物 `_result.json`。
- **`_319_Sam3_Morph_Compare`** — 清理链五档并排，逐档 IoU；产物 `_compare.png`。
- **`_320_Sam3_Session_Bench`** — 会话复用基准；产物 `_bench.csv`。
- **`_321_Sam3_Export_Pack`** — 一次推理一整套交付包；产物 `_321_pack\`。
- **`_322_Sam3_Threshold_Sweep`** — 置信阈值扫描，五次推理；产物 `_sweep.csv`。
- **`_323_Sam3_Semantic_Map`** — 粗语义图与精确掩膜对比；产物 `_map.png`。
- **`_324_Sam3_Geometry_SVG`** — 掩膜转矢量 SVG，全区域含洞；产物 `_outline.svg`。
- **`_325_Sam3_Instance_Crops`** — 一次推理，一文件夹实例裁剪；产物 `_325_crops\`。
- **`_326_Sam3_HTML_Report`** — 一次分割生成自包含 HTML 报告；产物 `_326_report\`。
- **`_327_Sam3_Mask_Intersect`** — 两个概念两张掩膜，集合图；产物 `_set.png`。
- **`_328_Sam3_Semantic_vs_Mask`** — 粗语义图 vs 精确掩膜；产物 `_result.json`。
- **`_329_Sam3_Batch_Prompts`** — 提示词列表进、带标签批量出；产物 `_329_batch\`。
- **`_330_Sam3_Api_Smoke`** — 整条链路部署自检；产物 `_result.json`。
- **`_331_Sam3_Geometry_Simplify`** — 单掩膜多边形简化阶梯；产物 `_ladder.png`。
- **`_332_Sam3_Mask_Union`** — 同一提示的全部实例合并为并集掩膜；产物 `_union.png`。
- **`_333_Sam3_Geo_SVG_Light`** — 轻量 SVG 导出并与掩膜对照度量；产物 `_result.json`。
- **`_334_Sam3_Overlay_Tint`** — 四档透明度掩膜叠加；产物 `_tint.png`。
- **`_335_Sam3_Mask_Morph`** — 二值形态学 erode / dilate / open / close 带 IoU；产物 `_result.json`。
- **`_336_Sam3_Dataset_Labels`** — 掩膜转训练标签并回读；产物 `_check.png`。
- **`_337_Sam3_Multi_Labels`** — 点提示多目标，逐个出 COCO / YOLO 标签；产物 `_coco_multi.json`。
- **`_338_Sam3_Cutout_Pack`** — 抠图：RGBA 抠图、绿幕、白底；产物 `_sheet.png`。
- **`_339_Sam3_Label_Review`** — YOLO / COCO 标签文件回读审计；产物 `_review.png`。
- **`_340_Sam3_Geo_Islands`** — 合成环 + 洞中岛 + 方块，逐区域度量；产物 `_render.png`（仅 Lazarus）。

## 截图索引

- `screenshots/lazarus/`：`_310` ~ `_340` 各 1 张，文件名 `<演示名>_screen.jpg`。
- `screenshots/delphi/`：`_310` ~ `_316`、`_319` ~ `_339` 各 1 张，同样命名；`_317`、`_318`、`_340` 无 Delphi 截图。
- 图片由演示自带的截屏转换为 JPG（质量 50）；画面内日志区的绝对/共享路径文字已统一打码遮蔽后才进入仓库。

## 已知限制

- Delphi 套件不含 `_340`（该题只有 Lazarus 版），且 `_317`、`_318` 两台没有 Delphi 截图。
- 两套套件 31/31（Lazarus）与 30/30（Delphi）均完成全量 Release 编译；并在部署了 `sam3_service.exe` 与 F16 模型的目录里实跑 `_330_Sam3_Api_Smoke.exe --auto`，两套各 6/6 PASS（见 `docs/verification.md`）。其余 29 题只做了编译验证与截图，未逐台实跑。
- 文本提示词使用 CLIP BPE 英文词表，中文提示词不在支持范围。
- 详细构建与运行见 `lazarus/README.md`、`delphi/README.md`、`runtime/README.md`。