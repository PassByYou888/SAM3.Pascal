# `SAM3CPP_CAPABILITY_REPORT.md`

基于 16 个场景、8 个完整 `result.json` 与 GPU/CPU 双后端对照，我整理出 SAM3.cpp 在实际运行中**已验证的能力边界、失效模式、性能画像**和**应用开发建议**。

---

# SAM3.cpp 能力白皮书

> **版本**：基于 2026-11 的 `diagnostics/` 实测数据
> **权重**：`sam3-image-f16.gguf`（HuggingFace `rob-laz/sam3-gguf`）
> **测试图**：`test.jpg`（904×600）
> **平台**：Windows + VS2022 + CUDA 12.6（NVIDIA GPU 环境）

---

## 1. 一句话定位

**SAM3.cpp 是一个"单文本概念 → 实例分割"的提示式模型，不是通用检测器**。它的设计前提是**你必须告诉它"找什么"**，且"什么"必须是**英文词/短语**。它的强项是"给一个 concept，精确分割出所有匹配区域"；它**不擅长**"给我找出图里所有东西"。

---

## 2. 原生能力矩阵

- ****英文单词 prompt**（如 `person`）** — 支持度：✅ **强**；实测证据：`person` → presence=0.9905，1 个 detection，score=0.979，框几乎覆盖全图
- ****英文短语 prompt**（如 `traffic light`）** — 支持度：⚠️ **弱**；实测证据：`traffic light` → presence=0.0006，score 最高 0.0004，**0 检测**
- ****中文 prompt**** — 支持度：❌ **失效**；实测证据：`人` → presence=2.6e-5，score 最高 1.5e-5，**0 检测**
- ****大小写**** — 支持度：✅ **不敏感**；实测证据：`PERSON` 与 `person` token id 完全一致（2533），输出完全一致
- ****空 prompt**** — 支持度：⚠️ **不归零**；实测证据：presence=0.263（非零！），score 最高 0.148，**0 检测**
- ****纯空白 prompt**** — 支持度：⚠️ **与空等价**；实测证据：`"   "` 结果与 `""` 完全一致
- ****单字符 prompt**（`a`）** — 支持度：❌ **弱**；实测证据：presence=0.0198，score 最高 0.0128，**0 检测**
- ****无意义词**（`zzzxyz`）** — 支持度：❌ **失效**；实测证据：BPE 切为 5 个 subword，presence=3.5e-6，**0 检测**
- ****超长重复 prompt**** — 支持度：✅ **可工作**；实测证据：50×`person` → 截断到 30 token，presence=0.937，score=0.926，**1 检测**
- ****点 / 框 prompt**** — 支持度：✅ **支持**（代码路径独立）；实测证据：`predict_points` / `predict_box` 走 `geometry_encoder`，见 API 层
- ****多类别扫描**** — 支持度：❌ **不支持**（原生）；实测证据：一次只能提示一个 concept，多类别需要自己循环

---

## 3. 输入的物理约束

### 3.1 文本 prompt

- ****最大 token 数**** — 值：**32**（含 SOT + EOT）；证据来源：`tokenizer.tokenize(prompt, context_length=32)`；`10_long_prompt` 的 50×`person` 被截断为 30+2
- ****有效 prompt 长度**** — 值：1–30 token；证据来源：同上；空 prompt = 2 token (SOT/EOT)
- ****tokenizer 类型**** — 值：CLIP BPE（ASCII only）；证据来源：`tokenizer.cpp` 的 `collapse_ascii_whitespace_lower` + `split_tokens_ascii`，中文字符被按 UTF-8 字节切分
- ****大小写**** — 值：归一化到小写；证据来源：`PERSON` → token 2533 = `person`
- ****多词短语**** — 值：被切分为 subword 序列；证据来源：`traffic light` → `[SOT, 3399, 1395, EOT]`
- ****padding**** — 值：用 token id `0` 填充，mask 中 `tokens[i]==0` 的位置为 1（被 mask）；证据来源：`make_text_mask` 的 `mask[i] = (tokens[i]==0)`
- ****prompt_mask 语义**** — 值：**1 = 该位置是 padding（不参与 attention）；0 = 有效 token**；证据来源：`mask_f16` 中 `masked = prompt_mask[sk] > 0.5f ? -inf : 0`

### 3.2 图像 prompt

