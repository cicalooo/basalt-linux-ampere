#!/usr/bin/env bash
# USER-RUN ONLY: Executes live RTX 3090 GPU inference against the downloaded model.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [ -x "$ROOT/bin/basalt" ]; then
  BASALT_BIN="$ROOT/bin/basalt"
else
  BASALT_BIN="$ROOT/basalt/bin/basalt"
fi
CONFIG="${CONFIG:-$ROOT/configs/rtx3090-parasyte-vision.json}"
MODEL_PATH="${MODEL_PATH:-$ROOT/models/Qwen4-35B-A3B-Parasyte.basalt}"
MEDIA_DIR="$ROOT/test-media"
SERVE_LOG="$MEDIA_DIR/serve.log"
URL="http://127.0.0.1:8080"

for cmd in ffmpeg curl python3; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "error: missing required command '$cmd'" >&2
    exit 1
  fi
done

if [ ! -x "$BASALT_BIN" ]; then
  echo "error: $BASALT_BIN not found. Run scripts/build.sh first." >&2
  exit 1
fi

if [ ! -f "$MODEL_PATH" ]; then
  echo "error: model file $MODEL_PATH not found. Run scripts/get-model.sh first." >&2
  exit 1
fi

mkdir -p "$MEDIA_DIR"

echo "Generating synthetic test media in $MEDIA_DIR..."
ffmpeg -y -hide_banner -loglevel error -f lavfi -i "color=c=red:s=256x256:d=1" \
  -frames:v 1 "$MEDIA_DIR/red.png"
ffmpeg -y -hide_banner -loglevel error \
  -f lavfi -i "color=c=red:s=640x360:d=3:r=24" \
  -f lavfi -i "color=c=blue:s=640x360:d=3:r=24" \
  -filter_complex "[0:v][1:v]concat=n=2:v=1:a=0[v]" -map "[v]" \
  -c:v libx264 -pix_fmt yuv420p "$MEDIA_DIR/red-then-blue.mp4"

SERVER_PID=""
cleanup() {
  if [ -n "$SERVER_PID" ] && kill -0 "$SERVER_PID" 2>/dev/null; then
    echo "Stopping basalt server (PID $SERVER_PID)..."
    kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
  fi
}
trap cleanup EXIT

echo "Starting basalt server with $CONFIG..."
"$BASALT_BIN" serve --config "$CONFIG" >"$SERVE_LOG" 2>&1 &
SERVER_PID=$!

echo "Waiting for server at $URL/v1/models (up to 180s)..."
READY=0
for _ in $(seq 1 90); do
  if ! kill -0 "$SERVER_PID" 2>/dev/null; then
    echo "error: server exited early. Tail of $SERVE_LOG:" >&2
    tail -n 50 "$SERVE_LOG" >&2
    exit 1
  fi
  if curl -sf "$URL/v1/models" >"$MEDIA_DIR/models.json" 2>/dev/null; then
    if python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
mods = []
for m in d.get("data", d.get("models", [])):
    mods.extend(m.get("architecture", {}).get("input_modalities", []))
sys.exit(0 if {"text", "image", "video"}.issubset(set(mods)) else 1)
' "$MEDIA_DIR/models.json"; then
      READY=1
      break
    fi
  fi
  sleep 2
done

if [ "$READY" -ne 1 ]; then
  echo "error: timed out waiting for server /v1/models with text+image+video modalities." >&2
  tail -n 50 "$SERVE_LOG" >&2
  exit 1
fi

echo ""
echo "=== Startup log checks ==="
if grep -E "video[[:space:]]+on" "$SERVE_LOG"; then
  echo "  PASS: FFmpeg video decoding enabled"
else
  echo "  FAIL: 'video on' not found in $SERVE_LOG" >&2
  tail -n 40 "$SERVE_LOG" >&2
  exit 1
fi
grep -iE "expert|vram|resident|cache|ram|dflash2|vision" "$SERVE_LOG" | head -n 30 || true

echo ""
echo "=== Running text, image, and video completion checks ==="
python3 - "$URL" "$MEDIA_DIR/red.png" "$MEDIA_DIR/red-then-blue.mp4" <<'PY'
import base64
import json
import sys
import time
import urllib.request

url, img_path, vid_path = sys.argv[1:4]

def b64_uri(path, mime):
    with open(path, "rb") as f:
        return f"data:{mime};base64," + base64.b64encode(f.read()).decode("ascii")

def ask(name, content, expected_tokens):
    payload = json.dumps({
        "model": "qwen4-parasyte",
        "messages": [{"role": "user", "content": content}],
        "temperature": 0.0,
        "max_tokens": 128,
    }).encode("utf-8")
    req = urllib.request.Request(
        f"{url}/v1/chat/completions",
        data=payload,
        headers={"Content-Type": "application/json"},
    )
    t0 = time.monotonic()
    with urllib.request.urlopen(req, timeout=180) as resp:
        data = json.load(resp)
    dt = time.monotonic() - t0
    msg = data["choices"][0]["message"]
    text = (msg.get("content") or "").strip()
    usage = data.get("usage", {})
    comp_toks = usage.get("completion_tokens", 0)
    tps = (comp_toks / dt) if dt > 0 and comp_toks else 0.0
    low = text.lower()
    ok = all(tok in low for tok in expected_tokens)
    print(f"[{name}] {'PASS' if ok else 'CHECK'} | {comp_toks} toks in {dt:.2f}s ({tps:.1f} tok/s)")
    print(f"  reply: {text[:240]}")
    return ok

all_ok = True
all_ok &= ask("text", "Reply with the word OK.", ["ok"])
all_ok &= ask("image", [
    {"type": "text", "text": "What colour is this image? Reply in one word."},
    {"type": "image_url", "image_url": {"url": b64_uri(img_path, "image/png")}},
], ["red"])
all_ok &= ask("video", [
    {"type": "text", "text": "Which two colours appear in this video, in order?"},
    {"type": "video_url", "video_url": {"url": b64_uri(vid_path, "video/mp4")}},
], ["red", "blue"])

if not all_ok:
    sys.exit(1)
PY

echo ""
echo "All smoke checks passed!"
