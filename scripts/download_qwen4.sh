#!/usr/bin/env bash
set -euo pipefail

REPO_ID="ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF"
QUANT="IQ3_XXS"
NGRAM="BF16"
TARGET_DIR="${LOCAL_LLM_MODELS_DIR:-$HOME/.local/share/local-llm/models/qwen4-35b-a3b}"
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: ./scripts/download_qwen4.sh [options]

Downloads Qwen4-35B-A3B GSQ-RCO GGUF weights and the shared layer-2 n-gram
table (streamed on demand from NVMe SSD via llama.cpp --load-mode mmap --lazy-mode on --ple).

Options:
  --quant <iq3_xxs|iq3_s>   Quantization build (default: iq3_xxs — 14.03 GB GPU, 100.2% recovery)
  --ngram <bf16|q8_0>       N-gram PLE shard precision (default: bf16 — 40.96 GB disk / 0 GB VRAM;
                            use q8_0 for 21.76 GB disk / 0 GB VRAM)
  --dir <path>              Target directory (default: ~/.local/share/local-llm/models/qwen4-35b-a3b)
  --dry-run                 Print commands without downloading
  -h, --help                Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --quant)
      case "${2:-}" in
        iq3_xxs|IQ3_XXS) QUANT="IQ3_XXS" ;;
        iq3_s|IQ3_S)     QUANT="IQ3_S" ;;
        *)
          echo "Invalid --quant '${2:-}'. Use 'iq3_xxs' or 'iq3_s'." >&2
          exit 2
          ;;
      esac
      shift 2
      ;;
    --ngram)
      case "${2:-}" in
        bf16|BF16) NGRAM="BF16" ;;
        q8_0|Q8_0) NGRAM="Q8_0" ;;
        *)
          echo "Invalid --ngram '${2:-}'. Use 'bf16' or 'q8_0'." >&2
          exit 2
          ;;
      esac
      shift 2
      ;;
    --dir)
      TARGET_DIR="${2:-}"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

MODEL_FILE="Qwen4-35B-A3B-GSQ-RCO-${QUANT}-00001-of-00002.gguf"
NGRAM_REL="ngram/Qwen4-35B-A3B-ngram-${NGRAM}.gguf"
LINK_FILE="Qwen4-35B-A3B-GSQ-RCO-${QUANT}-00002-of-00002.gguf"

HF_CMD=()
if command -v hf >/dev/null 2>&1; then
  HF_CMD=(hf download)
elif command -v huggingface-cli >/dev/null 2>&1; then
  HF_CMD=(huggingface-cli download)
else
  echo "Neither 'hf' nor 'huggingface-cli' was found on PATH." >&2
  echo "Install with: pip install -U \"huggingface_hub[cli]\"" >&2
  exit 1
fi

run_cmd() {
  if [[ "$DRY_RUN" -eq 1 ]]; then
    printf "  [dry-run] %s\n" "$*"
  else
    "$@"
  fi
}

echo "==> Downloading ${REPO_ID}"
echo "    Quant:      ${QUANT} (${MODEL_FILE})"
echo "    N-gram PLE: ${NGRAM} (${NGRAM_REL})"
echo "    Target dir: ${TARGET_DIR}"

run_cmd mkdir -p "$TARGET_DIR"
run_cmd "${HF_CMD[@]}" "$REPO_ID" \
  "$MODEL_FILE" \
  "$NGRAM_REL" \
  --local-dir "$TARGET_DIR"

# Verify both files are present, non-truncated, and carry a valid GGUF header
# before creating the compatibility symlink.
verify_gguf() {
  local file="$1" min_bytes="$2"
  if [[ ! -f "$file" ]]; then
    echo "Error: expected file missing after download: $file" >&2
    return 1
  fi
  local size
  size=$(stat -f%z "$file" 2>/dev/null || stat -c%s "$file" 2>/dev/null || echo 0)
  if (( size < min_bytes )); then
    echo "Error: $file looks truncated (${size} bytes, expected >= ${min_bytes}). Re-run the download." >&2
    return 1
  fi
  local magic
  magic=$(head -c 4 "$file")
  if [[ "$magic" != "GGUF" ]]; then
    echo "Error: $file is not a valid GGUF file (bad magic header). Re-run the download." >&2
    return 1
  fi
  return 0
}

if [[ "$DRY_RUN" -eq 0 ]]; then
  # Sanity floors: IQ3_XXS model ~14 GB, IQ3_S ~18 GB, BF16 n-gram ~41 GB, Q8_0 ~22 GB.
  local_min=10_000_000_000
  [[ "$QUANT" == "IQ3_S" ]] && local_min=13_000_000_000
  ngram_min=15_000_000_000
  [[ "$NGRAM" == "Q8_0" ]] && ngram_min=8_000_000_000
  verify_gguf "$TARGET_DIR/$MODEL_FILE" "$local_min"
  verify_gguf "$TARGET_DIR/$NGRAM_REL" "$ngram_min"
fi

# Optional compatibility symlink for llama.cpp invocations without explicit --ple
if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "  [dry-run] ln -sf ${NGRAM_REL} ${TARGET_DIR}/${LINK_FILE}"
else
  ln -sf "$NGRAM_REL" "$TARGET_DIR/$LINK_FILE"
fi

cat <<EOF

Ready!
  Model:  ${TARGET_DIR}/${MODEL_FILE}
  N-gram: ${TARGET_DIR}/${NGRAM_REL}

Example manual launch (24 GB M4 Pro, 64K context, SSD streaming):
  llama-server \\
    -m "${TARGET_DIR}/${MODEL_FILE}" \\
    --ple "${TARGET_DIR}/${NGRAM_REL}" \\
    --load-mode mmap --lazy-mode on -ngl 99 \\
    -fa on -c 65536 -ctk q4_0 -ctv q4_0 -ub 128 -b 512 -np 1 --jinja \\
    --no-mmproj --no-reasoning-preserve --reasoning-effort high \\
    --temp 1.0 --top-p 0.95 --top-k 20 \\
    --alias qwen4-35b-a3b --host 127.0.0.1 --port 8080
EOF