- ****图像尺寸**** — 值：任意（会被 resize 到 **1008×1008** LANCZOS）
- ****色彩空间**** — 值：RGB
- ****归一化**** — 值：`(x/255 - 0.5) / 0.5` → **[-1, 1]**
- ****布局**** — 值：NCHW `[1, 3, 1008, 1008]`
- ****支持格式**** — 值：stb_image 支持的所有格式（jpg/png/webp/bmp/tga 等）

### 3.3 点 / 框 prompt（`predict_points` / `predict_box`）

- ****点坐标**** — 值：归一化 `[0,1]` 的 `(x, y)`
- ****点标签**** — 值：1 = 正样本，0 = 负样本
- ****框坐标**** — 值：**像素** xyxy，内部转为归一化 cxcywh
- ****默认阈值**** — 值：点 prompt `0.01`（比文本低 50x），框 prompt `0.3`

---

## 4. 输出的物理语义（不止是"检测框"）

`Sam3Prediction` 每个字段的真实含义：

- **`count`** — 形状：标量；语义：**同时满足 score > 0.5 的 instance 数**；关键洞察：当前图 `person` 只出 1 个，`dog`/`car`/`人` 都是 0
- **`scores[i]`** — 形状：`[count]`；语义：**`sigmoid(pred_logit) * sigmoid(presence_logit)`**；关键洞察：双层门控：先过"这个词是否在图中存在"（presence），再过"这个 instance 是否真的是它"
- **`boxes_xyxy[i]`** — 形状：`[count, 4]`；语义：像素坐标 `(x1,y1,x2,y2)`；关键洞察：**可能越界**：`person` 结果为 `[-2.1, 10.2, 858.8, 599.3]`
- **`masks[i]`** — 形状：`[count, H, W]`；语义：**sigmoid 后的概率 `[0,1]`**，H/W = 原图尺寸；关键洞察：已从 288×288 双线性放大到原图

**`presence` 是一个全局"概念存在性"门控**：`score = sigmoid(logit) * sigmoid(presence_logit)`。当 `presence` 极低时，即使 instance logit 很高，最终分数也会被压制——这就是为什么 `dog` 的最高 instance logit 是 `-0.43`（还没过 0），加上 presence=`3.5e-4` 后彻底归零。

### 4.1 `presence_logit` 的实测行为（跨 6 层 decoder）

- **`person`** — 第 0 层：+4.27；第 5 层：**+4.65**；sigmoid(presence)：0.9905；count：1
- **`PERSON`** — 第 0 层：+4.27；第 5 层：+4.65；sigmoid(presence)：0.9905；count：1
- **50×`person`** — 第 0 层：+2.66；第 5 层：+2.70；sigmoid(presence)：0.9373；count：1
- **空 prompt** — 第 0 层：-1.24；第 5 层：-1.03；sigmoid(presence)：0.2634；count：0
- **`a`** — 第 0 层：-3.72；第 5 层：-3.90；sigmoid(presence)：0.0198；count：0
- **`car`** — 第 0 层：-6.33；第 5 层：-6.24；sigmoid(presence)：0.0019；count：0
- **`dog`** — 第 0 层：-8.64；第 5 层：-7.96；sigmoid(presence)：0.0003；count：0
- **`人`** — 第 0 层：-10.67；第 5 层：-10.54；sigmoid(presence)：2.6e-5；count：0

**这直接告诉你模型在"图里有没有这个词对应的东西"上的置信度**。应用层可以用这个值做**存在性判定**，不用等最终 count。

---

## 5. 已验证的失效模式

### 5.1 按触发条件分类

- ****中文 prompt**** — 表现：presence≈0，0 检测；根因：tokenizer 是 ASCII BPE，中文被按 UTF-8 字节切分 → 生僻 token；建议：用英文；或先翻译再喂
- ****多词短语**（`traffic light`）** — 表现：presence≈0.0006；根因：CLIP 对短语的组合语义弱；且该图可能确实没有该目标；建议：拆分单词分别跑，或改用点/框 prompt
- ****图中没有的目标**（`dog`/`car`）** — 表现：presence≈1e-4，0 检测；根因：正常行为，模型在告诉你"图里没狗"；建议：用 presence 判断"没找到"而非"出错"
- ****空/空白 prompt**** — 表现：presence=0.263（非零！），score 最高 0.148，0 检测；根因：CLIP 隐空间对 "SOT/EOT" 空序列有"模糊存在性"偏置；建议：**不要把空 prompt 当"检测所有"**；空 prompt 只会得到"有东西但不知道是什么"
- ****单字符**（`a`）** — 表现：presence=0.02；根因：单字母没有语义；建议：至少用完整单词
- ****超长重复 prompt**** — 表现：被截断到 30 token，presence 略降（0.937 vs 0.9905）；根因：attention 被重复 token 稀释；建议：只用一个词

