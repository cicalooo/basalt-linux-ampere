#!/usr/bin/env bash
# GPU check of the Muse Glimmer sm_86 port: kernels against CPU references, then the pack's greedy tokens.
cd "$(dirname "$0")/../basalt/build-sm86-glimmer" || exit 1
PACK="${1:-/mnt/COMFYUI/ninfer/basalt/Muse-Glimmer-1.5-30B-Uncensored-max-NVFP4.basalt}"
run() { echo "== $1"; timeout 300 "./$@" 2>&1 | tail -n 25; echo "-> exit ${PIPESTATUS[0]}"; }
run museglimmer_attn_parity
run museglimmer_glue_parity
run museglimmer_kv_nvfp4_parity
run museglimmer_stq_dense_parity
run museglimmer_stq_prompt_parity
run fp4_dense_tma_test
free=$(nvidia-smi --query-gpu=memory.free --format=csv,noheader,nounits | head -1)
if [ "$free" -ge 19000 ]; then run museglimmer_forward_test "$PACK"; else echo "== forward test skipped: ${free} MiB free, needs about 19000 (stop the LLM and ComfyUI)"; fi
