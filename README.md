# basalt-linux-ampere

Native **Linux x64** [Basalt](https://github.com/jesdga95/basalt) build and configuration tuned for a single **NVIDIA GeForce RTX 3090 (GA102 · `sm_86` · 24 GB VRAM)** with **64 GB system RAM**, full **text, image, and video vision** support, and the uncensored **Qwen4-35B-A3B-Parasyte** pack.

- **Engine port:** upstream [`jesdga95/basalt`](https://github.com/jesdga95/basalt) `v0.10.0` grafted onto the Ampere fork [`giocom/basalt-3060X2`](https://github.com/giocom/basalt-3060X2) `sm86` line (Mistral 5 base `027c7aa0`), pinned at local commit `e1e10a38e` on branch `sm86-glimmer-rtx3090` (not yet pushed to the fork — no push rights; the prebuilt artifact below is built from it). Includes Muse Glimmer 1.5 (`museglimmer`) with its prompt attention ported from TMA/mbarrier to manual `sm_86` tile staging.
- **Muse Glimmer 1.5:** needs engine commit `428dda100`, the patches in [`patches/sm86-glimmer-rtx3090`](patches/sm86-glimmer-rtx3090) on top of `e1e10a38e`. Text and video run on an RTX 3090 with the first two (`74ca90d07`); the rest add STQ packs. The `v0.10.0-sm86.e1e10a3` prebuilt release does not have them: it fails on any Glimmer prompt over 16 tokens and refuses videos.
- **Muse Glimmer 1.5 STQ-Trellis (`PAIR1`) packs:** upstream's dense STQ support ([#3637](https://github.com/jesdga95/basalt/pull/3637)) backported and ported to `sm_86`, for packs such as [`Temproll/Muse-Glimmer-1.5-30B-Uncensored-STQ-Basalt`](https://huggingface.co/Temproll/Muse-Glimmer-1.5-30B-Uncensored-STQ-Basalt). Each matrix carries its own rate (24 to 64 halfwords a tile, 1.50 to 4.00 bpw). Upstream reads prompts through the MXFP8 tensor cores, which Ampere lacks, so prompts run the exact FP16 path here; decode windows run the same kernels as upstream. The kernels build for `sm_86` and their block decode matches the reference codec on the CPU; run `./scripts/glimmer-gpu-check.sh` to check them on the card.
- **Models compiled (`BASALT_MODELS=all`):** `qwen4exp`, `deepseek41`, `qwen35`, `qwen35moe`, `hy4flash`, `inkling2`, `ernie55`, `gemma4`, `glm5next`, `mistral5`, `museglimmer`.
- **Target pack:** [`Plaguekind/Qwen4-35B-A3B-Parasyte-basalt`](https://huggingface.co/Plaguekind/Qwen4-35B-A3B-Parasyte-basalt) (`Qwen4-35B-A3B-Parasyte.basalt`, 43.14 GiB).

## Prebuilt Install (RTX 3090 `sm_86`)

Prebuilt Linux x64 binaries (`basalt`, `basalt-bench`, `basalt-vision`), the Python server, expert profiles, configs, and helper scripts are published on [GitHub Releases](https://github.com/cicalooo/basalt-linux/releases):

```bash
curl -fsSL https://github.com/cicalooo/basalt-linux/releases/latest/download/install.sh | bash
```

Default install root is `/opt/basalt` (creates `.venv` automatically). Override with `--prefix`:

```bash
curl -fsSL https://github.com/cicalooo/basalt-linux/releases/latest/download/install.sh | bash -s -- --prefix "$HOME/.local/basalt"
```

### Runtime Requirements for Prebuilt Binaries

- **GPU / Driver:** NVIDIA RTX 3090 (`sm_86`, 24 GB VRAM), CUDA **13** driver (580+, tested on `620.73.04`). Blackwell (`sm_120`/`sm_121`) requires upstream [`jesdga95/basalt`](https://github.com/jesdga95/basalt).
- **Shared libraries:** `libcudart.so.13`, `libcublas.so.13`, `libcublasLt.so.13` (CUDA 13 toolkit/runtime), and **glibc 2.44+** (compiled on Arch Linux with CUDA `13.5.37` and GCC `16.2.1`; on older distros, build from source below).
- **Python & Video:** Python 3.12+ (for `basalt serve`), and system FFmpeg 6–9 shared libraries (`libavformat`, `libavcodec`, `libavutil`, `libswscale`) loaded dynamically at runtime via `dlopen`.

---

## 1. Target GPU & Host Architecture

### NVIDIA GeForce RTX 3090 (`sm_86` / GA102)

Upstream `jesdga95/basalt` targets Blackwell (`sm_120` / `sm_121`) exclusively in `cmake/target_arch.cmake`. The RTX 3090 is built on Ampere GA102 (`sm_86`) and has different Tensor Core, memory, and video-decode characteristics:

| Subsystem | RTX 3090 (`sm_86`) Specification | Why It Matters for Basalt |
|---|---|---|
| **Architecture / Die** | Ampere / GA102 (Compute Capability `8.6`) | Requires Ampere-targeted CUDA/PTX (`BASALT_CUDA_CC=86`, `86-real`) |
| **Streaming Multiprocessors** | 82 SMs · 10,496 FP32 CUDA cores | Drives custom dequant/attention/GDN kernels |
| **Tensor Cores** | 328 × 3rd-Gen Tensor Cores | Hardware `mma.sync.aligned.m16n8k16` (FP16/BF16) and `m16n8k32` (INT8); **no hardware FP4 or FP8 Tensor Cores** |
| **VRAM** | 24,576 MiB GDDR6X · 384-bit bus | **~936 GB/s** peak memory bandwidth — governs token generation throughput for active weights & KV |
| **On-Chip Cache / SMEM** | 6 MiB L2 · 100 KiB L1/SMEM per SM (99 KiB max/block) | Sets shared-memory tiling bounds (no Hopper/Blackwell 228 KiB SMEM or TMEM) |
| **Host Interconnect** | PCIe 4.0 ×16 (~31.5 GB/s theoretical) | Caps transfer speed for any cold MoE experts swapped from pinned host RAM |
| **Video Hardware Decode** | 5th-Gen NVDEC | Hardware decode for H.264, HEVC, VP9, and AV1 (`*_cuvid`) alongside FFmpeg |
| **Board Power** | 350 W TDP | Full-card sustained prefill + vision encoding headroom |

### Reference Testing PC

| Component | Host Specification |
|---|---|
| **GPU** | 1× NVIDIA GeForce RTX 3090 (24,576 MiB VRAM, `compute_cap` 8.6) |
| **System RAM** | 64 GB DDR4 |
| **CPU** | Intel Core i9-10850K (10C/20T, **AVX2 only — no AVX-512**) |
| **OS / Driver** | Arch Linux · NVIDIA driver `620.73.04` |
| **Toolchain** | CUDA `13.5.37` (`/opt/cuda/bin/nvcc`) · GCC `16.2.1` (default) · CMake + Ninja |
| **Video Runtime** | System `ffmpeg 9.1` (`libavformat.so.63`, `h264_cuvid`, `hevc_cuvid`, `av1_cuvid`) |

---

## 2. How `sm_86` Executes Basalt Kernels vs. Blackwell (`sm_120`)

Blackwell (`sm_120`) relies on hardware FP4/FP8 Tensor Cores, TMA async bulk tensor copies, and thread-block clusters. The `sm86-rtx3060` port replaces those paths for GA102 without changing the `.basalt` pack format:

1. **Ampere Tensor Core MMA (`m16n8k16` FP16 / `m16n8k32` INT8):** Added across `src/prefill/fp8_gemm.cu`, `src/prefill/q8_gemm.cu`, `src/prefill/fp4_dense.cu`, and `src/prefill/moe_mxfp8.cu`.
2. **NVFP4 Routed Experts via INT8 MMQ (`mmq_nvfp4`):** On `BASALT_CUDA_CC < 100`, prefill and grouped GEMMs route NVFP4 experts through native INT8 Tensor Core MMQ rather than software FP4 emulation, avoiding the ~7× slowdown of emulated FP4.
3. **Host-Spilled Experts (AVX2):** Any routed experts that exceed VRAM stay in pinned 64 GB RAM and execute via Basalt's AVX2 CPU kernels on the i9-10850K (the binary builds both AVX2 and AVX-512 paths and dispatches at runtime; this host uses AVX2).

---

## 3. Model Pack & 24 GB VRAM / 64 GB RAM Memory Budget

### Why `Qwen4-35B-A3B-Parasyte.basalt` (and Why Official `jesdga` Packs Are Refused)

All section sizes below were read directly from each pack's 64 KiB `BASALTMF` v2 header via `scripts/check-pack.py`:

| Section / Component | `Parasyte.basalt` (43.14 GiB) | Where It Lives on 24 GB VRAM / 64 GB RAM *(estimate)* |
|---|---:|---|
| `experts` (NVFP4 v6, 40×256 routed experts) | **16.875 GiB** | **GPU VRAM (`expert-cache: auto`)** — majority fits in 24 GB; any cold tail spills to pinned RAM |
| `gguf` — `per_layer_token_embd` (PLE n-gram table) | **20.266 GiB** | **SSD + 64 GB OS Page Cache** — **never loaded into VRAM**; streamed on demand |
| `gguf` — non-PLE Q8_0 (`output`, `token_embd`, `attn_*`, `ssm_out`, `shexp`) | **~2.926 GiB** | **GPU VRAM** |
| `dense` + `dense.index` | **0.742 GiB** | **GPU VRAM** |
| `hc8` (8-bit hyper-connections) | **0.360 GiB** | **GPU VRAM** *(required by `sm86-glimmer-rtx3090@e1e10a38e`)* |
| `dflash2` + `mtp/*` drafters | **0.736 + 0.332 GiB** | **GPU VRAM** (DFlash 2 is active by default on single-GPU runs) |
| `vision/mmproj` + `vision/text_vocab` (BF16 Qwen3-VL) | **0.841 + 0.010 GiB** | **0 GiB idle VRAM** with `"vision": "dynamic"` (borrows expert-cache slots on demand) |
| KV Cache (`kv: int8`, `max-context: 65536`, `max-running: 2`) | **4.0 GiB elastic KV** (with 2 batch slots instead of 64) | **GPU VRAM** (10 QSA attention layers + 30 GDN recurrent states) |

> **Single-3090 `max-running` Tuning:** By default, Basalt allocates 64 concurrent batch slot sessions, which reserves **3.9 GiB** of `CUDA0` VRAM (observed during initial smoke testing: `cuda0=5.9 GiB`, `ram=13.8 GiB`, leaving `2,190` expert cache slots / `3.6 GiB` instead of `4,570`). `configs/rtx3090-parasyte-vision.json` sets `"max-running": 2` so ~3.8 GiB is reclaimed directly for the VRAM expert cache (`~4,500` slots) while still supporting 2 concurrent requests.

> **Compatibility Warning:** Newer upstream `jesdga/Qwen4-35B-A3B-Basalt` (`Qwen4-35B-A3B-NVFP4.basalt`, 32.02 GiB) removed `hc8` and switched to `hc_fp8`, `dense_i8`, and `head_i8`. Because `sm86-glimmer-rtx3090@e1e10a38e` requires `hc8`, the official pack is refused at load. Always check unfamiliar packs first with `./scripts/check-pack.py`.

### Uncensored Alternatives / Fallbacks

1. **Parasyte Light (`--light`):** `Qwen4-35B-A3B-Parasyte-light.basalt` (43.02 GiB, same `hc8` + `dflash2` layout; per its model card, narrative/act axes are uncensored via LoRA graft while visual depiction remains partially guarded compared to the main Q8_0-sourced `Parasyte.basalt`).
2. **Local GGUF Conversion (`--gguf`):** Download `AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF` (`AD-Q4_K_M`, 35.93 GiB + `mmproj-Qwen4-35B-A3B-BF16.gguf`, 0.84 GiB) and convert with `basalt/tools/convert/convert.py --compat-bf16`.

---

## 4. Full Image & Video Vision on RTX 3090

- **Dynamic Vision (`"vision": "dynamic"`):** Borrows the tail slots of the VRAM expert cache while encoding an image or video, then refills them immediately — **bitwise-identical embeddings** to dedicated sidecar mode with **zero idle VRAM penalty**.
- **Image Limits:** `qwen4exp` encodes 64 to **16,384 merged tokens** per image.
- **Video Support:** Supported natively by **`qwen4exp`** (Qwen4-35B-A3B, Qwen3.8-Flash-Next) and **`qwen35`** (Qwen3.8-27B). Other compiled architectures (`gemma4`, `inkling2`, `hy4flash`, `deepseek41`, `ernie55`, `glm5next`) support image or text only.
  - Default sampling: **2 fps**, 4 to 768 frames paired into groups with timestamps.
  - Default token budget: **`video-max-tokens: 12288`** (configured in `configs/rtx3090-parasyte-vision.json`; scalable up to 262,144 within context).
- **Runtime FFmpeg + RTX 3090 NVDEC:** Basalt `dlopen`s `libavformat`, `libavcodec`, `libavutil`, and `libswscale` (FFmpeg 6, 7, 8, or 9) at startup — no FFmpeg libraries are bundled. On this Arch host, FFmpeg 9.1 (`libavformat.so.63`) and GA102 NVDEC (`h264_cuvid`, `hevc_cuvid`, `av1_cuvid`) are available; if a text reply is concurrently running during video ingest, Basalt transparently falls back to CPU FFmpeg decode.

### Example OpenAI-Compatible Requests

**Image (`image_url`):**
```bash
curl -s http://127.0.0.1:8080/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{
    "model": "qwen4-parasyte",
    "messages": [{
      "role": "user",
      "content": [
        {"type": "text", "text": "Describe this image."},
        {"type": "image_url", "image_url": {"url": "data:image/png;base64,<BASE64_PNG>"}}
      ]
    }]
  }'
```

**Video (`video_url`, supports `fps` and `max_frames` per part):**
```bash
curl -s http://127.0.0.1:8080/v1/chat/completions \
  -H "Content-Type: application/json" \
  -d '{
    "model": "qwen4-parasyte",
    "messages": [{
      "role": "user",
      "content": [
        {"type": "text", "text": "Summarize what happens in chronological order."},
        {"type": "video_url", "video_url": {"url": "data:video/mp4;base64,<BASE64_MP4>"}}
      ]
    }]
  }'
```

---

## 5. Build & Quick Start

```bash
cd /home/user/Projects/basalt-linux

# 1. Fetch pinned sm_86 port (giocom/basalt-3060X2 sm86 line @ e1e10a38e)
./scripts/fetch-source.sh

# 2. Build sm_86 binaries (basalt, basalt-bench, basalt-device, basalt-vision)
./scripts/build.sh

# 3. Create Python runtime environment in basalt/.venv
./scripts/setup-venv.sh

# 4. Download Qwen4-35B-A3B-Parasyte.basalt (43.14 GiB) + verify SHA-256 & header
./scripts/get-model.sh

# 5. Serve on RTX 3090 (24 GB VRAM / 64 GB RAM config)
./basalt/bin/basalt serve --config configs/rtx3090-parasyte-vision.json
```

> **Note:** `basalt_ship_to_bin` writes the executables to `basalt/bin/` (not `basalt/build-sm86/bin/`), because `basalt serve` resolves `serve/`, `data/profiles/`, and `.venv/` relative to the parent directory of `bin/`.

---

## 6. Verification & Manual Post-Build Testing

### Build-Time Checks (Completed Without Model Execution)

| Check | Result | Notes |
|---|---|---|
| `./scripts/build.sh` (`MODELS=all`, GCC 16.2.1, CUDA 13.5.37) | **PASS** | `basalt`, `basalt-bench`, `basalt-probe`, `basalt-vision` built cleanly (`v0.10.0`). GPU parity target `narrow_bf16_parity` is excluded from default targets because it uses `sm_90+` `mul.rn.bf16x2` PTX. |
| `cuobjdump --list-elf basalt/bin/basalt` | **PASS** | `190` `sm_86` ELFs, `0` `sm_120` ELFs. |
| `ldd basalt/bin/basalt basalt/bin/basalt-vision` | **PASS** | Zero missing shared libraries. |
| `basalt --version` / `--list-flags` / `--help` | **PASS** | Reports `v0.10.0`; `--hanja-*` fork flags and all model flags listed. Smoke only — no model execution in this build's verification. |
| `serve.tests.test_museglimmer_*` (`unittest`, text only) | **PASS (23 tests)** | Glimmer dialect/template/vision parser tests. Full `ctest`/serve suites not run for this release (GPU and CPU inference testing is done manually by the maintainer). |
| Config & flag check (`serve.config` + `--list-flags`) | **PASS** | `configs/rtx3090-parasyte-vision.json` resolves cleanly and all engine flags match `basalt --list-flags`. |
| `./scripts/check-pack.py` (64 KiB header probe) | **PASS** | `Parasyte.basalt` & `Parasyte-light.basalt` -> `COMPATIBLE`; official `jesdga` NVFP4 -> `INCOMPATIBLE` (exit 1). |

### Measured RTX 3090 Smoke Test Results

Verified on the target **RTX 3090 (24 GB VRAM) + 64 GB RAM** host with `Qwen4-35B-A3B-Parasyte.basalt` (SHA-256 verified, pre-`max-running: 2` tuning at default 64 slots):

- **Model load:** `19.7 GiB` loaded in `28.7s` (`cuda0=5.9 GiB`, `ram=13.8 GiB`, `kv 4.0/55.4 GiB cuda0 elastic`)
- **Vision & video runtime:** `images=on`, `video on, FFmpeg 9 (libavformat 63.16.100) from /usr/lib/libavformat.so.63`, `/v1/models` exposed `["text", "image", "video"]`
- **Text check (`28` prompt tokens -> `14` generated):** **PASS** (`OK`) — engine decode **`58.2 tok/s`** (`acc=54%`, `dl=2.3`, `ttft=0.3s`, `hit=49.0%`)
- **Image check (`99` prompt tokens -> `25` generated, `red.png`):** **PASS** (`Red`) — engine decode **`62.6 tok/s`** (`acc=68%`, `dl=2.1`, `ttft=0.9s`, `hit=59.5%`)
- **Video check (`1,403` prompt tokens -> `112` generated, `red-then-blue.mp4`):** **PASS** (`red` then `blue`, `0.0s–2.4s` solid red, `3.5s–5.7s` solid blue) — prefill **`506 tok/s`**, engine decode **`93.8 tok/s`** (`acc=95%`, `dl=3.3`, `ttft=2.8s`, `hit=67.3%`)

### Re-running the Smoke Test or Benchmarks on RTX 3090

After running `./scripts/get-model.sh`, run the end-to-end GPU smoke test on the RTX 3090:

```bash
./scripts/smoke-test.sh
```

`smoke-test.sh` generates a synthetic `red.png` and `red-then-blue.mp4` via `ffmpeg`, starts `basalt serve --config configs/rtx3090-parasyte-vision.json`, verifies `video  on` and `["text", "image", "video"]` modalities on `/v1/models`, prints VRAM/RAM expert placement from `test-media/serve.log`, and sends text, image, and video completion requests.

For token-speed benchmarking across **text, image, and video** (measuring true engine prefill/decode `tok/s`, draft acceptance, and cache hit rates):
```bash
# Default DFlash 2 run (auto-starts basalt serve if not already running)
./scripts/bench-speed.sh

# Compare MTP drafter vs. DFlash 2
./scripts/bench-speed.sh --drafter mtp --spec 4 --runs 2

# Relaxed drafting (lossy speedup at temperature > 0)
./scripts/bench-speed.sh --temperature 0.7 --relaxed-drafting 0.15 --only text,video

# Custom image/video files
./scripts/bench-speed.sh --only image,video --image /path/to/img.jpg --video /path/to/clip.mp4
```

For raw engine micro-benchmarks (`basalt-bench`):
```bash
./basalt/bin/basalt-bench --model models/Qwen4-35B-A3B-Parasyte.basalt --kv int8 --max-context 65536 --max-running 2
```

---

## 7. Troubleshooting (24 GB VRAM / 64 GB RAM)

- **Host compiler error with `nvcc`:** Override GCC 16 with GCC 13:
  `CC_HOST=/usr/bin/gcc-13 CXX_HOST=/usr/bin/g++-13 ./scripts/build.sh`
- **VRAM pressure when sharing RTX 3090 with a desktop display:**
  Increase `"vram-reserve-mib"` in `configs/rtx3090-parasyte-vision.json` from `700` to `1200`, lower `"max-context"` to `32768`, or pass `--drafter mtp` (uses ~0.33 GiB vs ~0.74 GiB for `dflash2`).
- **`video  off` in startup logs:**
  Verify `ldconfig -p | rg libavformat` shows `libavformat.so.60`–`63` (`ffmpeg` package on Arch Linux).
- **Refused `.basalt` pack at load:**
  Run `./scripts/check-pack.py <file-or-url>` to verify the pack includes `hc8` rather than upstream `hc_fp8`/`dense_i8`.

---

## 8. License & Credits

- **Engine & `basalt-linux` wrapper:** MIT License ([LICENSE](LICENSE), [NOTICE](NOTICE), [THIRD_PARTY_LICENSES](THIRD_PARTY_LICENSES)).
- **Credits:** [`jesdga95/basalt`](https://github.com/jesdga95/basalt), [`giocom/basalt-3060X2`](https://github.com/giocom/basalt-3060X2) (`sm86-rtx3060`), [`Plaguekind/Qwen4-35B-A3B-Parasyte-basalt`](https://huggingface.co/Plaguekind/Qwen4-35B-A3B-Parasyte-basalt), `AtomicChat`, `Qwen`, and `RadixArk`.
- **Model weights:** Apache-2.0 (not included; downloaded separately via `scripts/get-model.sh`).