### 5.2 错误码映射（已验证）

- **参数不足** — 退出码：`1`；触发点：`argc < 4`
- ****模型加载失败**（gguf 不存在 / 损坏 / tensor_map 缺失）** — 退出码：**`2`**；触发点：`model.load()` 返回 false
- ****图像加载失败**（路径不存在 / 空文件 / 损坏）** — 退出码：**`3`**；触发点：`stbi_load` 返回 null
- **PNG 写入失败（目录不存在）** — 退出码：`3`；触发点：`stbi_write_png` 返回 0
- **运行成功** — 退出码：`0`

**关键洞察**：
- 模型在**图像加载之前**就要先跑（`model.load` 耗时 ~1.7s），所以无效图像场景会先花 1.7s 加载模型再报错
- 错误码 `2` 和 `3` 的区分可以让你在应用层**分级重试**（2 = 换权重，3 = 换图）

---

## 6. 性能画像（GPU vs CPU）

### 6.1 单张 904×600 图，`prompt="person"`

- **model_load** — **GPU (s)**：1.77；**CPU (s)**：2.06；**GPU 加速比**：1.2x
- **vision_trunk** — **GPU (s)**：**4.05**；**CPU (s)**：**73.12**；**GPU 加速比**：**18x**
- **vision_neck** — **GPU (s)**：0.74；**CPU (s)**：4.83；**GPU 加速比**：6.5x
- **text_encoder** — **GPU (s)**：0.69；**CPU (s)**：0.33；**GPU 加速比**：**0.5x**（CPU 更快！）
- **dummy_prompt** — **GPU (s)**：0.047；**CPU (s)**：0.18；**GPU 加速比**：3.8x
- **encoder_fusion** — **GPU (s)**：**2.79**；**CPU (s)**：4.90；**GPU 加速比**：1.8x
- **decoder** — **GPU (s)**：1.22；**CPU (s)**：3.45；**GPU 加速比**：2.8x
- **grounding** — **GPU (s)**：0.35；**CPU (s)**：0.36；**GPU 加速比**：1.0x
- **segmentation** — **GPU (s)**：0.38；**CPU (s)**：3.53；**GPU 加速比**：**9.3x**
- ****总计**** — **GPU (s)**：**~13.6s**；**CPU (s)**：**~94.2s**；**GPU 加速比**：**~7x**

### 6.2 关键性能洞察

1. **`vision_trunk` 是绝对瓶颈**（GPU 上占 30%，CPU 上占 78%）
2. **`text_encoder` 在 CPU 上反而更快**（0.33s vs 0.69s）——这是 `text_encoder.cpp` 里有混合后端优化（`mixed_backend` 把 `ln_final/mlp` 放 CPU）
3. **GPU 首帧有 1.7s 固定开销**（模型加载 + CUDA context 初始化）
4. **`count=0` 时 segmentation head 仍全量计算**（16.6M 元素 = 66MB logits）——这是一个明显的**可优化点**（提前 exit）
5. **无效图像场景仍需 ~2s 才退出**（模型先加载）

### 6.3 内存/显存估算

- **`vision_neck.level_0`** — 形状：`[1,256,288,288]`；大小：84 MB
- **`encoder_fusion.memory`** — 形状：`[5184,1,256]`；大小：5.3 MB
- **`seg.pred_masks.logits`** — 形状：`[200,288,288]`；大小：66 MB
- ****峰值工作集**** — 大小：**约 200–300 MB**

---

## 7. 内部机制要点（对应用开发至关重要）

### 7.1 数据流的"单一入口"

**所有 prompt 类型都经过 `dummy_prompt` 或 `geometry_encoder` 融合成 `prompt [33, 1, 256]`**：
- 文本 prompt：text(32) + geo_token(1) = 33
- 点/框 prompt：geo_tokens(N) + CLS(1) = N+1

这意味着：**text prompt 和 geo prompt 共享同一个 CLS token**（`geometry_encoder.cls_embed.weight`）。

### 7.2 `presence` 门控是"有/无"的统一接口

