# sam3cpp 知识库

> 本文档由代码阅读整理而成，覆盖 sam3.cpp / sam3cpp 工程的整体架构、模块划分、数据流、模型格式、构建系统、绑定层、CLI 工具与性能优化要点。范围限于本仓库 `cpp/` 目录内的 sam3cpp 自有代码（`include/`、`src/`、`tools/`、`bindings/`、`LF/`、根 `CMakeLists.txt`）；`third_party/ggml` 为内嵌的 ggml 张量库，仅在必要处提及。

---

## 1. 项目概览

**sam3.cpp（sam3cpp）** 是 **SAM 3（Segment Anything Model 3，Meta FAIR）** 的 C++ / ggml 推理引擎。目标平台为 Metal（Apple Silicon，默认启用）、CUDA、Vulkan、CPU。

核心能力：

- 加载 GGUF 格式的 SAM3 权重，在 GPU / CPU 上执行完整推理流水线。
- 支持三种提示（prompt）形式：**文本**（text grounding）、**点**（points）、**框**（box）。
- 输出：检测框（xyxy）、置信度、分割掩码（mask）。
- 提供 **C ABI**、**Python（pybind11）**、**Rust（FFI）** 三套绑定，以及一组逐阶段的 CLI 调试工具。
- 附带 MLX safetensors → GGUF 的权重转换 / 量化脚本。
- `LF/` 目录内还包含一套基于 **LingoFuse** 分布式 RPC 框架的远程推理服务集成。

技术栈：C++17、CMake（≥3.20）、ggml（内嵌于 `third_party/ggml`）、stb_image、zlib、pybind11（可选）、ndarray（Rust 侧）。

---

## 2. 目录结构

```
sam3cpp/
├── CMakeLists.txt                 # 根构建脚本
├── README.md                      # 项目说明
├── LICENSE                        # Apache-2.0
├── include/sam3/                  # 14 个公共头文件（API 接口）
│   ├── c_api.h                    #   C ABI
│   ├── pipeline.h                 #   高层流水线 Sam3ImagePipeline
│   ├── gguf_model.h               #   GGUF 加载 / 张量注册
│   ├── vision_trunk.h             #   ViT 视觉主干
│   ├── vision_neck.h              #   FPN 颈部
│   ├── text_encoder.h             #   CLIP 文本编码器
│   ├── tokenizer.h                #   CLIP BPE 分词器
│   ├── encoder_fusion.h           #   编码器融合 transformer
│   ├── decoder.h                  #   解码器 transformer
│   ├── geometry_encoder.h         #   点/框几何编码器
│   ├── dummy_prompt.h             #   dummy prompt 编码器
│   ├── grounding_head.h           #   检测头
│   ├── segmentation_head.h        #   分割头
│   └── npy.h                      #   .npy 读写（header-only）
├── src/                           # 14 个实现文件（与头文件一一对应）
│   ├── c_api.cpp / pipeline.cpp / gguf_model.cpp
│   ├── vision_trunk.cpp / vision_neck.cpp
│   ├── text_encoder.cpp / tokenizer.cpp
│   ├── encoder_fusion.cpp / decoder.cpp
│   ├── geometry_encoder.cpp / dummy_prompt.cpp
│   ├── grounding_head.cpp / segmentation_head.cpp
│   └── stb_impl.cpp               # STB_IMAGE_IMPLEMENTATION
├── tools/                         # CLI 工具 + Python 转换/校验脚本
│   ├── sam3_*.cpp                 # 11 个逐阶段 CLI 工具
│   ├── convert_mlx_sam3_to_gguf.py# MLX→GGUF 转换/量化
│   ├── reference_mlx.py / fidelity.py / hybrid_grounding.py
│   ├── export_*.py / compare_*.py # 阶段参考输出导出与比对
├── bindings/
│   ├── python/                    # pybind11 绑定 + Python 包（HF 自动下载）
│   └── rust/                      # 经 C ABI 的 Rust FFI 绑定
├── LF/                            # LingoFuse RPC 集成层（分布式服务）
├── assets/                        # bpe_simple_vocab_16e6.txt.gz（CLIP 词表）
├── third_party/ggml/              # 内嵌 ggml 库
└── build-cpu/ build-vs-cuda/      # 构建产物
```

---

## 3. 总体架构与推理数据流

### 3.1 模块依赖关系

所有推理模块（`VisionTrunk`、`VisionNeck`、`TextEncoder`、`EncoderFusion`、`Decoder`、`GeometryEncoder`、`DummyPromptEncoder`、`GroundingHead`、`SegmentationHead`）都持有一个 `const GgufModel&` 引用，通过 `find_weight()` 按名取权重，并在内部各自构建 ggml 计算图。高层 `Sam3ImagePipeline` 负责编排整条流水线。

`GgufModel` 是唯一与 ggml 后端 / GGUF 文件打交道的层：加载权重、注册张量、选择 GPU/CPU 后端、提供张量别名解析。

### 3.2 端到端数据流（文本提示，`pipeline.cpp::predict_tokens_impl`）

```
图像文件
  │ stb_image 解码 → 双线性缩放 + 归一化到 [1,3,1008,1008] NCHW
  ▼
VisionTrunk（32 层 ViT，窗口 + 全局注意力）
  │ trunk_nchw [1,1024,72,72]
  ▼
VisionNeck（FPN，产出 3 个层级 levels[0..2]）
  │ level0 / level1 / level2，各自附带 position 编码
  ▼
文本提示 ──► SimpleTokenizer（BPE）──► TextEncoder（CLIP，24 层）
  │ text memory [seq, 256]  + text mask
  ▼
DummyPromptEncoder（用 geometry_encoder.cls_embed 生成 geo token，与 text 拼接）
  │ prompt [text_seq+1, 256]  + prompt_mask
  ▼
EncoderFusion（6 层，自注意力 + 跨注意力到文本，flash attention）
  │ memory（图像特征） + pos_embed
  ▼
Decoder（6 层，200 个 object query，逐层迭代细化框 + presence token）
  │ hs（每层 query 隐状态）+ reference_boxes + presence_logits
  ▼
  ├─► GroundingHead（dot-product 打分 → 检测框 + logits）
  └─► SegmentationHead（3 阶段 pixel decoder → masks + semantic_seg）
  ▼
后处理（pipeline.cpp）
  score = sigmoid(logit) * sigmoid(presence)
  阈值过滤（文本/几何/框阈值不同）
  cxcywh → xyxy，mask 双线性放大到原图 + sigmoid
  ▼
Sam3Prediction { width, height, count, scores, boxes_xyxy, masks }
```

点 / 框提示走 `predict_geo_impl`，差异仅在于用 `GeometryEncoder` 替代 `DummyPromptEncoder + TextEncoder` 生成 prompt。

---

## 4. 核心模块详解

### 4.1 GgufModel（`gguf_model.h/.cpp`）

职责：GGUF 权重加载与生命周期管理。

- `load(path, prefer_gpu, tensor_map_path)`：
  1. `gguf_init_from_file` 读取 GGUF；
  2. 创建 no-alloc 的权重上下文，`ggml_dup_tensor` 复制每个张量的元数据（shape/type/name）；
  3. 后端选择顺序：`prefer_gpu` 时先 `GGML_BACKEND_DEVICE_TYPE_GPU`，再 `IGPU`，兜底 `CPU`；
  4. `ggml_backend_alloc_ctx_tensors` 一次性分配后端缓冲，随后逐个 `ggml_backend_tensor_set` 拷贝权重；
  5. 读取 metadata（`general.architecture`、`sam3.source_repo/source_impl/image_size/patch_size/vision_layers/text_layers`）；
  6. 若存在 `<gguf_path>.tensor_map.json`，加载**张量别名表**。
- 关键结构：
  - `TensorInfo { name, shape, type, nbytes }`
  - `Metadata { architecture, source_repo, source_impl, image_size, patch_size, vision_layers, text_layers }`
- 查找接口：`has_tensor` / `find_tensor` / `find_weight` / `resolve_tensor_name`。
- `resolve_tensor_name` 通过 `tensor_aliases_` 把「短名 / 原名」统一解析到短名，是权重转换脚本「张量名 SHA1 短名化」机制的配套实现（见 §9）。
- 资源释放按 `buffer_ → cpu_backend_ → backend_ → weights_ctx_ → gguf_ctx_` 逆序进行。

