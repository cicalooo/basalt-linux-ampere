#!/usr/bin/env bash
# USER-RUN ONLY: Benchmarks Basalt prefill/decode tok/s for text, image, and video on the RTX 3090.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ -x "$ROOT/bin/basalt" ]; then
  BASALT_BIN="$ROOT/bin/basalt"
else
  BASALT_BIN="$ROOT/basalt/bin/basalt"
fi
CONFIG="${CONFIG:-$ROOT/configs/rtx3090-parasyte-vision.json}"
URL="${URL:-http://127.0.0.1:8080}"
MAX_TOKENS=256
RUNS=1
TEMPERATURE=0.0
USE_CACHE=0
ONLY="text,image,video"
IMAGE_PATH=""
VIDEO_PATH=""
DRAFTER=""
SPEC=""
RELAXED_SET=0
RELAXED_VAL=""
FRESH_SERVER=0

MEDIA_DIR="$ROOT/test-media"
SERVE_LOG="$MEDIA_DIR/bench-serve.log"

usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Measures true engine prefill and decode speeds (tok/s) across text, image, and video
using Basalt's response 'timings' telemetry. Reuses an already-running server on --url
unless engine launch overrides (--drafter, --spec, --relaxed-drafting, --fresh-server)
are specified.

Options:
  --config FILE             Config JSON (default: configs/rtx3090-parasyte-vision.json)
  --url URL                 Server base URL (default: http://127.0.0.1:8080)
  --max-tokens N            Max generated tokens per prompt (default: 256)
  --runs N                  Number of runs per modality (default: 1)
  --temperature F           Sampling temperature (default: 0.0)
  --cache                   Reuse prompt prefix cache across runs (default: cold prefill via nonce)
  --only LIST               Comma-separated modalities: text,image,video (default: text,image,video)
  --image FILE              Custom image file (default: synthetic 1024x768 testsrc2 PNG)
  --video FILE              Custom video file (default: synthetic 1280x720 8s testsrc2 MP4)
  --drafter dflash2|mtp     Launch server with explicit drafter
  --spec N                  Launch server with explicit --spec window (0 disables drafting)
  --relaxed-drafting [P]    Launch server with --relaxed-drafting (optional P in (0, 1])
  --fresh-server            Require launching a new server (error if --url is already up)
  -h, --help                Show this help message

Examples:
  ./scripts/bench-speed.sh
  ./scripts/bench-speed.sh --drafter mtp --spec 4 --runs 2
  ./scripts/bench-speed.sh --temperature 0.7 --relaxed-drafting 0.15 --only text,video
  ./scripts/bench-speed.sh --only image,video --image photo.jpg --video clip.mp4
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --config) CONFIG="$2"; shift 2 ;;
    --url) URL="${2%/}"; shift 2 ;;
    --max-tokens) MAX_TOKENS="$2"; shift 2 ;;
    --runs) RUNS="$2"; shift 2 ;;
    --temperature) TEMPERATURE="$2"; shift 2 ;;
    --cache) USE_CACHE=1; shift ;;
    --only) ONLY="$2"; shift 2 ;;
    --image) IMAGE_PATH="$2"; shift 2 ;;
    --video) VIDEO_PATH="$2"; shift 2 ;;
    --drafter) DRAFTER="$2"; FRESH_SERVER=1; shift 2 ;;
    --spec) SPEC="$2"; FRESH_SERVER=1; shift 2 ;;
    --relaxed-drafting)
      RELAXED_SET=1
      FRESH_SERVER=1
      if [ $# -ge 2 ] && [[ "$2" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
        RELAXED_VAL="$2"
        shift 2
      else
        shift
      fi
      ;;
    --fresh-server) FRESH_SERVER=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

for cmd in curl python3; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "error: missing required command '$cmd'" >&2
    exit 1
  fi
done

if [ -n "$IMAGE_PATH" ] && [ ! -f "$IMAGE_PATH" ]; then
  echo "error: --image file not found: $IMAGE_PATH" >&2
  exit 1