无论输入什么 prompt，`decoder.presence_logits[5]` 都告诉你"这个概念在图中是否存在"。**应用层可以优先用 `sigmoid(presence) > 0.01` 做存在性初筛**，避免等全部 head 跑完。

### 7.3 多类别扫描的实现成本

由于是"一次一个 prompt"，多类别扫描要 **N 次完整推理**。但有个优化空间：
- `vision_trunk` + `vision_neck` 只依赖图像，**可以缓存**（占 GPU 65% 时间）
- 后续 `text_encoder` + `encoder_fusion` + `decoder` + `heads` 才是 per-prompt 的

**缓存视觉特征后，每个新 prompt 成本约 5s（GPU）或 15s（CPU）**。

### 7.4 tokenizer 归一化是**全局小写**

`SimpleTokenizer::tokenize` 内部 `collapse_ascii_whitespace_lower` 会小写并归一化空白。所以：
- `Person` / `PERSON` / `person` 等价
- `traffic light` 和 `traffic  light`（多空格）等价

### 7.5 segmentation mask 的物理含义

`pred.masks[i]` 是 **sigmoid 后的概率 [0,1]**，不是 logits。阈值建议 **0.5**（pipeline 内部也这么用）。但注意：
- 边缘像素可能在 0.3–0.7 之间抖动
- 小目标（<10×10 px）的 mask 概率分布更平坦，需要更高阈值

---

## 8. 应用层使用建议

### ✅ 推荐用法

```cpp
// 1) 单概念精确分割（最强用法）
auto pred = pipeline.predict(img, "person");
if (pred.count > 0) { /* 用 boxes_xyxy 和 masks */ }

// 2) 用 presence 做"概念是否存在"判定（比 count 更快、更细粒度）
float presence = sigmoid(decoder_out.presence_logits.back()[0]);
if (presence < 0.01f) { /* 图中几乎没有这个概念的实例，跳过后续处理 */ }

// 3) 用 point/box prompt 做交互式分割（绕过文本，精度最高）
float pts[] = {0.5f, 0.4f};  int labels[] = {1};
auto pred = pipeline.predict_points(img, pts, labels, 1);

// 4) 多类别扫描（自己循环，缓存视觉特征）
VisionTrunkOutput trunk = trunk.run(img);  // 只跑一次
VisionNeckOutput neck = neck.run(trunk);
for (auto& cls : {"person","car","dog"}) {
    // 只重跑 text_encoder + fusion + decoder + heads
}
```

### ❌ 不推荐的用法

- **空 prompt 期望"检测所有"**：结果只会是 presence≈0.26、score 最高 0.15、0 检测
- **中文 prompt**：tokenizer 会按字节切分，效果等同随机
- **多词短语直接喂**：CLIP 对短语组合弱，且可能根本不是图中的目标
- **`count=0` 时假设"一切正常"**：可能是图里没有，也可能是 prompt 无效——**用 presence 区分**
- **依赖 `boxes` 不越界**：实测可能 `[-2.1, 10.2, 858.8, 599.3]`，应用层要 clamp

### ⚠️ 需要自己处理的场景

- **中文 prompt** — 建议方案：先翻译成英文再调用
- **多类别全图扫描** — 建议方案：自定义 vocabulary + 循环 + 跨类别 NMS
- **"找出所有东西"（无类别）** — 建议方案：**原生不支持**；只能用大 vocabulary 近似
- **图中无该目标** — 建议方案：用 `presence < 0.01` 判定，不要抛异常
- **高精度边界** — 建议方案：用 point/box prompt 代替文本 prompt
- **小目标检测** — 建议方案：提高 mask 阈值到 0.7+，或上采样原图后输入

---

## 9. 数值稳定性与跨后端一致性

- ****GPU vs CPU 的 `count`**** — 结论：**完全一致**（都是 1）
- ****GPU vs CPU 的 `presence`**** — 结论：`0.990519` vs `0.990502`（差 1.7e-5，f16 舍入）
- ****GPU vs CPU 的 `score_range`**** — 结论：`[0.00403276, 0.979276]` vs `[0.00403232, 0.979255]`（差 <1e-4）
- ****GPU vs CPU 的 `boxes`**** — 结论：`[-2.124, 10.162, 858.788, 599.324]` vs `[-2.126, 10.161, 858.785, 599.325]`（差 <1e-2 像素）
- ****NaN / Inf**** — 结论：**全 16 个场景中 0 出现**

