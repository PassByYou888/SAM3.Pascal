# 构建 C++ 引擎与 sam3_service

`cpp/` 是上游 `ropoctl/sam3cpp`（Apache-2.0）的派生整理树：C++17 + CMake，推理后端基于 ggml（CPU / CUDA / Vulkan / Metal）。仓库只含源码，不含编译产物和权重。

## 环境要求

- Windows x64（仓库自带的 `*.ps1` 构建脚本面向 Windows，需要 PowerShell 7 / `pwsh`）。
- Visual Studio 2022（MSVC，Desktop development with C++ 工作负载）与 CMake（随 VS 安装即可）。
- zlib：`find_package(ZLIB REQUIRED)`，用 vcpkg（默认找 `vcpkg` 目录下的 `x64-windows` 三元组）或通过 `-ZlibRoot` / 环境变量 `ZLIB_ROOT` 指向任意 x64 zlib 前缀（含 `include\zlib.h` 与 `lib\zlib.lib` 或 `lib\zlibstatic.lib`）；也可用 `cpp\zlib_static\build_zlib.bat <zlib源码目录>` 自行编一份静态 zlib。
- 可选 CUDA Toolkit（用 `build_cuda.ps1` / `build_service.ps1 -Cuda` 时）。
- 其他平台（Linux / macOS）沿用上游 CMake 路径（`cmake -S . -B build && cmake --build build -j`），本仓库未提供在这两个平台上的验证记录。

## 脚本方式（推荐）

以下命令都在 `cpp\` 目录执行，路径全部相对于脚本自身，整棵树可拷到任意位置。

```powershell
# CPU 构建（Release），产物在 build-cpu\Release\*.exe
pwsh .\build_cpu.ps1

# CUDA 构建（Release），产物在 build-cuda\Release\*.exe
pwsh .\build_cuda.ps1