fi
if [ -n "$VIDEO_PATH" ] && [ ! -f "$VIDEO_PATH" ]; then
  echo "error: --video file not found: $VIDEO_PATH" >&2
  exit 1
fi

ENGINE_ARGS=()
if [ -n "$DRAFTER" ]; then
  ENGINE_ARGS+=(--drafter "$DRAFTER")
fi
if [ -n "$SPEC" ]; then
  ENGINE_ARGS+=(--spec "$SPEC")
fi
if [ "$RELAXED_SET" -eq 1 ]; then
  ENGINE_ARGS+=(--relaxed-drafting)
  if [ -n "$RELAXED_VAL" ]; then
    ENGINE_ARGS+=("$RELAXED_VAL")
  fi
fi

SERVER_ALREADY_UP=0
if curl -sf "$URL/v1/models" >/dev/null 2>&1; then
  SERVER_ALREADY_UP=1
fi

if [ "$SERVER_ALREADY_UP" -eq 1 ] && [ "$FRESH_SERVER" -eq 1 ]; then
  echo "error: a server is already reachable at $URL, and launch overrides (--drafter/--spec/--relaxed-drafting/--fresh-server) were requested." >&2
  echo "Stop the existing server first or re-run without engine-launch flags." >&2
  exit 1
fi

mkdir -p "$MEDIA_DIR"

if [ -z "$IMAGE_PATH" ] && [[ ",$ONLY," == *",image,"* ]]; then
  if ! command -v ffmpeg >/dev/null 2>&1; then
    echo "error: ffmpeg required to generate synthetic benchmark image (or pass --image)." >&2
    exit 1
  fi
  IMAGE_PATH="$MEDIA_DIR/bench-image.png"
  ffmpeg -y -hide_banner -loglevel error -f lavfi -i "testsrc2=s=1024x768:d=1" \
    -frames:v 1 "$IMAGE_PATH"
fi

if [ -z "$VIDEO_PATH" ] && [[ ",$ONLY," == *",video,"* ]]; then
  if ! command -v ffmpeg >/dev/null 2>&1; then
    echo "error: ffmpeg required to generate synthetic benchmark video (or pass --video)." >&2
    exit 1
  fi
  VIDEO_PATH="$MEDIA_DIR/bench-video.mp4"
  ffmpeg -y -hide_banner -loglevel error -f lavfi -i "testsrc2=s=1280x720:r=24:d=8" \
    -c:v libx264 -pix_fmt yuv420p "$VIDEO_PATH"
fi

SERVER_PID=""
LAUNCHED_SERVER=0
cleanup() {
  if [ -n "$SERVER_PID" ] && kill -0 "$SERVER_PID" 2>/dev/null; then
    echo "Stopping basalt server (PID $SERVER_PID)..."
    kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
  fi
}
trap cleanup EXIT

if [ "$SERVER_ALREADY_UP" -eq 0 ]; then
  if [ ! -x "$BASALT_BIN" ]; then
    echo "error: $BASALT_BIN not found. Run scripts/build.sh first." >&2
    exit 1
  fi
  if [ ! -f "$CONFIG" ]; then
    echo "error: config not found: $CONFIG" >&2
    exit 1
  fi
  echo "Starting basalt server: $BASALT_BIN serve --config $CONFIG ${ENGINE_ARGS[*]:-}"
  "$BASALT_BIN" serve --config "$CONFIG" "${ENGINE_ARGS[@]}" >"$SERVE_LOG" 2>&1 &
  SERVER_PID=$!
  LAUNCHED_SERVER=1

  echo "Waiting for $URL/v1/models (up to 180s)..."
  READY=0
  for _ in $(seq 1 90); do
    if ! kill -0 "$SERVER_PID" 2>/dev/null; then
      echo "error: server exited early. Tail of $SERVE_LOG:" >&2
      tail -n 50 "$SERVE_LOG" >&2
      exit 1
    fi
    if curl -sf "$URL/v1/models" >"$MEDIA_DIR/bench-models.json" 2>/dev/null; then
      if python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