### 4.2 VisionTrunk（`vision_trunk.h/.cpp`）

32 层 ViT 视觉主干。

关键常量：`kImageSize=1008`、`kPatchSize=14`、`kGridSize=72`、`kPretrainGridSize=24`（336/14）、`kEmbedDim=1024`、`kHeads=16`、`kHeadDim=64`、`kLayers=32`、`kWindowSize=24`、`kLayerNormEps=1e-5`、`kRopeTheta=10000`。

要点：

- **patch embedding**：`conv2d_patch_embed` 用 `ggml_conv_2d`（kernel=stride=14）实现，权重先 `permute(2,0,1,3)` 适配 ggml 布局。
- **绝对位置**：`make_tiled_abs_pos` 把预训练的 `pos_embed`（24×24+1 个 token，来自 336 分辨率）**平铺**到 72×72 网格，兼容 1008 分辨率输入。
- **轴向 RoPE**：`apply_axial_rope` 将 1024 维对半切开，前半用 x 坐标、后半用 y 坐标分别做 `ggml_rope_ext`，再 `concat`。
- **窗口注意力**：默认层用 `gpu_win_part` 把特征划分为 24×24 窗口（batch = 窗口数），窗口内做注意力后 `gpu_win_unpart` 还原；全局注意力层为 `7/15/23/31` 四层。
- **窗口划分/还原的 GPU 化**（关键优化）：`gpu_win_part` / `gpu_win_unpart` 仅用 `reshape + permute + cont` 实现，保持 `nW_y` 主序，单次 `cont`（内存拷贝）完成，避免 CPU 回退的 `ggml_win_part`。
- **注意力**：`apply_attention` 使用 `ggml_flash_attn_ext`，精度强制 `GGML_PREC_F32`。
- 每层结构：`LayerNorm → QKV（linear_weight_chunk 切分合并的 qkv 权重）→ RoPE → attention → proj → 残差 → LayerNorm → MLP(fc1→GELU_erf→fc2) → 残差`。
- 输出：`permute` 成 `[C,H,W]`（`[1024,72,72]`）的 trunk NCHW。

### 4.3 VisionNeck（`vision_neck.h/.cpp`）

FPN 颈部，从 trunk 生成 4 个特征层级（实际管线取前 3 层）。

层级结构（`backbone.vision_backbone.convs.{0..3}`）：

- **level0**：两次 `dconv_2x2`（2×2 反卷积，stride 2）→ `conv_1x1` → `conv_3x3`（4 倍上采样）。
- **level1**：一次 `dconv_2x2` → `conv_1x1` → `conv_3x3`（2 倍上采样）。
- **level2**：直接 `conv_1x1` → `conv_3x3`（不缩放）。
- **level3**：`ggml_pool_2d`（max，2×2）→ `conv_1x1` → `conv_3x3`（2 倍下采样）。

关键优化：**`deconv2d_bias`** 把 2×2 stride-2 的反卷积**分解为 matmul + pixel shuffle**（depth-to-space），替代 CPU-only 的 `conv_transpose_2d`（README 记载：从 166s 降到亚秒级）。实现要点：

- 权重 `[IC,kw,kh,OC]` → `permute(0,2,3,1)` → reshape `[IC, OC*S*S]`；
- 输入整理成 `[IC, W*H]` 做 `ggml_mul_mat`；
- 结果 `[OC*S, S, W, H]` 经过两步 `reshape + permute` 完成像素重排，输出 channel-first `[OC, W*2, H*2, 1]`（省一次 permute+cont）。

每个层级同时生成**正弦位置编码** `make_position_encoding_nchw`（温度 10000、2π 缩放、sin/cos 交错），与特征同形状。

`run(..., only_level)` 支持只算某一层（供 CLI 调试）。

### 4.4 SimpleTokenizer（`tokenizer.h/.cpp`）

CLIP 的**字节级 BPE** 分词器，词表来自 `assets/bpe_simple_vocab_16e6.txt.gz`（gzip，经 zlib 读取）。

- **字节编码器**：把 256 个字节映射为可打印 Unicode（`!`–`~`、`¡`–`¬`、`®`–`ÿ`，其余映射到 256+n），实现 CLIP 的 `bytes_to_unicode`。
- **词表构建**：读取 BPE 合并行（最多 `49152-256-2+1` 条），构造 vocab = 单字节编码 + 带 `</w>` 的单字节 + 合并词 + 特殊 token `<start_of_text>` / `<end_of_text>`。
- `tokenize(text, context_length=32)`：
  1. `collapse_ascii_whitespace_lower`：折叠空白并转小写；
  2. `split_tokens_ascii`：按字母 / 数字 / 其它符号切分；
  3. 逐词做字节编码 → BPE 合并（每次选 rank 最小的 pair）→ 缓存结果；
  4. 前缀 `<start_of_text>`（SOT），后缀 `<end_of_text>`（EOT），定长填充到 `context_length`，超出则截断并把末位设为 EOT。
- 暴露 `sot_token_id()` / `eot_token_id()` / `vocab_size()`。

### 4.5 TextEncoder（`text_encoder.h/.cpp`）

CLIP 文本编码器（24 层），把 token 序列编码为 256 维特征。

关键常量：`kTextWidth=1024`、`kTextHeads=16`、`kTextLayers=24`。

- `ggml_get_rows` 取 token embedding + positional embedding 相加；
- 24 层 transformer：`LayerNorm → query/key/value → self_attention → out_proj → 残差 → LayerNorm → MLP(c_fc→GELU_erf→c_proj) → 残差`；
- 自注意力为**因果注意力**（`ggml_diag_mask_inf`），非 flash attention；
- 末尾 `ln_final` 后经 `backbone.language_backbone.resizer` 投影到 256 维（`hidden_dim=256`）；
- 混合后端时，部分张量显式 `set_tensor_backend(cpu_backend)` 以控制放置。

### 4.6 EncoderFusion（`encoder_fusion.h/.cpp`）

6 层编码器融合 transformer，把图像特征与 prompt 融合。

关键常量：`kModelDim=256`、`kHeads=8`、`kLayers=6`、`kFfnDim=2048`。

每层三块：

1. **自注意力**（图像内部，加位置编码 `pos`）；
2. **跨注意力到 prompt**（`cross_attn_image`，带 prompt mask，屏蔽填充 token）；
3. **FFN**（`linear1 → ReLU → linear2`）。

- 输入图像 / 位置从 NCHW 展平为 `[256, H*W]` 序列（`flatten_nchw_to_seq`）；
- prompt mask 转成 F16 的 `-inf / 0` 矩阵（`make_prompt_mask_f16`）；
- **跨注意力用 `ggml_flash_attn_ext`**（README 记载：从物化 O(n²) 打分矩阵的 1.8s 优化而来）；
- 输出 `memory`（图像特征）与 `pos_embed`（位置，直接透传），供 decoder 使用。

### 4.7 Decoder（`decoder.h/.cpp`）

6 层 transformer 解码器，含**迭代框细化**与**presence token**。这是全工程最复杂的模块。

关键常量：`kModelDim=256`、`kHeads=8`、`kLayers=6`、`kNumQueries=200`、`kPromptSineDim=512`、`kFfnDim=2048`、`kResolution=1008`、`kStride=14`（→ feat 72×72）、`kInvSigmoidEps=1e-3`。

初始化（从权重读出，非计算图）：`query_embed`（200×256）、`reference_points`（200×4，经 sigmoid）、`presence_token`（256）、boxRPB 的 x/y 两套 MLP 权重。

**每层迭代**（逐层构建并执行一个 ggml 图，层间有数据依赖故逐层执行）：

- 查询序列 = `[presence_token; 200 queries]`（201 个 token）；
- 自注意力、跨注意力到文本（`ca_text`）、跨注意力到图像（`cross_attn`，带 **box RPB 相对位置偏置** `image_bias`）；
- **box RPB（相对位置偏置）**：`build_box_rpb_bias` 基于当前参考框，对每个特征坐标计算 `log 编码的 (coord - x0/x1, coord - y0/y1)`，经 x/y 两个 2 层 MLP 生成每头偏置；
- `query_pos` 由参考框的**正弦编码**（`gen_sineembed_for_position`，512 维）经 `ref_point_head` 生成；
- 框细化：`bbox_embed`（3 层 MLP）输出 delta，加到参考框的 inverse-sigmoid 后 sigmoid 得新参考框；
- presence：`presence_token_head`（3 层 MLP）输出 presence logit；
- 逐层保存 `hs`、`reference_boxes`、`presence_logits`。

