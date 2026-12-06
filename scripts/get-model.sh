#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODELS_DIR="$ROOT/models"

REPO="Plaguekind/Qwen4-35B-A3B-Parasyte-basalt"
MAIN_FILE="Qwen4-35B-A3B-Parasyte.basalt"
MAIN_SHA="be5be5899a24a1b8db89d697a5117f0a8393f30dacbcfd1c870b7ed0c5eec4b7"
LIGHT_FILE="Qwen4-35B-A3B-Parasyte-light.basalt"
LIGHT_SHA="fb43bcea33f47ff1e2d4ffaad4c59ae47a9b340597ce7ea3b5f28b162abca25f"

usage() {
  cat <<EOF
Usage: $(basename "$0") [--light | --gguf | --help]

Downloads the target uncensored Qwen4-35B-A3B Basalt pack into $MODELS_DIR
and verifies its SHA-256 checksum and section header compatibility.

Options:
  (default)   Download $MAIN_FILE (43.14 GiB, weight-level uncensored)
  --light     Download $LIGHT_FILE (43.02 GiB, LoRA-grafted sibling)
  --gguf      Print native Linux commands to download and convert AtomicChat GGUF
  --help      Show this help message
EOF
}

MODE="main"
while [ $# -gt 0 ]; do
  case "$1" in
    --light) MODE="light"; shift ;;
    --gguf)  MODE="gguf"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [ -x "$ROOT/bin/basalt" ]; then
  BASALT_BIN="$ROOT/bin/basalt"
else
  BASALT_BIN="$ROOT/basalt/bin/basalt"
fi

if [ "$MODE" = "gguf" ]; then
  cat <<EOF
# Fallback: Convert AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF (AD-Q4_K_M + BF16 mmproj)
mkdir -p "$MODELS_DIR/gguf-src"
hf download AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF \\
  Qwen4-35B-A3B-Uncensored-AD-Q4_K_M.gguf \\
  mmproj-Qwen4-35B-A3B-BF16.gguf \\
  --local-dir "$MODELS_DIR/gguf-src"

"$ROOT/basalt/.venv/bin/python" "$ROOT/basalt/tools/convert/convert.py" \\
  --gguf "$MODELS_DIR/gguf-src/Qwen4-35B-A3B-Uncensored-AD-Q4_K_M.gguf" \\
  --mmproj "$MODELS_DIR/gguf-src/mmproj-Qwen4-35B-A3B-BF16.gguf" \\
  --compat-bf16 \\
  --out "$MODELS_DIR/Qwen4-35B-A3B-Uncensored-AD-Q4_K_M.basalt" --force

# Serve with:
"$BASALT_BIN" serve --config "$ROOT/configs/rtx3090-parasyte-vision.json" \\
  --model "$MODELS_DIR/Qwen4-35B-A3B-Uncensored-AD-Q4_K_M.basalt"
EOF
  exit 0
fi

if ! command -v hf >/dev/null 2>&1; then
  echo "error: 'hf' CLI not found in PATH." >&2
  exit 1
fi

if [ "$MODE" = "light" ]; then
  FILE="$LIGHT_FILE"
  EXPECTED_SHA="$LIGHT_SHA"
else
  FILE="$MAIN_FILE"
  EXPECTED_SHA="$MAIN_SHA"
fi

mkdir -p "$MODELS_DIR"
DEST="$MODELS_DIR/$FILE"

echo "Downloading $FILE from $REPO into $MODELS_DIR..."
hf download "$REPO" "$FILE" --local-dir "$MODELS_DIR"

echo "Verifying SHA-256 checksum for $DEST..."
echo "$EXPECTED_SHA  $DEST" | sha256sum -c -

echo "Checking .basalt header compatibility..."
python3 "$ROOT/scripts/check-pack.py" "$DEST"

if [ "$MODE" = "light" ]; then
  echo ""
  echo "To serve the light pack with the 3090 config, pass:"
  echo "  $BASALT_BIN serve $DEST --gpu 0 --kv int8 --max-context 65536 --max-running 2 --vision dynamic --video-max-tokens 12288 --expert-cache auto --vram-reserve-mib 700 --ram-reserve-mib 6144"
fi