items = d.get("data", d.get("models", []))
sys.exit(0 if any((m.get("status") or {}).get("value") == "loaded" for m in items) else 1)
' "$MEDIA_DIR/bench-models.json"; then
        READY=1
        break
      fi
    fi
    sleep 2
  done

  if [ "$READY" -ne 1 ]; then
    echo "error: timed out waiting for server readiness." >&2
    tail -n 50 "$SERVE_LOG" >&2
    exit 1
  fi

  echo ""
  echo "=== Server startup allocation ==="
  grep -E "placed|loaded|kv|video|auto[[:space:]]+ram-experts|warning: the 64" "$SERVE_LOG" || true
else
  echo "Reusing existing server at $URL"
  curl -sf "$URL/v1/models" >"$MEDIA_DIR/bench-models.json"
fi

MODEL_ID="$(python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
items = d.get("data", d.get("models", []))
print(items[0]["id"] if items else "qwen4-parasyte")
' "$MEDIA_DIR/bench-models.json")"

echo ""
echo "=== Running benchmark (model=$MODEL_ID, max_tokens=$MAX_TOKENS, runs=$RUNS, temp=$TEMPERATURE, cold_prefill=$((1 - USE_CACHE))) ==="

python3 - "$URL" "$MODEL_ID" "$MAX_TOKENS" "$RUNS" "$TEMPERATURE" "$USE_CACHE" "$ONLY" "$IMAGE_PATH" "$VIDEO_PATH" <<'PY'
import base64
import json
import mimetypes
import os
import sys
import time
import urllib.request

(
    url,
    model_id,
    max_tokens_s,
    runs_s,
    temp_s,
    use_cache_s,
    only_s,
    image_path,
    video_path,
) = sys.argv[1:10]

max_tokens = int(max_tokens_s)
runs = int(runs_s)
temperature = float(temp_s)
use_cache = bool(int(use_cache_s))
modalities = [m.strip() for m in only_s.split(",") if m.strip()]

PASSAGE = (
    "Architectural background for analysis: Modern sparse Mixture-of-Experts language models "
    "combine linear-time gated delta-net recurrent layers with periodic sparse query-key attention "
    "layers and fine-grained routed experts. On consumer Ampere GPUs such as the RTX 3090 with "
    "24 GiB of GDDR6X memory, total model footprints routinely exceed device VRAM even under "
    "4-bit expert quantization. Keeping the active attention, router, shared-expert, and embedding "
    "layers resident in high-bandwidth GDDR6X while spilling cold routed experts to page-locked host "
    "DDR4 memory enables large-parameter models to run locally, provided an adaptive expert cache "
    "retains hot routing targets in VRAM across multi-turn conversations and multimodal bursts. "
    "Speculative decoding further accelerates token generation by verifying multi-token draft windows "
    "in a single target-model forward pass, amortizing PCIe and DRAM bandwidth across accepted tokens. "
) * 3


def b64_uri(path: str, default_mime: str) -> str:
    mime, _ = mimetypes.guess_type(path)
    if not mime:
        mime = default_mime
    with open(path, "rb") as f:
        return f"data:{mime};base64," + base64.b64encode(f.read()).decode("ascii")