### 4.8 GeometryEncoder（`geometry_encoder.h/.cpp`）

点 / 框几何提示编码器（3 层）。

关键常量：`kModelDim=256`、`kHeads=8`、`kLayers=3`、`kNumPosFeats=128`。

- 输入：点（xy 归一化 [0,1]）+ 标签（1=正 / 0=负）、框（cxcywh 归一化）+ 标签；
- **点嵌入** = `points_direct_project([x,y]) + points_pos_enc_project(sin/cos 编码) + points_pool_project(图像特征双线性采样) + label_embed`；
- **框嵌入** = `boxes_direct_project([cx,cy,w,h]) + boxes_pos_enc_project(sin/cos 编码 + [h,w]) + boxes_pool_project(框内 roi-align 采样到 7×7 再卷积) + label_embed`；
  > 勘误（2026-12-07）：本行早期版本没有 `boxes_pool_project`，与权重不符；`sam3cpp` 原实现也漏了这一项，导致框提示只出几百~上千像素的碎块。修法见 `geometry_encoder.cpp` 的 `box_pool_conv7()` 与 `SAM3CPP_BOX_POOL` 开关（0 旧行为 / 1 网格中心默认 / 2 角点包含）。
- 拼接 `[点; 框; cls_embed]`，经 `final_proj → norm`；
- 3 层：自注意力 + 跨注意力到图像（`image+pos`）+ FFN(ReLU)，末尾 `encode_norm`；
- `img_pre_norm` 的 LayerNorm 与点位置的**双线性采样在 CPU 上**完成（`cpu_layer_norm_nchw` + `bilinear_sample_nchw`）；
- 输出 `geo_tokens`（序列长度 = 点数 + 框数 + 1 CLS）与全 0 的 `geo_mask`（无 padding）。

> 注：`DummyPromptEncoder`（`dummy_prompt.h/.cpp`）与 GeometryEncoder 共用同一套 `geometry_encoder.encode.*` 权重，但只输入 CLS token（`cls_embed → final_proj → norm → 3 层 → encode_norm`），产出一个 geo token，再与文本 prompt 拼接成 `[text_seq+1, 256]` 的完整 prompt。

### 4.9 GroundingHead（`grounding_head.h/.cpp`）

检测头，**纯 CPU** 实现（直接用 `std::vector` 做矩阵运算，不建 ggml 图）。

关键常量：`kModelDim=256`、`kPromptMlpHidden=2048`、`kClampLogit=12`、`kInvSigmoidEps=1e-3`。

- `prompt_mlp`（2 层）+ 残差 + LayerNorm，得到 prompt 投影；
- 对有效 prompt token 做**均值池化** → `prompt_proj` 得 `pooled_proj`（256 维）；
- 对每层 query 隐状态：`hs_proj` 后与 `pooled_proj` 做**点积打分**（除以 √256，clamp 到 ±12）得 `pred_logits`；
- 框：`bbox_embed`（3 层 MLP）输出 delta，加到参考框 inverse-sigmoid 后 sigmoid 得 `pred_boxes`。

### 4.10 SegmentationHead（`segmentation_head.h/.cpp`）

分割头，产出每个 query 的 mask 与语义分割。分 **3 个阶段**（各自独立 ggml 图，阶段间有数据依赖）。

关键常量：`kModelDim=256`、`kHeads=8`、`kNumQueries=200`、`kGroupNormGroups=8`。

- **Stage 0**：encoder 隐状态经 `cross_attn_norm` 后做**跨注意力到 prompt**（`cross_attend_prompt`）→ 上采样 2× 与 fpn1 相加 → `conv_layers.0` → `group_norm_interleaved_relu`；
- **Stage 1**：stage0 输出上采样 2× 与 fpn0 相加 → `conv_layers.1` → `group_norm_interleaved_relu`，得到 **pixel_embed**；
- **Stage 2**：`semantic_seg_head`（1×1 conv）得 semantic_seg；`instance_seg_head` 得 instance_embed；query 经 `mask_predictor.mask_embed`（3 层 MLP）得 mask_embed；两者 matmul 得 `pred_masks`。

关键优化：**`group_norm_interleaved_relu`** 把「交错通道布局」（interleaved，`c = ci*G + g`）重排为标准布局做 `ggml_group_norm`，再重排回来，使 GroupNorm 全程在 GPU（Metal）执行（README 记载：原 CPU 实现 0.6s）。通道重排靠 `interleaved_to_standard_4d` / `standard_to_interleaved_4d`（reshape + permute）与 1D 参数的 `transpose` 实现。

### 4.11 Sam3ImagePipeline（`pipeline.h/.cpp`）

高层编排类，持有 `GgufModel model_` 与 `SimpleTokenizer tokenizer_`。

- 常量：`kImageSize=1008`、`kDetectionThreshold=0.5`、`kGeoThreshold=0.01`（点提示）、`kBoxThreshold=0.3`（框提示）。
- 图像预处理 `preprocess_pixels`：双线性缩放 + `(v-0.5)/0.5` 归一化到 NCHW。
- 提供 8 个入口：`predict` / `predict_tokens` / `predict_points` / `predict_box`，以及对应的 `*_memory` 版本（图像字节流输入）。
- `predict` 实际是 `predict_tokens(tokenizer_.tokenize(prompt, 32))`。
- 后处理 `fill_detections`：按 `keep` 索引拷贝框 → `cxcywh_to_xyxy_inplace`（乘原图宽高）→ 掩码 `resize_logits_bilinear` 放大到原图 + sigmoid。
- 打分：`score = sigmoid(logit) × sigmoid(presence_logit)`，超过阈值保留。
- 日志：`set_log_level(0)` 静默 ggml 日志。

### 4.12 C ABI（`c_api.h/.cpp`）

面向 FFI 的 C 接口（`extern "C"`）：

- `sam3_create(gguf_path, bpe_path, prefer_gpu)` / `sam3_destroy`
- `sam3_predict` / `sam3_predict_tokens` / `sam3_predict_points` / `sam3_predict_box`
- `sam3_result_free` / `sam3_get_last_error` / `sam3_set_log_level`
- `sam3_result` 内为**堆分配的裸指针**（scores/boxes_xyxy/masks），调用方必须 `sam3_result_free`。
- 异常被捕获并写入 `thread_local` 的 `g_last_error`，返回 `-1` / `nullptr`。

### 4.13 npy.h 与 stb_impl

- `npy.h`（header-only）：`write_npy_f32` / `read_npy_f32`（仅支持小端 float32、C 序），供 CLI 工具导出中间张量 `.npy` 与 Python 参考脚本比对。
- `stb_impl.cpp`：`#define STB_IMAGE_IMPLEMENTATION`，集中提供 stb_image 实现。

---

## 5. 模型权重格式（GGUF）

### 5.1 元数据（metadata）

由 `tools/convert_mlx_sam3_to_gguf.py` 写入，`GgufModel` 读取：

- **`general.architecture`** — 值：`sam3`
- **`sam3.source_repo`** — 值：`mlx-community/sam3-image`
- **`sam3.source_impl`** — 值：`Deekshith-Dade/mlx_sam3`
- **`sam3.task`** — 值：`image-segmentation`
- **`sam3.image_size`** — 值：1008
- **`sam3.patch_size`** — 值：14
- **`sam3.vision_layers`** — 值：32
- **`sam3.text_layers`** — 值：24
- **`sam3.quant_scheme` 等** — 值：量化方案描述

### 5.2 张量命名约定（源码 `require_tensor` 引用）

