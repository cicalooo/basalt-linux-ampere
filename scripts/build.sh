#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC_DIR="$ROOT/basalt"

MODELS="${MODELS:-all}"
JOBS="${JOBS:-$(nproc)}"
CC_HOST="${CC_HOST:-/usr/bin/gcc}"
CXX_HOST="${CXX_HOST:-/usr/bin/g++}"
CUDACXX="${CUDACXX:-/opt/cuda/bin/nvcc}"
BUILD_DIR="${BUILD_DIR:-build-sm86}"
WITH_CPU_TESTS="${WITH_CPU_TESTS:-0}"

if [ ! -d "$SRC_DIR" ]; then
  echo "error: $SRC_DIR does not exist. Run scripts/fetch-source.sh first." >&2
  exit 1
fi

if command -v nvidia-smi >/dev/null 2>&1; then
  gpu_info="$(nvidia-smi --query-gpu=name,compute_cap --format=csv,noheader 2>/dev/null | head -n1 || true)"
  if [ -n "$gpu_info" ]; then
    cap="${gpu_info##*,}"
    cap="${cap//[[:space:]]/}"
    echo "Detected GPU: $gpu_info"
    if [ "$cap" != "8.6" ]; then
      echo "warning: compute capability is '$cap', not '8.6' (RTX 3090). Building for sm_86 anyway." >&2
    fi
  fi
else
  echo "warning: nvidia-smi not found; proceeding with sm_86 build." >&2
fi

export CC="$CC_HOST"
export CXX="$CXX_HOST"
export CUDACXX="$CUDACXX"
export CUDAHOSTCXX="$CXX_HOST"

echo "Configuring Basalt for sm_86 (MODELS=$MODELS, CC=$CC, CXX=$CXX, NVCC=$CUDACXX)..."
cmake -S "$SRC_DIR" -B "$SRC_DIR/$BUILD_DIR" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_CUDA_HOST_COMPILER="$CUDAHOSTCXX" \
  -DCMAKE_CUDA_ARCHITECTURES=86 \
  -DBASALT_MODELS="$MODELS" \
  -DBUILD_TESTING=ON

TARGETS=(basalt basalt-bench basalt-device basalt-vision)
if [ "$WITH_CPU_TESTS" = "1" ]; then
  mapfile -t cpu_targets < <(python3 - "$SRC_DIR/$BUILD_DIR" <<'PY'
import json, pathlib, re, subprocess, sys
bdir = sys.argv[1]
cpu_names = {
    t["name"]
    for t in json.loads(
        subprocess.check_output(["ctest", "--test-dir", bdir, "-L", "cpu", "--show-only=json-v1"])
    )["tests"]
}
targets = set()
for tf in pathlib.Path(bdir).rglob("CTestTestfile.cmake"):
    for line in tf.read_text().splitlines():
        m = re.match(r'^set_tests_properties\("([^"]+)"\s+PROPERTIES\s+.*_CMAKE_TEST_BUILD_DEPENDS\s+"([^"]+)"', line)
        if m and m.group(1) in cpu_names:
            for dep in m.group(2).split(";"):
                exe = dep.rsplit("/", 1)[-1]
                if exe and not exe.endswith((".py", ".sh")):
                    targets.add(exe)
for t in sorted(targets):
    print(t)
PY
  )
  TARGETS+=("${cpu_targets[@]}")
fi

echo "Building ${#TARGETS[@]} target(s) with $JOBS jobs..."
cmake --build "$SRC_DIR/$BUILD_DIR" -j"$JOBS" --target "${TARGETS[@]}"

echo "Built binaries:"
for bin in basalt basalt-bench basalt-device basalt-vision; do
  path="$SRC_DIR/bin/$bin"
  if [ -x "$path" ]; then
    echo "  $path"
  else
    echo "error: expected binary missing: $path" >&2
    exit 1
  fi
done
