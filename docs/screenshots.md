# 截图索引与脱敏说明

仓库共有 59 张演示窗口截图，全部位于 `demos/screenshots/`，并在根目录 `README.md` 与 `README_en.md` 的文末图库中逐张嵌入一次。

## 目录构成

- `demos/screenshots/lazarus/` — 31 张，`_310` ~ `_340` 各 1 张，文件名 `<演示名>_screen.jpg`。
- `demos/screenshots/delphi/` — 28 张，`_310` ~ `_316`、`_319` ~ `_339` 各 1 张，同样命名。
- 缺失说明：`_340_Sam3_Geo_Islands` 只有 Lazarus 版，因此没有 Delphi 截图；`_317_Sam3_Rich_Presence`、`_318_Sam3_Rich_Geometry` 的 Delphi 截图在原套件里不存在，仓库也不补造。

## 生成与脱敏

- 每张图都是演示程序在无人值守 `--auto` 模式下自己抓取的窗口截图（原始 PNG），不是重新绘制的示意图。
- 进入仓库前统一转换为 JPG（质量 50）。截图底部是演示内置的运行日志，日志中原本打印了运行机器上的绝对路径与共享盘路径。
- 对 59 张 PNG 逐张做 OCR，定位日志区里的盘符路径文字并打码遮蔽，再转成 JPG；转完复检 0 条残留。画面中的模型参数、耗时、实例数、几何度量等业务信息不做修改。
- 截图仅用于展示界面布局与输出结果，数值来自原套件机器；本仓库验证机上的实跑结果见 `docs/verification.md`。

## 与演示清单的对应

- 每张图的说明文字与 `demos/README.md` 的 31 题清单一一对应：图库中的一行说明包含题号、演示名与该题产物。
- Delphi 与 Lazarus 同名截图展示的是同一题目在两套 UI 框架下的窗口；Lazarus 版窗口由 LCL 控件组成，图像画布为 OpenGL 读回；Delphi 版为 FMX 窗体，由 GDI `PrintWindow` 抓取。

## 文件清单

- Lazarus（31）：`_310_Sam3_Text_Segment`、`_311_Sam3_Point_Prompt`、`_312_Sam3_Prompt_Sweep`、`_313_Sam3_Service_Monitor`、`_314_Sam3_Mask_Geometry`、`_315_Sam3_Geometry_Sweep`、`_316_Sam3_Geometry_Roi`、`_317_Sam3_Rich_Presence`、`_318_Sam3_Rich_Geometry`、`_319_Sam3_Morph_Compare`、`_320_Sam3_Session_Bench`、`_321_Sam3_Export_Pack`、`_322_Sam3_Threshold_Sweep`、`_323_Sam3_Semantic_Map`、`_324_Sam3_Geometry_SVG`、`_325_Sam3_Instance_Crops`、`_326_Sam3_HTML_Report`、`_327_Sam3_Mask_Intersect`、`_328_Sam3_Semantic_vs_Mask`、`_329_Sam3_Batch_Prompts`、`_330_Sam3_Api_Smoke`、`_331_Sam3_Geometry_Simplify`、`_332_Sam3_Mask_Union`、`_333_Sam3_Geo_SVG_Light`、`_334_Sam3_Overlay_Tint`、`_335_Sam3_Mask_Morph`、`_336_Sam3_Dataset_Labels`、`_337_Sam3_Multi_Labels`、`_338_Sam3_Cutout_Pack`、`_339_Sam3_Label_Review`、`_340_Sam3_Geo_Islands`。
- Delphi（28）：同上编号中除去 `_317`、`_318`、`_340`。