# 模型下载（SAM3 GGUF）

本仓库使用的权重来自 **ModelScope 镜像仓库**（与上游 HuggingFace 逐字节一致，SHA256 已核对）：

- ModelScope：<https://www.modelscope.cn/models/PassByYou888/sam3-gguf>
- 上游（HuggingFace）：<https://huggingface.co/rob-laz/sam3-gguf>
- 原始模型：SAM 3（Meta FAIR，<https://github.com/facebookresearch/sam3>），Apache-2.0

下载后的默认位置是本仓库的 `gguf/` 目录（下载后放在这里，已被 .gitignore 忽略）。

## 文件清单

- **`sam3-image-f16.gguf`** — 精度：F16；大小（字节）：1,804,858,464；SHA256：`6696fe6e61c1fa00ca5346362a6e0092ca134cb7d82262a07e4e404aceccc74d`
- **`sam3-image-q8_0.gguf`** — 精度：Q8_0；大小（字节）：1,080,296,608；SHA256：`11b0475c1b1ba78b0ea5f32a3dba25fb2eea612cc26ceaf3ee22cf936b323574`
- **`sam3-image-f32.gguf`** — 精度：F32；大小（字节）：3,393,317,728；SHA256：`124e9cd3dca3e815bb17bdc13bd7762fecc9e0e9b36674751858dc11ee135c0c`

每个 GGUF 还带有张量 sidecar（`GgufModel` 构造时会自动加载同名的 `.tensor_map.json`，缺了它
`sam3_service` 会加载失败）：

- **`<gguf>.tensor_map.json`** — f16：✓；f32：✓；q8_0：✓；作用：张量别名表：短名 ↔ 可读原名
- **`<gguf>.tensor_info.json`** — f16：✓；q8_0：✓；作用：张量清单
- **`<gguf>.quant_report.json`** — f16：✓；q8_0：✓；作用：量化报告

## 一键下载（推荐）

`scripts/fetch_models.py` 只用 Python 标准库（不需要 `modelscope` SDK），带断点续传、
`.part` 临时文件、失败重试 3 次，下载后自动校验 GGUF 的 SHA256。

```powershell
cd <repo>/cpp

# 只下 F16（默认，1.8 GB，够日常和 sam3_service 用）
python scripts\fetch_models.py

# 三个精度全下
python scripts\fetch_models.py --variant all

# 只下 Q8_0（最省空间）
python scripts\fetch_models.py --variant q8_0 --dest .\models

# 只校验本地文件（存在性 + GGUF SHA256），不下载
python scripts\fetch_models.py --variant all --check
```

参数：

- **`--variant f16|f32|q8_0|all`** — 说明：选精度，默认 `f16`
- **`--dest DIR`** — 说明：目标目录，默认 `<仓库>/gguf`
- **`--repo OWNER/NAME`** — 说明：ModelScope 仓库，默认 `PassByYou888/sam3-gguf`
- **`--rev REV`** — 说明：分支 / 版本，默认 `master`
- **`--force`** — 说明：忽略已有文件重新下载
- **`--check`** — 说明：只校验，不下载

`--check` 正常输出示例：

```
[root] <repo>/cpp/gguf
[ready]   f16                                  sam3-image-f16.gguf  sha256 ok
[ready]   f16                                  sam3-image-f16.gguf.quant_report.json
[ready]   f16                                  sam3-image-f16.gguf.tensor_info.json
[ready]   f16                                  sam3-image-f16.gguf.tensor_map.json
...
[done] all selected variants ready
```

## 其他下载方式

```bash
# modelscope 命令行（pip install modelscope，支持断点续传）
modelscope download --model PassByYou888/sam3-gguf --local_dir ./gguf
modelscope download --model PassByYou888/sam3-gguf sam3-image-f16.gguf --local_dir ./gguf

# Git LFS
git lfs install
git clone https://www.modelscope.cn/PassByYou888/sam3-gguf.git

# Python SDK
from modelscope import snapshot_download
snapshot_download('PassByYou888/sam3-gguf', local_dir='./gguf')
```

## 在代码里使用

Python 绑定直接传本地 GGUF 路径：

```python
import sam3cpp

model = sam3cpp.Sam3Model("gguf/sam3-image-f16.gguf")
pred = model.predict("photo.jpg", "person")
print(f"{pred.count} detections")
```

CLI 工具同理：

```powershell
.\build-cpu\Release\sam3-inspect.exe gguf\sam3-image-f16.gguf
.\build-cpu\Release\sam3-vision-trunk.exe gguf\sam3-image-f16.gguf image.jpg out_prefix
```

### 给 sam3_service 部署

`sam3_service.exe` 在 exe 同目录按固定文件名找资源（见 `sam3_service_lf/README.md`），
把所选精度改成服务要的名字并带上 sidecar：

```
sam3_service.exe
sam3_model.gguf                    <- 复制 sam3-image-f16.gguf（或 q8_0 / f32）
sam3_model.gguf.tensor_map.json    <- 复制 sam3-image-f16.gguf.tensor_map.json（必须）
sam3_bpe.txt.gz                    <- 来自 assets\bpe_simple_vocab_16e6.txt.gz
zlib1.dll                          <- 动态链接 zlib 时需要
```

```powershell
copy gguf\sam3-image-f16.gguf                 <部署目录>\sam3_model.gguf
copy gguf\sam3-image-f16.gguf.tensor_map.json <部署目录>\sam3_model.gguf.tensor_map.json
```

## 离线拷贝

1. 在能上网的机器上跑 `python scripts\fetch_models.py --variant all`，得到完整的 `gguf\` 目录；
2. 把整个 `gguf\` 拷到目标机相同位置（U 盘 / 共享盘均可）；
3. 目标机跑 `python scripts\fetch_models.py --variant all --check`，全部 `[ready]` 即可。

## 许可证

权重沿用上游 Apache-2.0 标注；SAM 3 原始模型来自 Meta FAIR。