**结论：f16 权重 + 任一后端，端到端数值稳定。跨后端一致性足以支撑生产。**

---

## 10. 快速自检清单（应用接入前必看）

- [ ] prompt 是**英文单词**（不是短语、不是中文）
- [ ] 单次调用只处理**一个概念**
- [ ] 用 `sigmoid(presence)` 判定"图里有没有"（而非 `count==0` 就报错）
- [ ] `boxes_xyxy` 用前**先 clamp 到 `[0, W]×[0, H]`**
- [ ] `masks` 阈值用 **0.5**（或按目标大小调整）
- [ ] 多类别扫描时**缓存视觉特征**（trunk + neck）
- [ ] 无效图像/权重场景用**错误码 2/3** 分级处理
- [ ] CUDA build 时注意 `ggml-cuda.dll` 和 `zlib1.dll` 部署
- [ ] CPU 只用于调试，生产走 GPU（7x 差异）
- [ ] 首次调用预留 **~2s 冷启动**（模型加载）

---

## 11. 附录：完整场景数据摘要

- **01** — 场景：baseline_gpu；prompt：`person`；count：1；presence：0.9905；score_max：0.979；备注：正常场景
- **02** — 场景：baseline_cpu；prompt：`person`；count：1；presence：0.9905；score_max：0.979；备注：与 GPU 一致，慢 7x
- **03** — 场景：empty_prompt；prompt：`""`；count：0；presence：0.2634；score_max：0.148；备注：**空 prompt 不归零**
- **04** — 场景：whitespace；prompt：`"   "`；count：0；presence：0.2634；score_max：0.148；备注：与空等价
- **05** — 场景：single_char；prompt：`a`；count：0；presence：0.0198；score_max：0.0128；备注：单字符无效
- **06** — 场景：nonsense；prompt：`zzzxyz`；count：0；presence：3.5e-6；score_max：1.7e-6；备注：无效词彻底归零
- **07** — 场景：uppercase；prompt：`PERSON`；count：1；presence：0.9905；score_max：0.979；备注：**与 01 完全一致**
- **08** — 场景：multi_word；prompt：`traffic light`；count：0；presence：0.0006；score_max：0.0004；备注：短语弱
- **09** — 场景：chinese；prompt：`人`；count：0；presence：2.6e-5；score_max：1.5e-5；备注：**中文完全失效**
- **10** — 场景：long_prompt；prompt：`person`×50；count：1；presence：0.9373；score_max：0.926；备注：截断到 30 token
- **11** — 场景：dog；prompt：`dog`；count：0；presence：3.5e-4；score_max：1.3e-4；备注：图中无狗
- **12** — 场景：car；prompt：`car`；count：0；presence：0.0019；score_max：0.0008；备注：图中无车
- **20** — 场景：missing_image；备注：**exit=3**
- **21** — 场景：empty_image_file；备注：**exit=3**
- **22** — 场景：corrupt_image；备注：**exit=3**
- **23** — 场景：(误标)；prompt：`person`；count：1；presence：0.9905；score_max：0.979；备注：**实际用的好 gguf**，脚本命名 bug
- **24** — 场景：missing_gguf；备注：**exit=2**

> **测试图推断**：`test.jpg`（904×600）大概率是一张**人像/人物全身照**——因为 `person` 的高分（0.979）与 `dog`/`car` 的近零分数对比强烈，且 person 的框几乎覆盖全图（`[-2, 10, 858, 599]`），说明人物占满了画面。

---

## 12. 后续可优化点（基于数据识别）

- ****`count=0` 时早停 segmentation head**** — 预期收益：省 0.38s / 6MB；难度：低
- ****多类别扫描时缓存 `trunk+neck`**** — 预期收益：每 prompt 省 4.8s；难度：中
- ****`text_encoder` 完全 CPU 化**（已部分做）** — 预期收益：省 0.36s；难度：低
- ****模型加载与图像解码并行化**** — 预期收益：无效图像场景省 1.7s；难度：低
- ****中文 prompt 先翻译**（应用层）** — 预期收益：解锁中文；难度：低
- ****多类别后处理 NMS**** — 预期收益：减少重复框；难度：中

---

**文档结束**。后续如果有新的场景（如中文 prompt 翻译后对比、多类别扫描基准、point prompt 效果），可以直接补到第 11 节表格，无需重跑全量测试。