- **`backbone.vision_backbone.trunk.*`** — 归属：ViT 主干（patch_embed / pos_embed / ln_pre / blocks.N.{norm1,norm2,attn.qkv,attn.proj,mlp.fc1,mlp.fc2}）
- **`backbone.vision_backbone.convs.{0..3}.*`** — 归属：FPN（dconv_2x2[_0/_1] / conv_1x1 / conv_3x3）
- **`backbone.language_backbone.encoder.*`** — 归属：文本编码器（token_embedding / positional_embedding / transformer.resblocks.N.{ln_1,ln_2,attn.query/key/value/out_proj,mlp.c_fc,c_proj} / ln_final）
- **`backbone.language_backbone.resizer.*`** — 归属：文本输出投影到 256
- **`transformer.encoder.layers.N.*`** — 归属：编码器融合（norm1/2/3、self_attn、cross_attn_image、linear1/2）
- **`transformer.decoder.*`** — 归属：解码器（layers.N.{self_attn,ca_text,cross_attn,linear1/2,norm*}、query_embed、reference_points、presence_token、boxRPB_embed_x/y、ref_point_head、bbox_embed、norm、presence_token_out_norm、presence_token_head）
- **`dot_prod_scoring.*`** — 归属：检测头（prompt_mlp / prompt_proj / hs_proj）
- **`segmentation_head.*`** — 归属：分割头（cross_attn_norm / cross_attend_prompt / pixel_decoder.conv_layers.N / pixel_decoder.norms.N / semantic_seg_head / instance_seg_head / mask_predictor.mask_embed）
- **`geometry_encoder.*`** — 归属：几何/dummy prompt 编码器（points/boxes 各 direct/pos_enc/pool_project、label_embed、cls_embed、img_pre_norm、final_proj、norm、encode.N.{norm1/2/3,self_attn,cross_attn_image,linear1/2}、encode_norm）

### 5.3 张量名短名化与别名

转换脚本将每个原始张量名 **SHA1 哈希为 12 位十六进制短名** `t_<digest>`（GGUF 对张量名有长度/字符限制的规避手段），并生成两个 sidecar：

- `<output>.tensor_map.json`：`{ 短名: 原名 }`；
- `<output>.tensor_info.json`：每个短名的 shape/stage/qtype 详情；
- `<output>.quant_report.json`：量化报告。

`GgufModel::load` 默认读取 `<gguf_path>.tensor_map.json`，把「短名 → 短名」与「原名 → 短名」都写入 `tensor_aliases_`，因此 `require_tensor` 用**人类可读原名**即可命中。

---

## 6. 关键超参数汇总

- **全局** — 参数：图像尺寸 / patch / grid；值：1008 / 14 / 72×72
- **VisionTrunk** — 参数：层数 / embed / 头 / 头维；值：32 / 1024 / 16 / 64
- **窗口尺寸 / 全局注意力层 / RoPE θ** — 值：24 / {7,15,23,31} / 10000
- **TextEncoder** — 参数：层数 / 宽度 / 头；值：24 / 1024 / 16
- **输出维（resizer 后）** — 值：256
- **EncoderFusion** — 参数：层数 / dim / 头 / FFN；值：6 / 256 / 8 / 2048
- **Decoder** — 参数：层数 / dim / 头 / query 数 / FFN；值：6 / 256 / 8 / 200 / 2048
- **prompt 正弦维 / inv-sigmoid eps** — 值：512 / 1e-3
- **GeometryEncoder** — 参数：层数 / dim / 头 / pos feats；值：3 / 256 / 8 / 128
- **DummyPrompt** — 参数：层数 / dim / 头；值：3 / 256 / 8
- **GroundingHead** — 参数：prompt MLP 隐层 / logit clamp；值：2048 / ±12
- **SegmentationHead** — 参数：阶段数 / group norm 组数；值：3 / 8
- **Pipeline** — 参数：检测阈值（文本/点/框）；值：0.5 / 0.01 / 0.3

---

## 7. 构建系统（CMakeLists.txt）

- CMake ≥3.20，C++17，静态链接 ggml。
- ggml 后端选项：`SAM3CPP_ENABLE_METAL`（macOS 默认 ON，其它平台自动禁用）、`SAM3CPP_ENABLE_CUDA`（默认 OFF）、`SAM3CPP_BUILD_PYTHON`（默认 OFF）；Vulkan/BLAS/OpenMP 一律关闭。
- Metal 工具链探测：优先用 `xcrun` 找 `metal`/`metallib`（预编译 metallib），否则回退运行时 Metal 源码编译。
- 目标：
  - `sam3cpp_static`（别名 `sam3cpp`）：核心 13 个源文件 + `SAM3CPP_DEFAULT_BPE_PATH` 编译宏；
  - `sam3cpp_c`（共享库）/ `sam3cpp_c_static`（静态库）：C ABI；
  - `_sam3cpp`：pybind11 模块（可选）；
  - 11 个 `sam3-*` CLI 工具 + `LingoFuse` 静态库 + `sam3-verify/sam3-segment/sam3-api-service/sam3-api-test`。
- 依赖：zlib（`find_package(ZLIB REQUIRED)`）。

---

## 8. 绑定层

### 8.1 Python（pybind11）

- `bindings/python/src/module.cpp`：导出 `Sam3Model`、`Prediction`。
  - `Prediction`：`width/height/count`、`scores`、`boxes_xyxy`（N×4）、`masks`（H×W×C）、`masks_chw`（C×H×W）、`mask(i)`、`__len__`、`__repr__`。
  - `Sam3Model`：`predict` / `predict_tokens` / `predict_points`（points (N,2) 归一化 + labels）/ `predict_box`（像素 xyxy）。
- `bindings/python/sam3cpp/__init__.py`：
  - **HuggingFace 自动下载**：`resolve_model_path` 支持本地路径、`hf://repo/file`、裸文件名（默认 `rob-laz/sam3-gguf`），用标准库 `urllib` 下载并缓存到 `~/.cache/sam3cpp`；
  - 设置 `GGML_METAL_PATH_RESOURCES` 指向包含 `default.metallib` 的包目录；
  - 提供 `draw_overlay` / `draw_side_by_side` 可视化工具（PIL）。

### 8.2 Rust（FFI）

- `bindings/rust/src/lib.rs`：通过 C ABI 绑定。
  - `Sam3Model::new / with_options / predict / predict_tokens`；
  - `Prediction { width, height, scores, boxes_xyxy, masks: Array3<f32> }`，`mask(i)` 返回 `Array2`；
  - `Drop` 自动 `sam3_destroy`，`Sam3Error` 封装 `sam3_get_last_error`。

### 8.3 C ABI

见 §4.12。

---

## 9. CLI 工具

所有工具都接受 `--cpu` 强制 CPU 执行（默认 GPU）。

- **`sam3-inspect`** — 源文件：tools/sam3_inspect.cpp；说明：打印模型元数据与前 20 个张量清单
- **`sam3-vision-trunk`** — 源文件：tools/sam3_vision_trunk.cpp；说明：跑 ViT 主干，输出 `*.trunk.npy`（接受图像或预处理 `.npy`）
- **`sam3-call-image`** — 源文件：tools/sam3_call_image.cpp；说明：从 trunk 张量生成 FPN 金字塔
- **`sam3-vision-neck`** — 源文件：tools/sam3_vision_neck.cpp；说明：单独跑 VisionNeck
- **`sam3-text-encode`** — 源文件：tools/sam3_text_encode.cpp；说明：编码文本 token
- **`sam3-dummy-prompt`** — 源文件：tools/sam3_dummy_prompt.cpp；说明：跑 dummy prompt 编码器
- **`sam3-encoder-fusion`** — 源文件：tools/sam3_encoder_fusion.cpp；说明：跑编码器融合 transformer
- **`sam3-decoder`** — 源文件：tools/sam3_decoder.cpp；说明：跑解码器（含框细化）
- **`sam3-grounding-head`** — 源文件：tools/sam3_grounding_head.cpp；说明：产出检测框与 logits
- **`sam3-segmentation-head`** — 源文件：tools/sam3_segmentation_head.cpp；说明：产出分割掩码
- **`sam3-profile`** — 源文件：tools/sam3_profile.cpp；说明：完整流水线 + 分阶段计时
- **`sam3-verify`** — 源文件：LF/sam3_verify.cpp；说明：多标签批量检测，输出 JSON + overlay/mask PNG
- **`sam3-segment`** — 源文件：LF/sam3_segment.cpp；说明：点/框提示分割，输出 JSON + overlay/mask PNG
- **`sam3-api-service`** — 源文件：LF/sam3-api-service.cpp；说明：LingoFuse RPC 服务端
- **`sam3-api-test`** — 源文件：LF/sam3-api-test.cpp；说明：LingoFuse RPC 客户端测试

逐阶段工具（vision-trunk / call-image / text-encode / encoder-fusion / decoder / grounding-head / segmentation-head）配合 `tools/export_*.py`（生成参考输出）与 `tools/compare_*.py`（与 MLX 参考逐阶段比对）用于数值对齐验证。

