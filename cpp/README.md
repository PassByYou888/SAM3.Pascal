# sam3.cpp

C++ / ggml inference engine for **SAM 3** (Segment Anything Model 3). Runs on Metal, CUDA, Vulkan, and CPU.

## Quickstart

```bash
# Build
cmake -S . -B build && cmake --build build -j

# Run (auto-downloads weights from HuggingFace on first use, no extra deps)
python3 -c "
import sam3cpp
model = sam3cpp.Sam3Model('hf://rob-laz/sam3-gguf/sam3-image-f16.gguf')
pred = model.predict('photo.jpg', 'person')
print(f'{pred.count} detections')
"
```

Or use the CLI tools directly with a local GGUF:

```bash
./build/sam3-vision-trunk models/sam3-image-f16.gguf image.jpg output_prefix
```

## Pre-trained Weights

Available on HuggingFace: [rob-laz/sam3-gguf](https://huggingface.co/rob-laz/sam3-gguf)

**ModelScope mirror (国内推荐)**: [PassByYou888/sam3-gguf](https://www.modelscope.cn/models/PassByYou888/sam3-gguf)
— byte-identical weights (SHA256 verified), see [MODELS.md](MODELS.md) for the full file list and
offline layout.

- **[`sam3-image-f32.gguf`](https://huggingface.co/rob-laz/sam3-gguf/resolve/main/sam3-image-f32.gguf)** — Size：3.2 GB；Inference (M4 Max)：3.5s
- **[`sam3-image-f16.gguf`](https://huggingface.co/rob-laz/sam3-gguf/resolve/main/sam3-image-f16.gguf)** — Size：1.7 GB；Inference (M4 Max)：3.5s
- **[`sam3-image-q8_0.gguf`](https://huggingface.co/rob-laz/sam3-gguf/resolve/main/sam3-image-q8_0.gguf)** — Size：1.0 GB；Inference (M4 Max)：3.2s

Download from ModelScope with the bundled stdlib-only script (断点续传 + SHA256 校验, default `f16` → `gguf/`):

```powershell
python scripts\fetch_models.py                     # f16
python scripts\fetch_models.py --variant all       # f16 + f32 + q8_0
python scripts\fetch_models.py --variant all --check
```

Or directly:

```bash
modelscope download --model PassByYou888/sam3-gguf --local_dir ./gguf
```

The Python binding accepts `hf://rob-laz/sam3-gguf/<filename>` paths and will download + cache automatically (no extra dependencies — uses stdlib `urllib`).

Based on [SAM 3](https://github.com/facebookresearch/sam3) by Meta FAIR.

## Architecture

- **Vision backbone**: 32-layer ViT with windowed + global attention (1008x1008 input)
- **Text encoder**: CLIP-based language backbone
- **Encoder fusion**: 6-layer transformer with self + cross-attention
- **Decoder**: 6-layer transformer decoder with iterative box refinement
- **Heads**: Grounding head (detection) + segmentation head (masks)

## Building

```bash
cmake -S . -B build
cmake --build build -j
```

Metal is enabled by default on macOS. All other GPU backends are disabled but can be toggled via CMake options.

### Release only

Builds are Release unless you explicitly ask otherwise. The root `CMakeLists.txt`
pins `CMAKE_CONFIGURATION_TYPES` to `Release` for multi-config generators
(Visual Studio, Xcode) and defaults `CMAKE_BUILD_TYPE` to `Release` for
single-config ones, because Visual Studio otherwise opens on — and builds —
`Debug`:

```bash
cmake -S . -B build -DSAM3CPP_ALLOW_DEBUG_CONFIG=ON   # opt back in to Debug
```

The four PowerShell entry points follow the same rule, so the command line and
the IDE cannot drift apart:

- **`build_cpu.ps1` / `build_cuda.ps1`** — Result：`<build>\Release\*.exe`, `-Configuration Debug` only works together with `-AllowDebug`
- **`sam3_service_lf\build_service.ps1`** — Result：`<build>\Release\sam3_service.exe`, `-Config` is forced to Release
- **`generate_vs_cpu.ps1` / `generate_vs_cuda.ps1`** — Result：the generated `.sln` contains the **Release** configuration only

An existing build tree keeps the configuration list it was configured with;
delete it (or run the script with `-Clean`) once to drop `Debug` for good.

Because `Debug` no longer exists, a bare `cmake --build <dir>` on a Visual
Studio tree stops with `MSB8013 ... Debug|x64` — that is the guard working, not
a broken tree. Always pass the configuration, exactly as the scripts do:

```powershell
cmake --build build-cpu --config Release --parallel
```

## Python Binding

```bash
uv pip install pybind11 scikit-build-core
uv pip install -e bindings/python

python3 -c "
import sam3cpp

# Auto-download F16 weights from HuggingFace
model = sam3cpp.Sam3Model('hf://rob-laz/sam3-gguf/sam3-image-f16.gguf')
pred = model.predict('photo.jpg', 'person')

# pred.scores, pred.boxes_xyxy, pred.masks are numpy arrays
for i in range(pred.count):
    print(f'score={pred.scores[i]:.3f} box={pred.boxes_xyxy[i]}')

# Overlay visualization
overlay = sam3cpp.draw_overlay('photo.jpg', pred, mask_index=0)
overlay.save('output.png')
"
```

## Rust Binding

```bash
cd bindings/rust
cargo build --example predict
cargo run --example predict
```

## CLI Tools

- **`sam3-inspect`** — Description：Report model metadata and tensor inventory
- **`sam3-vision-trunk`** — Description：Run the ViT backbone on an image
- **`sam3-call-image`** — Description：Produce the FPN pyramid from a trunk tensor
- **`sam3-text-encode`** — Description：Encode text tokens
- **`sam3-encoder-fusion`** — Description：Run the encoder fusion transformer
- **`sam3-decoder`** — Description：Run the decoder with box refinement
- **`sam3-grounding-head`** — Description：Produce detection boxes and logits
- **`sam3-segmentation-head`** — Description：Produce segmentation masks
- **`sam3-profile`** — Description：Run full pipeline with per-stage timing

All tools accept `--cpu` to force CPU execution. Default is GPU.

## Converting Weights

```bash
python3 tools/convert_mlx_sam3_to_gguf.py \
  --input models/mlx-sam3/model.safetensors \
  --index models/mlx-sam3/model.safetensors.index.json \
  --output models/sam3-image-f32.gguf

# Quantize
python3 tools/convert_mlx_sam3_to_gguf.py \
  --input models/mlx-sam3/model.safetensors \
  --index models/mlx-sam3/model.safetensors.index.json \
  --output models/sam3-image-q8_0.gguf \
  --quantize q8_0
```

## Performance

End-to-end pipeline benchmark on Apple M4 Max (1008x1008 input, Metal GPU):

- **Vision trunk (32-layer ViT)** — F32：1.9s；F16：2.1s；Q8_0：1.8s
- **Vision neck (FPN deconv)** — F32：0.4s；F16：0.4s；Q8_0：0.4s
- **Text encoder** — F32：0.2s；F16：0.1s；Q8_0：0.1s
- **Encoder fusion (6-layer)** — F32：0.06s；F16：0.07s；Q8_0：0.06s
- **Decoder + heads** — F32：0.8s；F16：0.8s；Q8_0：0.8s
- ****Total**** — F32：**3.5s**；F16：**3.5s**；Q8_0：**3.2s**

Key GPU optimizations:
- **Vision neck**: transposed convolution decomposed into matmul + pixel shuffle (was 166s with CPU-only `conv_transpose_2d`)
- **Encoder fusion**: flash attention via `ggml_flash_attn_ext` (was 1.8s with materialized O(n²) score matrices)
- **Segmentation head**: group norm with interleaved channels runs on GPU (was 0.6s on CPU)
- **Vision trunk**: window partition/unpartition via reshape+permute (replaces CPU-only `ggml_win_part`)

## LingoFuse service (Windows)

`sam3_service_lf/` hosts the pipeline behind the LingoFuse IPC transport, so
native clients (Pascal, C++, anything with the LingoFuse runtime) can call
`sam3_text_segment` / `sam3_segment` / `sam3_info` without linking the model.

```powershell
cd sam3_service_lf
.\build_service.ps1                 # -> <repo>\build-service\Release\sam3_service.exe
.\build_service.ps1 -Cuda           # CUDA backend instead of CPU
.\build_service.ps1 -Deploy ..\deploy  # stage exe + zlib next to it
```

The target is created by this root CMakeLists (`SAM3CPP_BUILD_SERVICE`, ON by
default) and skipped automatically on non-Windows hosts. It needs nothing the
tree does not already vendor: `include/`, `LF/`, `third_party/ggml/examples` and
the `sam3cpp_static` / `LingoFuse` targets. Runtime files (`sam3_model.gguf`,
`sam3_model.gguf.tensor_map.json`, `sam3_bpe.txt.gz`, `zlib1.dll`) are resolved
next to the executable, never from a hardcoded path.

The service also owns its lifetime: it remembers every LF caller by P2P UID and,
once the last one is gone, waits 5 s and exits (`--idle-exit N` changes the
grace, `--no-auto-exit` disables it). That is what lets a desktop app start the
service on demand and leave no process behind.

See `sam3_service_lf/README.md` for the full CLI and deployment layout.

## License

Apache-2.0
