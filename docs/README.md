# docs — 文档索引

- [`architecture.md`](architecture.md) — 系统架构：C++ 引擎 / `sam3_service.exe` / LingoFuse IPC / Pascal 客户端 / 演示套件之间的关系与数据流（含 Mermaid 图）。
- [`build-cpp.md`](build-cpp.md) — 构建 C++ 引擎与 `sam3_service.exe`，模型下载与部署布局，环境变量与依赖说明。
- [`build-pascal.md`](build-pascal.md) — Pascal 侧的依赖闭包、Lazarus 与 Delphi 的构建步骤、运行时文件部署、演示的 `--auto` 运行方式。
- [`api.md`](api.md) — `Z.Sam3.*` 客户端库 API：传输协议常量、请求/响应记录、`TSam3_Client` 方法、几何/形态学/后处理/光栅辅助单元。
- [`module-map.md`](module-map.md) — 单元地图：`src/` 6 个单元、`dep/` 320 个依赖文件的分族清单、演示 `Common` 单元、`cpp/` 目录结构。
- [`verification.md`](verification.md) — 构建验证记录：闭包导出、门禁检查、31/31 Lazarus 构建、30/30 Delphi 构建、实跑冒烟测试与截图脱敏记录。
- [`screenshots.md`](screenshots.md) — 59 张截图的索引与脱敏说明。

英文版：每个文件都有同名的 `*_en.md` 版本。C++ 引擎自带文档：`cpp/README.md`（英文，含构建与 Python 绑定）、`cpp/MODELS.md`（中文，模型清单与下载）、`cpp/SAM3CPP_知识库.md`（中文，实现细节与排查）、`cpp/SAM3CPP_CAPABILITY_REPORT.md`（能力与实测报告）、`cpp/sam3_service_lf/README.md`（英文，服务说明）。