---

## 10. 权重转换与量化

`tools/convert_mlx_sam3_to_gguf.py`：把 MLX safetensors 转 GGUF。

- 依赖 gguf-py（`upstream/llama.cpp/gguf-py`）。
- 量化方案（`--scheme`）：`f16_ref`（默认，全 float16）、`f32_ref`、`q8_0`、`balanced`、`small`、`aggressive`；可用 `--stage-qtype STAGE=QTYPE` 与 `--override REGEX=QTYPE` 精细化控制。
- 逻辑阶段（`infer_stage`）：`text` / `vision_trunk` / `vision_convs` / `encoder` / `decoder` / `segmentation` / `grounding` / `geometry` / `other`。
- **敏感张量保护**（`is_sensitive_tensor`）：embedding、positional、pos_embed、query_embed、reference_points、presence_token、boxRPB、bbox_embed、dot_prod_scoring、mask_token、cls_embed、所有 bias 与 norm 权重，保持 F32 或 F16。
- 可量化条件：2D 浮点张量且末维可被量化块大小整除；否则回退 float。
- 输出 sidecar：`.tensor_map.json`、`.tensor_info.json`、`.quant_report.json`。

预训练权重（HuggingFace `rob-laz/sam3-gguf`）：`sam3-image-f32.gguf`（3.2GB）、`f16`（1.7GB）、`q8_0`（1.0GB）。

---

## 11. 性能优化要点（源码层面）

1. **VisionNeck 反卷积**：2×2 stride-2 反卷积 → **matmul + pixel shuffle**（`deconv2d_bias`），替代 CPU-only `conv_transpose_2d`（166s → 亚秒）。
2. **EncoderFusion 注意力**：`ggml_flash_attn_ext` 替代物化 O(n²) 打分矩阵（1.8s → 0.06s 量级）。
3. **SegmentationHead GroupNorm**：交错通道重排 + GPU `ggml_group_norm`，替代 CPU 实现（0.6s → GPU）。
4. **VisionTrunk 窗口划分**：`gpu_win_part/unpart` 用 reshape+permute+单次 cont，替代 CPU-only `ggml_win_part`。
5. **解码器逐层执行**：decoder 各层有框细化数据依赖，逐层建图执行，避免单图过大。
6. **后端调度**：各模块用 `ggml_backend_sched` 支持 GPU + CPU 混合调度，必要时显式 `set_tensor_backend` 控制张量放置（如 TextEncoder）。

---

## 12. LF / LingoFuse 集成层

`LF/` 是独立于核心推理库的**分布式远程推理**层，基于 **LingoFuse**（Pascal 实现的分布式 RPC 框架）的 C ABI 封装。

- `LingoFuse.h/.c/.hpp`：LingoFuse 动态库的 C 封装（59 个导出函数 + 显式加载器 `LF_LoadLibrary`），提供数据句柄、App 句柄、API 注册、三种寻址（App 名 / UID / P2PName）、本地调用、异步调用等。
- `lf_io.hpp` / `lf_http_bridge_client.hpp` / `json.hpp`：IO 与 HTTP 桥接辅助。
- `sam3_api.hpp`：定义 SAM3 远程服务**线协议**（小端二进制）：
  - 魔数：`kMagicSegment=0x53414753`("SAGS")、`kMagicTextSegment=0x53414754`("SAGT")、`kMagicNotify=0x53414E50`("SANP")；
  - 请求结构 `SegmentRequest`（task_id + mode + coords + image）、`TextSegmentRequest`（task_id + prompt + image）、`NotifyPayload`；
  - `ByteReader`/`append_*` 编解码、`DetectionSummary`、JSON 编解码（`encode_ok`/`encode_error`）；
  - API 名：`sam3_segment` / `sam3_text_segment` / `sam3_notify_from_service`。
- `sam3-api-service.cpp`：把 SAM3 注册为 LingoFuse 服务端。
- `sam3-api-test.cpp`：客户端测试。
- `sam3_verify.cpp`：本地多标签批量验证（JSON + overlay/mask PNG 输出）。
- `sam3_segment.cpp`：本地点/框分割工具（JSON + overlay/mask PNG 输出）。

---

## 12.5 服务端运行模型（`sam3_service_lf/src/sam3_service.cpp`）

`sam3_service` 是**常驻进程**：没有 idle 看门狗，最后一个客户端断开后继续活着，只有 `quit`
/ Ctrl+C / 被系统结束才退出。`--no-auto-exit`、`--idle-exit N` 只剩参数兼容。

**推理队列（FIFO，单 worker）**

- 三个推理 API（`sam3_text_segment` / `sam3_segment` / `sam3_rich`）共用一个
  `std::deque<std::shared_ptr<Job>>` 与一个 `worker_thread_fn`；
  `Job{kind,payload,sender,enqueued,depth_on_arrival,done,result_json,mutex,cv}`。
- LF 回调线程（`dispatch()`）只做：`read_bytes()` 拷出载荷 → `submit_job()` 入队 →
  在**该 Job 自己的** `cv` 上等待 → 回到 LF 线程 `write_output_json()`。
  回调线程不跑推理，所以 LF 侧不会因为推理时间长而超时或串话。
- `run_job()` 承载原先三个 handler 的全部逻辑（parse → `run_*_job` →
  `enqueue_notifications` → 编码 JSON），rich 的 session/presence 路径也在里面。
- `sam3_info` **不入队**，直接在当前回调线程答，保证推理中也能探活（`busy=true`）。
- `g_infer_busy` 由 worker 在 `run_job` 前后置位（早期版本在回调线程置位，导致 info 报假 false）。
- `sam3_info` 新增 `queue_depth` / `queue_pending` / `queue_max` / `queue_total` /
  `gpu_index` / `gpu_active`；stdin 命令 `queue` 打印同一组数（文本版）。
- 运行日志（stderr）：`[queue] enqueue/start/done`、`[service] reply kind=... bytes=...`、
  `[service] peer connected (total=N)`、`[service] rich task=... presence=... ms=...`。

**GPU 设备选择**

- `sam3::gpu_device_count()` / `sam3::gpu_device_name(int)`：基于
  `ggml_backend_dev_count/name/description/memory`。**当前 ggml 没有 `ggml_backend_dev_get_props_fn`**，
  不要照抄带 props 的写法。
- `GgufModel::load(path, prefer_gpu, tensor_map_path, int gpu_index = -1)`：
  `gpu_index >= 0` 时走 `init_gpu_by_index()`，按 GPU/iGPU 枚举顺序取第 N 个；越界打印
  `gpu N is out of range (M present); using the default device` 并回退默认设备（不失败）。
- `Sam3ImagePipeline` 构造第 4 参数透传 `gpu_index`；CLI：`--gpu N` / `--gpu=N` /
  `--list-gpus`（CPU 版会提示 `rebuild with GGML_CUDA=ON`）。

**CUDA 构建开关**：用 `-DSAM3CPP_ENABLE_CUDA=ON`。`CMakeLists.txt` 里
`set(GGML_CUDA ${SAM3CPP_ENABLE_CUDA} ... FORCE)` 会覆盖 `-DGGML_CUDA=ON`，后者是无效写法。
另需 zlib（`-DZLIB_ROOT=<zlib 目录>`，布局 `include/zlib.h` + `lib/zlib.lib`），运行期导入
`zlib.dll`（不是 `zlib1.dll`）。CUDA 产物对 `nvcuda.dll` 是**硬导入**：无 NVIDIA 驱动的机器
连 `--list-gpus` 都启动不了（`0xC0000135`），这种环境下只能在 CPU 构建上验参数分支。

**协议字节重载**：`sam3_api.hpp` 增加 `parse_segment(const std::vector<uint8_t>&)` 与
`parse_text_segment(const std::vector<uint8_t>&)`，原 `DataHandle` 版本改为委托。
**字节版必须写在委托版之前**，否则 MSVC 报 C2664（重载解析在调用点之前看不到字节版）。

**zlib 静态化（2026-12-07）**：vcpkg 提供的 `zlib.lib` 原本是 16 KB 的**导入库**，链接后运行期
必然导入 `zlib.dll`。换成 182 KB 的 `zlibstatic.lib`（覆盖成 `zlib.lib`，旧的存为
`zlib_import_backup.lib`）后，`dumpbin /dependents` 只剩 kernel32/VC 运行时与 CUDA 运行时，
不再需要 `zlib.dll` / `zlib1.dll`。改完必须**删掉旧 exe 再 build**：MSBuild 只比较时间戳，
configure 过一次但 exe 仍“最新”时不会重链。