# 只构建某一目标 / 清理重建 / 编译后跑冒烟
pwsh .\build_cpu.ps1 -Target sam3_segment
pwsh .\build_cpu.ps1 -Clean
pwsh .\build_cpu.ps1 -SmokeTest
```

- `build_cpu.ps1` / `build_cuda.ps1` 参数：`-ProjectRoot`、`-BuildDir`（默认 `build-cpu` / `build-cuda`）、`-Configuration`（默认 `Release`）、`-VcpkgRoot`、`-Triplet`（默认 `x64-windows`）、`-CudaArchitectures`、`-Target`、`-Jobs`、`-Clean`、`-SmokeTest`、`-NoAutoFix`、`-AllowDebug`。
- `check_env.ps1` 可预检编译器、CMake、vcpkg、CUDA 路径。
- `generate_vs_cpu.ps1` / `generate_vs_cuda.ps1` 生成只含 Release 配置的 Visual Studio 解决方案；`clean.ps1` 清理构建目录。
- 构建默认只生成 Release。多配置生成器（VS）把 `CMAKE_CONFIGURATION_TYPES` 固定为 `Release`；需要 Debug 时显式加 `-AllowDebug`（或 `-DSAM3CPP_ALLOW_DEBUG_CONFIG=ON`）。因此对 VS 构建树直接 `cmake --build build-cpu` 会报 `MSB8013 ... Debug|x64`，这是守卫生效——请像脚本一样带上 `--config Release`：`cmake --build build-cpu --config Release --parallel`。

## 手动 CMake 方式

```powershell
cmake -S . -B build-cpu -A x64
cmake --build build-cpu --config Release --parallel
```

## 构建 IPC 服务 sam3_service.exe

服务源码在 `cpp/sam3_service_lf/`（`src/sam3_service.cpp`、`CMakeLists.txt`、`build_service.ps1`、`README.md`），设计为随 `cpp/` 根 `CMakeLists.txt` 一起构建：

```powershell
cd cpp\sam3_service_lf
pwsh .\build_service.ps1                              # Release / CPU → build-service\Release\sam3_service.exe
pwsh .\build_service.ps1 -Cuda                        # 打开 CUDA 后端
pwsh .\build_service.ps1 -BuildDir ..\build-cpu       # 复用已有构建树
pwsh .\build_service.ps1 -Deploy ..\deploy            # 顺带把 exe 与 zlib 运行库放到 ..\deploy
pwsh .\build_service.ps1 -ZlibRoot ..\deps\zlib       # 指定 zlib 前缀（或设 ZLIB_ROOT）
```

手动等价：

```powershell
cmake -S . -B build -A x64 -DSAM3CPP_BUILD_SERVICE=ON
cmake --build build --config Release --target sam3_service -- /m
```

`-DSAM3CPP_BUILD_SERVICE=OFF` 可整体去掉该目标；非 Windows 主机上自动跳过（服务依赖 winsock 与 `windows.h`）。细节见 `cpp/sam3_service_lf/README.md`（其中也记录了为 `src/gguf_model.cpp` 加的一段 CPU 线程数绑定补丁及其原因）。

## 模型下载与部署

权重不随仓库分发（`.gitignore` 排除 `*.gguf`）。在仓库根执行：

```powershell
python download_models.py                          # 下载 F16 到 cpp\gguf（走 ModelScope 镜像）
python download_models.py --variant all            # f16 + q8_0 + f32 全下
python download_models.py --variant all --check    # 只校验本地文件
python download_models.py --deploy-dir demos\lazarus\binary   # 下载并部署成服务所需的固定文件名
```

等价于在 `cpp\` 下执行 `python scripts\fetch_models.py`（标准库实现，断点续传 + SHA256 校验）。三种精度的文件名、大小、SHA256 与 sidecar 清单见 `cpp/MODELS.md`。镜像：ModelScope `PassByYou888/sam3-gguf`；上游：HuggingFace `rob-laz/sam3-gguf`；原始模型：Meta SAM 3。

`sam3_service.exe` 在同目录按固定名查找运行文件：

```text
sam3_service.exe
sam3_model.gguf                      <- sam3-image-f16.gguf（或 q8_0 / f32）改名
sam3_model.gguf.tensor_map.json      <- 同名 .tensor_map.json（必需，缺了加载失败）
sam3_bpe.txt.gz                      <- cpp\assets\bpe_simple_vocab_16e6.txt.gz 改名
zlib1.dll                            <- 动态链接 zlib 时需要（用 vcpkg 运行时通常已静态/自带）
LingoFuse64.dll / z_ipc_64.dll       <- 若服务与演示同目录，由 demos/runtime 提供
```

`demos\runtime\copy_runtime.ps1 -ServiceExe <sam3_service.exe> -ModelDir ..\..\cpp\gguf -Variant f16` 可一次把 exe 与模型三件套复制到演示目录并改好名。

## 命令行工具与绑定（上游自带）

- `cpp\tools\`：`sam3_segment` 等 C++ 命令行工具及 `export_*_reference.py` / `compare_*_reference.py` 对拍脚本（需 Python 环境安装参考实现）。
- `cpp\bindings\python\`（pybind11 + scikit-build-core）与 `cpp\bindings\rust\`（C ABI）：包本身需 cmake 构建，命令见 `cpp\README.md`。
- `cpp\LF\`：LingoFuse C 运行时与 `sam3_api.hpp` / `sam3-api-service.cpp` 等 IPC 侧源码。

## 说明与边界

- `cpp\third_party\ggml\` 是上游 ggml 的只读副本（保留上游 LICENSE 与注释原文），未随仓库分发其中的 `.md` 上游文档；`cpp\zlib_static\` 只随仓库带 `include\zlib.h`、`zconf.h` 与构建脚本，不含预编译库。
- 本仓库 `cpp/` 的源码在导出前已在 C++ 作者的工作副本中编译调通（CPU 与 CUDA 构建、服务与演示联调）；导出整理阶段只对文档、脚本与路径写法做了脱敏，未重新编译 C++ 引擎。Pascal 侧的全部构建与一次端到端实跑记录见 `docs/verification.md`。