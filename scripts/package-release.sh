#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BASALT_SRC="$ROOT/basalt"
DIST_DIR="$ROOT/dist"
ASSET_NAME="basalt-linux-x64-sm86.tar.gz"
TOP_DIR="basalt-linux-x64-sm86"

if [ ! -x "$BASALT_SRC/bin/basalt" ]; then
  echo "error: $BASALT_SRC/bin/basalt not found. Run scripts/build.sh first." >&2
  exit 1
fi

TMP_STAGE="$(mktemp -d)"
trap 'rm -rf "$TMP_STAGE"' EXIT

echo "Collecting canonical Basalt runtime tree via tools/package_release.py..."
BASE_ARCHIVE="$(python3 "$BASALT_SRC/tools/package_release.py" \
  --tag v0.10.0-sm86.9bf6371 \
  --platform linux-x64 \
  --root "$BASALT_SRC" \
  --out "$TMP_STAGE")"

STAGE_DIR="$TMP_STAGE/$TOP_DIR"
mkdir -p "$STAGE_DIR"
tar -xzf "$BASE_ARCHIVE" --strip-components=1 -C "$STAGE_DIR"

echo "Adding RTX 3090 wrapper configs, docs, and helper scripts..."
cp -a "$ROOT/NOTICE" "$STAGE_DIR/NOTICE"
cp -a "$ROOT/README.md" "$STAGE_DIR/README-RTX3090.md"
mkdir -p "$STAGE_DIR/configs" "$STAGE_DIR/scripts"
cp -a "$ROOT/configs/rtx3090-parasyte-vision.json" "$STAGE_DIR/configs/rtx3090-parasyte-vision.json"
for f in check-pack.py get-model.sh smoke-test.sh bench-speed.sh; do
  cp -a "$ROOT/scripts/$f" "$STAGE_DIR/scripts/$f"
done
chmod 0755 "$STAGE_DIR"/bin/* "$STAGE_DIR"/scripts/*

mkdir -p "$DIST_DIR"
OUT_TAR="$DIST_DIR/$ASSET_NAME"
rm -f "$OUT_TAR"

echo "Packing $OUT_TAR..."
if command -v pigz >/dev/null 2>&1; then
  tar --sort=name --owner=0 --group=0 --numeric-owner -C "$TMP_STAGE" -cf - "$TOP_DIR" | pigz -9 > "$OUT_TAR"
else
  tar --sort=name --owner=0 --group=0 --numeric-owner -C "$TMP_STAGE" -czf "$OUT_TAR" "$TOP_DIR"
fi

(
  cd "$DIST_DIR"
  sha256sum "$ASSET_NAME" > SHA256SUMS.txt
)
cp -a "$ROOT/install.sh" "$DIST_DIR/install.sh"
chmod 0755 "$DIST_DIR/install.sh"

echo "Release artifacts ready in $DIST_DIR:"
ls -lh "$DIST_DIR/$ASSET_NAME" "$DIST_DIR/SHA256SUMS.txt" "$DIST_DIR/install.sh"
cat "$DIST_DIR/SHA256SUMS.txt"