**`kRichWantMasks` 关闭时的空指针（2026-12-07 修复）**：`build_job_result()` 原来无条件按
`pred.masks.data() + i * hw` 取样，调用方把 `Want_Detection_Masks` 设为 false 时掩膜缓冲是空的，
一取就越界，**整个服务进程静默退出**（stderr 一行都没有，客户端只看到 300 s 后
`invalid JSON response`）。现在函数收 `want_masks`，没有掩膜时只回框与分数、`mask_index = -1`，
不再生成掩膜 PNG、也不做叠加上色。凡是“只要框、不要掩膜”的请求都走这条路，改这里要注意
客户端 `mask_index < 0` 的情况。

---

## 13. 快速上手（对照 README）

```bash
# 构建
cmake -S . -B build && cmake --build build -j

# Python（自动下载 F16 权重）
python3 -c "
import sam3cpp
model = sam3cpp.Sam3Model('hf://rob-laz/sam3-gguf/sam3-image-f16.gguf')
pred = model.predict('photo.jpg', 'person')
print(pred.count, pred.scores, pred.boxes_xyxy)
"

# CLI
./build/sam3-vision-trunk models/sam3-image-f16.gguf image.jpg output_prefix
./build/sam3-segment models/sam3-image-f16.gguf image.jpg box "100,100,400,400" out

# 转换权重
python3 tools/convert_mlx_sam3_to_gguf.py \
  --input models/mlx-sam3/model.safetensors \
  --index models/mlx-sam3/model.safetensors.index.json \
  --output models/sam3-image-q8_0.gguf --quantize q8_0
```

---

## 14. 设计特征小结

- **分层清晰**：模型加载（GgufModel）、单阶段推理（9 个模块）、高层编排（Pipeline）、绑定（C/Python/Rust）四层分离。
- **张量名可读**：代码内用人类可读原名，靠 `tensor_map.json` 别名表映射到 GGUF 短名。
- **每模块自建 ggml 图**：模块间通过 `std::vector<float>` 交换中间张量，便于逐阶段调试与数值比对（配合 `tools/*.py`）。
- **大量 CPU 预计算**：位置编码、box RPB、正弦编码等小张量在 host 端预计算后作为图输入，减少图内开销。
- **性能驱动重构痕迹明显**：README 与源码注释多处记录「从 CPU 实现 → GPU 原生 op」的优化路径。

## 13. rich 掩膜 artifact 的开关分离（2026-12-07）

`kRichWantMasks`(1) 与 `kRichWantDetPng`(8) 是两件事：
- 1 号位只让服务端**算**掩膜，回 `mask_area / mask_bbox / mask_index`，不推 PNG；
- 8 号位才把 `det_<i>.mask.png` 放进 artifact 列表；
- `flags = 0` 时默认补成 `1|4|8`，所以不设标志的调用方感受不到这个差别。

坑在 `sam3_service.cpp` 的 artifact 子集过滤（`build_job_result` 之后那段）：
`if ((req.flags & kRichWantDetPng) == 0 && art.name.rfind("det_", 0) == 0) continue;`
只要没置 8 就整批删掉 `det_*`，即使掩膜已经算好、`mask_area` 也正常回填。

表现：`job.Ok = true`、`presence` 正常、`detections[0].mask_area > 0`，但
`Find_Detection_Mask(0)` 返回 -1、artifact 列表里只有 `overlay.png`。
`_324` 第一版就是这样：把 `Want_Det_Png` 设成 False 想要"省流量"，结果拿不到掩膜，
几何/SVG 全部无从下手。

规则：**凡是下游要读掩膜像素（几何、morph、导出、SVG、自建叠加），必须置 8。**
只做"有没有/在哪/多大"的统计时才只置 1。

## 14. 掩膜转 SVG 的两个经验值（2026-12-07）

- 追踪参数用 `Sam3_Geometry_From_Mask(mask, 0.75, 32, ...)`：0.75 抽稀在 904x600 上
  得到 2637 顶点，边缘基本贴合；再大就开始切角。
- 必须配 `Sam3_Geo_Prune_Small_Holes(graph, 200)`：原始追踪会带出约 150 个针尖大的
  孔洞，写进 SVG 就是"毛刺"，栅格化后还会出现竖条纹。剪到 200 px2 后孔洞 150 → 5，
  顶点 2637 → 1723，SVG 34.5 KB → 22.5 KB，而多边形面积对掩膜像素的比值仍是 1.011。
- SVG 写法：外环与孔洞写成**一条** path 的多个子路径，`fill-rule="evenodd"`；
  分成多条 path 各自填充会把孔洞填死。

## 15. 会话复用与关闭：两个必须做对的动作（2026-12-07）

`g_sessions` 是 `unordered_map<uint32_t, unique_ptr<Sam3ImageSession>>`，只在
`run_rich_job` 里查表；`session_mode` 的语义容易漏掉一半：

- **0** — 服务端行为：不进会话表，`predict_spec_memory` 每次重新编码
- **1** — 服务端行为：查表命中 → `session->run()` 复用视觉特征；不命中 → 开新会话并分配 `g_next_session_id++`；客户端必须带：首次 `session_id=0`，之后必须回填上次的号
- **2** — 服务端行为：只清缓存：`if (session_id != 0) g_sessions.erase(session_id); res.ok = true;` 立刻返回，**不跑推理**；客户端必须带：该会话的真实 id

两个坑都实测踩到过：

1. **不回填 `session_id` 就等于没开缓存**。`_327` 第一版两次请求都写 `Session_ID := 0`，
   服务端日志 `session=1 cached=0` 与 `session=2 cached=0`，第二个词的 24.7 s 只是
   "推理本身便宜"，不是缓存；把首包 id 回填后同一对词变成 `session=5 cached=1`，
   64.9 s → 18.2 s。判据只有一个：回包里的 `cached`（= `session_hit`）。
2. **mode=2 可以直接用来收尾**，请求体照样带图但服务端在 `build_job_result` 之前就返回，
   开销约 0 ms（`_327` 实测 2 ms 级）。不要指望"进程退出自动释放"来省这一步：
   常驻服务不会因为客户端断开就清会话表。

## 16. 弱概念（"shirt"）拿不到掩膜不是 bug（2026-12-07）

同一张泳池人像上：`person` presence 0.9905 稳定出掩膜；`shirt` presence 0.0945，
阈值 0.20 / 0.08 都是 `det=0`。原因是文本提示默认阈值 `kDetectionThreshold=0.5`，
而模型对这类"半透明纱衣"根本没有形成概念，降阈值只会放宽已存在候选，不会造出候选。

对策不是无限降阈值，而是：
- 演示里给一条阈值阶梯（0.20 → 0.08），命中即停，并把实际生效阈值写进日志与结果表；
- 换成 presence 站得住的概念做对比（本例 `hair` presence 0.9913，掩膜 17523 px，
  93.5% 落在 person 内），IoU 0.0752 正好说明"零件 vs 整体"该看互相包含比例而不是 IoU；
- 结果表里不要只写 IoU，同时给 `inter/areaA` 与 `inter/areaB` 两个包含比。

## 17. 中文日志落盘：TStringList 默认 ANSI（2026-12-07）

`TStringList.SaveToFile(Path)` 不传编码时按系统 ANSI（GBK）写，中文日志在
UTF-8 视图里全是乱码，而且 CSV 会被 Excel 当本地编码读。统一写：

```pascal
List.SaveToFile(Path, TEncoding.UTF8);   // 日志、CSV、JSON 一律如此
```

`_325` 的 manifest 第一版就是这么坏掉的（内容对、编码错），改完重跑才交付。
CSV 还额外要求真表头：`index,score,mask_area_px,bbox_x0,bbox_y0,bbox_x1,bbox_y1,crop_w,crop_h,photo,mask,cutout`，
路径列用相对路径（`person\person_0_photo.png`），整目录拷走仍可用。

## 18. 语义图与掩膜不是同一个尺度，IoU 只能到 0.90~0.93（2026-12-07）

`semantic.png` 固定 288x288（原图 904x600 的 1/3.1），`det_0.mask.png` 是全分辨率。
把语义图双线性放大到全分辨率再二值化，跟掩膜逐像素比，`_328` 实测：

