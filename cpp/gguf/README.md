---
license: apache-2.0
tags:
  - sam3
  - gguf
  - segmentation
  - grounding
  - vision
library_name: ggml
pipeline_tag: image-segmentation
---

# SAM3-GGUF

> **ModelScope 镜像**：<https://www.modelscope.cn/models/PassByYou888/sam3-gguf>（与上游逐字节一致）。
> 国内一键下载：`python scripts\fetch_models.py --variant all`，详见 [../MODELS.md](../MODELS.md)。

GGUF weights for **SAM 3** (Segment Anything Model 3), converted for use with [sam3.cpp](https://github.com/ropoctl/sam3cpp).

## Available Variants

- **`sam3-image-f32.gguf`** — Precision：F32；Size：3.2 GB；Inference (M4 Max)：3.5s
- **`sam3-image-f16.gguf`** — Precision：F16；Size：1.7 GB；Inference (M4 Max)：3.5s
- **`sam3-image-q8_0.gguf`** — Precision：Q8_0；Size：1.0 GB；Inference (M4 Max)：3.2s

## Usage

```python
import sam3cpp

model = sam3cpp.Sam3Model("hf://rob-laz/sam3-gguf/sam3-image-f16.gguf")
pred = model.predict("photo.jpg", "person")
print(f"{pred.count} detections")
```

See [sam3.cpp](https://github.com/ropoctl/sam3cpp) for build instructions and full documentation.

## Conversion

Converted from the original [SAM 3](https://github.com/facebookresearch/sam3) MLX weights using `tools/convert_mlx_sam3_to_gguf.py`.