def build_messages(modality: str, run_idx: int):
    nonce = "" if use_cache else f"[bench-run-{modality}-{run_idx}-{time.time_ns()}] "
    if modality == "text":
        return [{
            "role": "user",
            "content": (
                f"{nonce}Read the technical passage below and write a structured 6-point engineering "
                "summary covering memory tiers, attention/GDN trade-offs, PCIe bottlenecks, expert cache "
                "locality, speculative verify amortization, and single-GPU tuning.\n\n"
                f"{PASSAGE}"
            ),
        }]
    if modality == "image":
        return [{
            "role": "user",
            "content": [
                {
                    "type": "text",
                    "text": (
                        f"{nonce}Examine this image in detail. Describe every color band, grid pattern, "
                        "numeric counter or label, geometric block, and layout region from top to bottom."
                    ),
                },
                {"type": "image_url", "image_url": {"url": b64_uri(image_path, "image/png")}},
            ],
        }]
    if modality == "video":
        return [{
            "role": "user",
            "content": [
                {
                    "type": "text",
                    "text": (
                        f"{nonce}Analyze this video chronologically. Describe the color bars, moving "
                        "patterns, changing frame/time counters, and visual transitions across the clip."
                    ),
                },
                {"type": "video_url", "video_url": {"url": b64_uri(video_path, "video/mp4")}},
            ],
        }]
    raise ValueError(f"Unsupported modality: {modality}")


rows = []
for mod in modalities:
    if mod not in ("text", "image", "video"):
        raise SystemExit(f"error: invalid modality '{mod}' in --only")
    for r in range(1, runs + 1):
        payload = json.dumps({
            "model": model_id,
            "messages": build_messages(mod, r),
            "temperature": temperature,
            "max_tokens": max_tokens,
        }).encode("utf-8")
        req = urllib.request.Request(
            f"{url}/v1/chat/completions",
            data=payload,
            headers={"Content-Type": "application/json"},
        )
        t0 = time.monotonic()
        with urllib.request.urlopen(req, timeout=300) as resp:
            data = json.load(resp)
        e2e_s = time.monotonic() - t0
        timings = data.get("timings") or {}
        usage = data.get("usage") or {}

        prompt_n = timings.get("prompt_n", usage.get("prompt_tokens", 0))
        cache_n = timings.get("cache_n", 0)
        prompt_ms = timings.get("prompt_ms")
        pp_tps = timings.get("prompt_per_second")
        gen_n = timings.get("predicted_n", usage.get("completion_tokens", 0))
        dec_ms = timings.get("predicted_ms")
        tg_tps = timings.get("predicted_per_second")
        dr_acc = timings.get("draft_n_accepted")
        dr_tot = timings.get("draft_n")
        draft_str = f"{(100.0 * dr_acc / dr_tot):.0f}%" if dr_acc is not None and dr_tot else "-"

        rows.append({
            "mod": mod,
            "run": r,
            "prompt": f"{prompt_n}" + (f" ({cache_n}c)" if cache_n else ""),
            "pp_ms": f"{prompt_ms:.0f}" if prompt_ms is not None else "-",
            "pp_tps": f"{pp_tps:.1f}" if pp_tps is not None else "-",
            "gen_n": str(gen_n),
            "dec_ms": f"{dec_ms:.0f}" if dec_ms is not None else "-",
            "tg_tps": f"{tg_tps:.1f}" if tg_tps is not None else "-",
            "draft": draft_str,
            "e2e_s": f"{e2e_s:.2f}",
        })

headers = ("Modality", "Run", "Prompt", "Prefill ms", "Prefill t/s", "Gen", "Decode ms", "Decode t/s", "Draft Acc", "E2E s")
keys = ("mod", "run", "prompt", "pp_ms", "pp_tps", "gen_n", "dec_ms", "tg_tps", "draft", "e2e_s")
widths = [max(len(h), max(len(str(row[k])) for row in rows)) for h, k in zip(headers, keys)]
fmt = " | ".join(f"{{:<{w}}}" if i == 0 else f"{{:>{w}}}" for i, w in enumerate(widths))
print(fmt.format(*headers))
print("-+-".join("-" * w for w in widths))
for row in rows:
    print(fmt.format(*(str(row[k]) for k in keys)))
PY

if [ "$LAUNCHED_SERVER" -eq 1 ]; then
  echo ""
  echo "=== Engine per-request telemetry (from $SERVE_LOG) ==="
  grep -E "\[server\] s[0-9]+ done" "$SERVE_LOG" || true
fi