- **0.50** — 语义 px：231585；交集：216209；并集：232124；IoU：0.9314
- **0.30** — 语义 px：237269；交集：216522；并集：237495；IoU：0.9117
- **0.20** — 语义 px：240699；交集：216614；并集：240833；IoU：0.8994

结论：阈值越低，语义图越往外“洇”，多出的 1.5~2.4 万 px 全是边缘。
所以**语义图用来粗定位和给 presence 看区域，不能拿来当掩膜用**；
需要边界就取 `det_<i>.mask.png`。反过来，如果发现两者差得远超 5%，
优先怀疑提示词太弱或 `max_keep` 把正确实例挤掉了，而不是语义图坏了。

## 19. `.fmx` 与 `.pas` 都必须存成 UTF-8 **带 BOM**（2026-12-07）

Delphi 13 的 `.fmx` 是文本格式，IDE 保存时写 BOM；用脚本/Write 工具写出的**无 BOM**
UTF-8，编译器按 ANSI 解析，`Caption` 立刻变乱码（`_328` 第一版窗口标题、
按钮、`Label` 全是“鏂囨。”这种），代码本身没错。批量生成界面时务必：

```powershell
$c=[IO.File]::ReadAllText($f,[Text.Encoding]::UTF8)
[IO.File]::WriteAllText($f,$c,(New-Object Text.UTF8Encoding($true)))
```

`.pas` 同样必须有 BOM。没有 BOM 时 dcc64 把源码里的中文字符串常量按 ANSI（GBK）编译，
运行时再按 UTF-8 落盘，日志就成「瀹瑰樊」这种（UTF-8 字节被当 GBK 读的样子），而同一行的
英文和数字完全正常——`_331` 第一版就是这么坏的，加 BOM 重编即恢复。
诊断特征：中文变成「瀹瑰樊」而英文正常 → 源码缺 BOM，不是 `SaveToFile` 的编码问题；
界面文字乱码但日志正确 → 是 `.fmx` 的编码问题。

## 20. Stopwatch 不能一个变量复用成“总耗时”（2026-12-07）

`_329` 批处理初版把 `sw` 在循环里 `StartNew`，最后 `sw.ElapsedMilliseconds` 只反映
最后一个词，报出来的“总耗时 17.6 s”与体感 2 分半完全不符。独立开一个：

```pascal
total_sw := TStopwatch.StartNew;   // 循环外
for ... do begin sw := TStopwatch.StartNew; ... sw.Stop; end;
total_sw.Stop;                     // 循环外
```

凡是“逐项耗时 + 总计”同时出现的界面，两个 stopwatch 必须分开建。

## 21. 近乎整幅的框会让服务端 GGML_ASSERT 崩溃（2026-12-07）

`_332` 第一版用 rich 框提示、正框 `cxcywh = 0.50,0.50,0.96,0.96`（几乎整幅），
服务端 stderr 只留一行：

```
third_party/ggml/src/ggml-cpu/ops.cpp:4817: GGML_ASSERT(i01 >= 0 && i01 < ne01) failed
```

**进程当场死掉**。客户端这一侧什么都看不到：请求挂满 300 s 超时后报
`invalid JSON response`，紧接着的两次调用因为 IPC 对端没了而“秒失败”，
很容易误判成协议问题。抓现场要 `Get-Process sam3_service` 看进程还在不在。

规避与判据：

- 框边不要贴图像边界。实测 `0.66 x 0.90` 的紧框（cx .60 cy .56）正常，
  `0.96 x 0.96` 的整幅框必崩；留 5% 以上边距是安全区。
- 崩溃后必须手工重启服务（`--cpu` 常驻模式不会自愈），日志里写
  `[queue] start kind=rich ...` 之后就断了，没有 `[queue] done`。
- 另外记一条：Pascal 的 rich 构造器 `Sam3_Build_Rich_Request` 用
  `box_count := Length(Box_Labels)` 决定写几组框，**多余的浮点会被悄悄丢掉**，
  所以“定长数组传 8 个 float、只给 1 个 label”不会崩，但框只有 1 组——
  写 demo 时仍应让数组长度严格等于 label 数量，否则数据静默丢失。
## 22. 低阈值点提示的“并集”经常被一个整幅候选吃掉（2026-12-07）

`_332` 实测（904x600 人像，点 (0.62,0.42)）：

- **0.25** — 实例：2；最大实例：225499 px；并集：225586 px；最大占比：99.96%
- **0.12** — 实例：12（Max_Keep 截断）；最大实例：171533 px；并集：172086 px；最大占比：99.68%

阈值越低，回来的是大片“背景级”候选（bbox 常是整幅 `[0,0,903,599]`），
并集只比最大那个多几十到几百像素——**合并等于白做**。
所以流程要反过来：先看“最大实例占并集”的百分比，接近 100% 就提高阈值或换文本提示，
明显偏低（<70%）才值得合并。`_333` 之前别指望并集能救弱提示。

## 23. FMX `TMemo` 填完文字会停在末尾，第一屏说明全靠 `GoToTextBegin`（2026-12-07）

现象：`_333` 的 `MemoIntro` 明明写了 5 行「演示作用 / 操作 / 怎么看 / 预期 / 产物」，
截图里却只剩最后两行，上半屏是空白。原因是 `Lines.Clear` + `Lines.Add` 之后 memo
把插入点放在文本尾，可视区跟着滚到底；这不是内容缺，也不是编码坏。

试过的三种写法：

- **`MemoIntro.SelStart := 0`** — 结果：无效，截图照旧停在末尾
- **把 `PanelTop`/`Memo` 加高** — 结果：无效，纯高度问题不是根因
- **`MemoIntro.GoToTextBegin`（放在 `Lines.EndUpdate` 之后）** — 结果：生效，首屏从第 1 行开始显示

结论：任何「首屏说明 + 跑完换成结果表」的 demo，`Show_Intro` 与 `Show_Table`
两处都要在 `EndUpdate` 之后补 `GoToTextBegin`；日志 memo 相反，用 `GoToTextEnd`
保持跟最新一行，两者不要写反。

## 24. 掩膜后处理的两个可用结论：形态学与染色透明度（2026-12-07）

`_335`（904x600 人像，person，掩膜 216748 px，3x3 四邻域）实测：

- **原掩膜** — 像素：216748；相对面积：100.00%；对原 IoU：1.0000
- **腐蚀 1** — 像素：209362；相对面积：96.59%；对原 IoU：0.9659；耗时：49 ms
- **膨胀 1** — 像素：223671；相对面积：103.19%；对原 IoU：0.9690；耗时：49 ms
- **开运算** — 像素：216233；相对面积：99.76%；对原 IoU：0.9976；耗时：50 ms
- **闭运算** — 像素：217465；相对面积：100.33%；对原 IoU：0.9966；耗时：47 ms

- 单次腐蚀/膨胀各改 3~4% 面积、IoU 掉到 0.96~0.97，**不适合当默认清洗**；
  开运算面积回到 99.76% 而 IoU 仍 0.9976，是「去毛刺不改形」的默认选择；
  闭运算面积 +0.33%、IoU 0.9966，专治针孔。
- 腐蚀/膨胀都不是幂等的「微调」，连做两次会继续掉面积；只做一轮、且用开/闭组合。
- `_334` 染色：同一掩膜按 25/50/75/100% 叠 `#39D0FF`，**掩膜内平均色差**分别是
  24.5 / 48.9 / 73.4 / 97.8（峰值 43.3 / 86.7 / 130.0 / 173.3）。
  用亮度差衡量会失真——这张图掩膜内本来就亮，100% 染色亮度只 +17.8，
  看上去「变化不大」，而色差已经 97.8。**衡量 overlay 破坏程度要用 RGB 平均绝对差，
  不要用亮度差。**
- `_333` 轻量 SVG：同一掩膜 0.50 px → 4392 顶点 / 52570 B / 重栅格 IoU 0.9773；
  1.00 px → 1772 顶点 / 21553 B（41%）/ IoU 0.9751。**体积砍到四成，IoU 只掉 0.0022**，
  轻量档是可以直接交付的默认值。
## 25. 标注框/多边形画完再下采样，1 px 线会被吃掉（2026-12-07）

`_336` 第一版把「掩膜 + 红框 + 黄多边形」按 1/2 采样拼成对照图，结果框线和多边形
大量消失：只采偶数行偶数列，1 px 宽的线有一半直接落在奇数像素上被丢掉，
看起来像「没画出来」。

规则：
1. 任何 1 px 的标注线（bbox、多边形、十字准星）都要**在最终分辨率上画**，
   先把图缩到目标尺寸，再画线；不要先画再缩。
2. 掩膜底图不要用纯白填充再叠黄色多边形，颜色太接近看不见；
   底图用深色（如 `RColor(46,92,130)`），线用高对比色（红 `#FF4040`、黄 `#FFD154`）。
3. 拼图直接按原分辨率并排（904x600 两张 → 1820x600），界面 `FitDrawPicture`
   会负责缩放显示，不需要提前降采样，文件大一点但看得清。

`_336` 自检口径（同一掩膜，person 216748 px）：
bbox [2,10,852,590]、填充率 0.4312、外环 1381 点、多边形面积比 1.0007，
YOLO `0 0.473451 0.508333 0.942478 0.983333` 反解 IoU 1.0000，6/6 PASS。
**注意 `stats.Vertices` 是含孔洞的总点数（2637），外环只有 `loop.Count`（1381）；
报告里两者不要混用，否则读者会以为丢了一半点。**

## 26. 低阈值点提示的掩膜是「碎」的：几何必然失败，先数连通块再谈多边形（2026-12-07）

`_337` 用点 (0.62,0.42) / 阈值 0.25 拿两个候选，掩膜面积 225499 / 18699 px 都对，
`Sam3_Binary_From_Mask(...).ValueSum(True)` 也完全对得上，但
`Sam3_Geometry_From_Mask` 两个实例都返回 false，`stats.Mask_Px` 停在 -1。

根因不是二值化，而是**掩膜本身就是几十块碎片**：用 4 邻域 BFS 数连通块，
候选 0 有 **58 个连通块**、候选 1 有 **14 个**。`T2DPolygonGraph.Surround`
只能表达「唯一外环 + 孔洞」，多连通块没有唯一外环，所以 Library 直接拒绝。

结论与口径：
1. 点提示（尤其低阈值）得到的掩膜，出口应该是 **bbox 级标签**；多边形只在
   `Blob_Count = 1` 时写，`COCO segmentation` 允许 `[]`，这不是缺陷而是事实。
2. 需要干净掩膜时换**文本提示**（`_338` 用 `person` / 0.50，一次拿一个主体，
   面积 216748 px），或者用 bbox 提示。
3. 任何「几何失败」的排查顺序：先 `PixelSum` 确认像素对 → 再数连通块 →
   最后才怀疑 `Reduce/Noise` 参数。跳过前两步会白改半天参数。

## 27. 抠图交付物必须回读校验 alpha，PNG 保存还有 RGBA 通道（2026-12-07）

`_338` 出四个文件：`matte.png`（黑白）、`cutout.png`（RGBA）、`on_green.png`、
`on_white.png`。Z 光栅库的 `SaveToPNGFile` 是 **rgba32**，透明能存住；
但 RGB24 路径（`SaveToPNG24File`）会把 alpha 丢掉，看起来「抠图没生效」。

做法与实测：
1. 像素值直接按 `$AARRGGBB` 组装（`(A shl 24) or (R shl 16) or (G shl 8) or B`），
   不要依赖 `RColor` 的 alpha 默认值。
2. 存完**从磁盘读回来**校验：掩膜内 alpha=255（本例 (420,296) → 255），
   掩膜外 alpha=0（(2,2) → 0）。9/9 PASS，这比肉眼看白底图靠得住。
3. 文本提示的掩膜也有碎块与孔洞：`_338` 清掉 35 个碎块（180 px）、
   填补 147 个内部小孔洞（2629 px）后，绿幕底才没有绿色麻点。
4. 清碎块用 4 邻域 BFS + 面积阈值；补孔洞只补**不接触画面边界**的背景连通块，
   否则会把人物外侧背景整片填满。

## 28. 标签文件能不能用，靠 200 ms 的回读对账，不靠肉眼（2026-12-07）

`_339` 完全不起推理：读 `_337` 写的 `yolo_multi.txt` + `coco_multi.json`，
把归一化中心框反解回像素（`px = cx*W - w/2`），再和 COCO 的 `bbox` 逐个算 IoU。

实测：2 个目标，YOLO `[0,0,850,600]` / `[531,171,238,198]` 与 COCO 完全一致，
IoU 1.0000 / 1.0000，6/6 PASS，总耗时 204~267 ms。

规则：
1. 写标签的下一步永远做一次回读，宽高写反、坐标没归一化、类别 id 偏移
   都会以 IoU 塌陷的形式立刻暴露。
2. 回读图（`review.png`）把框画回原图并**每个目标一色**，比纯数字更快看出
   框跑偏；线宽 3 px，避免被缩放吃掉（见 §25）。
3. 这类纯文件型 demo 不需要探测服务，窗口打开即可跑，`--auto` 秒退，
   适合挂进无人值守回归。

## 29. 服务默认端点必须等于客户端默认端点，否则双击永远连不上（2026-12-07）

原来的口径是：`listen` 缺省 `0.0.0.0`、`host` 缺省 `127.0.0.1:32768`，
而 `Z.Sam3.Runtime` 的 `C_Sam3_Service_Profile` 是 `ipc:sam3_svc`。
两边不一致，所以必须每次手敲
`sam3_service.exe sam3_model.gguf ipc:sam3_svc ipc:sam3_svc --cpu`，
双击 exe 的默认实例永远连不上 demo —— 这不是 bug，是两个缺省值各走各的。

改法（`sam3_service_lf/src/sam3_service.cpp`）：
1. 三个位置参数全给缺省值，且与服务端/客户端共用的 profile 对齐：
   `sam3_model.gguf` / `listen = ipc:sam3_svc` / `host = ipc:sam3_svc`。
2. `--cpu` 不再必须：`prefer_gpu` 保持 true，`GgufModel::load` 在没有加速器时
   自动落 `GGML_BACKEND_DEVICE_TYPE_CPU`，CPU 版构建也能双击直接跑。
3. 想走 TCP 仍然可以显式传 `127.0.0.1:32768`，客户端设 `SAM3_ENDPOINT` 即可，
   默认路径不依赖任何环境变量。

本机重编（机器上原来没有 vcpkg / 预编译 zlib，`build-cpu` 的 cache 还带着
原机器的绝对路径，直接 `cmake --build` 会报 CMakeCache 目录不一致）：
1. zlib 静态库自己编一份，**必须用 `/MD` 与主工程一致**，否则
   `LINK : warning LNK4098: defaultlib 'LIBCMT' conflicts`：
   `cl /c /O2 /MD ... adler32.c crc32.c deflate.c inflate.c infback.c inffast.c
   inftrees.c trees.c zutil.c compress.c uncompr.c gzclose.c gzlib.c gzread.c gzwrite.c`
   再 `lib /out:zlib.lib *.obj`（产物 `zlib_static\lib\zlib.lib`）。
2. 新建构建目录，显式喂 zlib 路径，别碰旧 cache：
   `cmake -S . -B build-svc-local -G "Visual Studio 17 2022" -A x64
   -DCMAKE_CONFIGURATION_TYPES=Release -DSAM3CPP_ENABLE_CUDA=OFF
   -DSAM3CPP_BUILD_PYTHON=OFF -DZLIB_INCLUDE_DIR=.../zlib_static/include
   -DZLIB_LIBRARY=.../zlib_static/lib/zlib.lib`
3. `cmake --build build-svc-local --config Release --target sam3_service --parallel 12`
   （CPU 版约 2~3 分钟，产物 1,665,536 B）。

验收（2026-12-07，无参启动 pid 3840）：
`[service] prepare_service listen=ipc:sam3_svc host=ipc:sam3_svc` →
demo `_330_Sam3_Api_Smoke --auto` 六项全 PASS（info 100 ms、文本 83.4 s、
点 68.1 s、框 131.9 s、rich 68.4 s、geometry 311 ms，总计 352.2 s），
探测行直接点名 `本机 sam3_service 进程 pid 3840`，说明双击实例被 demo 认到了。

**CUDA 版要同样处理**：源码缺省已改，CUDA 构建重新编一次就同步；
本次只重编并实测了 CPU 版（用户自测 GPU），交付说明保留「CUDA 未在真卡验证」。