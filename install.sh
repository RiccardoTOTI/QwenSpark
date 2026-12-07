#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONTEXT_PRESET="64k"
MODEL_PRESET="qwen4-iq3-xxs"
NGRAM_PRESET="bf16"
DOWNLOAD_MODEL=0
AUTO_YES=0
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: ./install.sh [options]

Installs and configures LocalLLM Toggle (llama.cpp on Apple Silicon), pi harness,
LocalLLMToggle.app in /Applications, multi-model provider registration
(Qwen4-35B-A3B & Inkling-2-Mini), and calibrated auto-compaction.

Options:
  --model <qwen4-iq3-xxs|qwen4-iq3-s|inkling-2-mini>
                            Default model profile (default: qwen4-iq3-xxs)
  --context <32k|64k|128k>  Context window & compaction preset (default: 64k)
  --ngram <bf16|q8_0>       Qwen4 n-gram shard precision if downloading (default: bf16)
  --download-model          Download selected Qwen4 GGUF + n-gram shard via hf CLI
  -y, --yes                 Auto-approve optional prerequisite installs (brew, node@22)
  --dry-run                 Show planned steps without modifying the system
  -h, --help                Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --model)
      MODEL_PRESET="${2:-}"
      shift 2
      ;;
    --context)
      CONTEXT_PRESET="${2:-}"
      shift 2
      ;;
    --ngram)
      NGRAM_PRESET="${2:-}"
      shift 2
      ;;
    --download-model)
      DOWNLOAD_MODEL=1
      shift
      ;;
    -y|--yes)
      AUTO_YES=1
      shift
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

case "$MODEL_PRESET" in
  qwen4-iq3-xxs)
    DEFAULT_PI_MODEL="llama-cpp/qwen4-35b-a3b:high"
    QWEN4_QUANT="iq3_xxs"
    ;;
  qwen4-iq3-s)
    DEFAULT_PI_MODEL="llama-cpp/qwen4-35b-a3b:high"
    QWEN4_QUANT="iq3_s"
    ;;
  inkling-2-mini)
    DEFAULT_PI_MODEL="llama-cpp/inkling-2-mini-pi"
    QWEN4_QUANT=""
    ;;
  *)
    echo "Invalid --model value '$MODEL_PRESET'. Use 'qwen4-iq3-xxs', 'qwen4-iq3-s', or 'inkling-2-mini'." >&2
    exit 2
    ;;
esac

case "$CONTEXT_PRESET" in
  128k|128K)
    CTX_LABEL="128K"
    CTX_WINDOW=131072
    RESERVE_TOKENS=16384
    KEEP_RECENT_TOKENS=32768
    ;;
  64k|64K)
    CTX_LABEL="64K"
    CTX_WINDOW=65536
    RESERVE_TOKENS=10240
    KEEP_RECENT_TOKENS=16384
    ;;
  32k|32K)
    CTX_LABEL="32K"
    CTX_WINDOW=32768
    RESERVE_TOKENS=6144
    KEEP_RECENT_TOKENS=8192
    ;;
  *)
    echo "Invalid --context value '$CONTEXT_PRESET'. Use '32k', '64k', or '128k'." >&2
    exit 2
    ;;
esac

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "This installer targets macOS (Apple Silicon)." >&2
  exit 1
fi

log() {
  printf "\n==> %s\n" "$1"
}

run_cmd() {
  if [[ "$DRY_RUN" -eq 1 ]]; then
    printf "  [dry-run] %s\n" "$*"
  else
    "$@"
  fi
}

confirm() {
  local prompt="$1"
  if [[ "$AUTO_YES" -eq 1 ]]; then
    return 0
  fi
  if [[ ! -t 0 ]]; then
    return 1
  fi
  local reply
  read -r -p "$prompt [y/N]: " reply
  [[ "$reply" =~ ^[Yy]([Ee][Ss])?$ ]]
}

# ---------------------------------------------------------------------------
# Step 1: Prerequisites (Homebrew + Node.js 22 / npm)
# ---------------------------------------------------------------------------
log "Step 1/6: Checking prerequisites (Homebrew & Node.js 22)"

if ! command -v brew >/dev/null 2>&1; then
  if [[ -x /opt/homebrew/bin/brew ]]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"
  elif [[ -x /usr/local/bin/brew ]]; then
    eval "$(/usr/local/bin/brew shellenv)"
  fi
fi

if ! command -v brew >/dev/null 2>&1; then
  echo "Homebrew is not installed."
  if confirm "Install Homebrew now?"; then
    run_cmd /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    if [[ "$DRY_RUN" -eq 0 && -x /opt/homebrew/bin/brew ]]; then
      eval "$(/opt/homebrew/bin/brew shellenv)"
    fi
  else
    echo "Homebrew is required. Install from https://brew.sh and re-run ./install.sh." >&2
    exit 1
  fi
else
  echo "Homebrew found: $(brew --version | head -n 1)"
fi

ensure_node22_path() {
  local node22_prefix
  if node22_prefix="$(brew --prefix node@22 2>/dev/null)" && [[ -d "$node22_prefix/bin" ]]; then
    export PATH="$node22_prefix/bin:$PATH"
  fi
}

ensure_node22_path

node_major=0
if command -v node >/dev/null 2>&1; then
  node_major="$(node -v | sed -E 's/^v([0-9]+).*/\1/')"
fi

if [[ "$node_major" -lt 22 ]] || ! command -v npm >/dev/null 2>&1; then
  echo "Node.js >= 22 with npm is required for the pi harness (found major version: ${node_major})."
  if confirm "Install node@22 via Homebrew now?"; then
    run_cmd brew install node@22
    ensure_node22_path
  else
    echo "Skipping node@22 install; pi installation may fail if Node >= 22 is unavailable."
  fi
else
  echo "Node & npm found: $(node -v) / npm $(npm -v)"
fi

# ---------------------------------------------------------------------------
# Step 2: Install / verify llama.cpp (llama-server) via Homebrew
# ---------------------------------------------------------------------------
log "Step 2/6: Installing/verifying llama-server (llama.cpp) via Homebrew"

if command -v llama-server >/dev/null 2>&1; then
  echo "llama-server already installed: $(command -v llama-server) ($(llama-server --version 2>&1 | head -n 1))"
  if ! llama-server --help 2>&1 | grep -q -- "--lazy-mode"; then
    echo "Warning: installed llama-server lacks --lazy-mode/--ple (required for Qwen4 SSD streaming)."
    echo "         Run 'brew upgrade llama.cpp' (requires llama.cpp >= 1.1.1)."
  elif [[ -f /opt/homebrew/lib/libllama.dylib ]] && ! strings /opt/homebrew/lib/libllama.dylib 2>/dev/null | grep -qx "qwen4"; then
    echo "Warning: installed llama.cpp lacks Qwen4 architecture/pre-tokenizer support."
    echo "         Run 'brew upgrade llama.cpp' (requires llama.cpp >= 1.1.1)."
  fi
else
  run_cmd brew install llama.cpp
fi

# ---------------------------------------------------------------------------
# Step 3: Install pi harness
# ---------------------------------------------------------------------------
log "Step 3/6: Installing pi harness"

export PATH="$HOME/.local/bin:$PATH"
if command -v pi >/dev/null 2>&1; then
  echo "pi already installed: $(command -v pi)"
else
  if ! command -v npm >/dev/null 2>&1; then
    echo "npm not found on PATH; install node@22 first and re-run." >&2
    exit 1
  fi
  run_cmd npm install -g @earendil-works/pi-coding-agent
fi

# ---------------------------------------------------------------------------
# Step 4: Build LocalLLMToggle.app and install to /Applications
# ---------------------------------------------------------------------------
log "Step 4/6: Building LocalLLMToggle.app and installing to /Applications"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "swiftc not found. Install Xcode Command Line Tools first: xcode-select --install" >&2
  exit 1
fi

run_cmd chmod +x "$SCRIPT_DIR/macos_menubar/build.sh" "$SCRIPT_DIR/scripts/download_qwen4.sh"
run_cmd "$SCRIPT_DIR/macos_menubar/build.sh"

# Stop any running LocalLLMToggle or legacy InklingToggle instance before replacing.
if [[ "$DRY_RUN" -eq 0 ]]; then
  while IFS= read -r pid; do
    [[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true
  done < <(ps -eo pid=,comm= | awk '/(LocalLLMToggle|InklingToggle)$/ {print $1}')
  sleep 0.5
fi

run_cmd rm -rf /Applications/LocalLLMToggle.app
run_cmd cp -R "$SCRIPT_DIR/macos_menubar/LocalLLMToggle.app" /Applications/LocalLLMToggle.app

# Ensure the copied app is not quarantined and keeps a valid (ad-hoc) signature,
# so it can launch without Gatekeeper prompts or TCC issues.
if [[ "$DRY_RUN" -eq 0 ]]; then
  xattr -dr com.apple.quarantine /Applications/LocalLLMToggle.app 2>/dev/null || true
  codesign --force --deep --sign - /Applications/LocalLLMToggle.app 2>/dev/null || \
    echo "Warning: ad-hoc codesign failed; the app may need 'codesign --force -s -' manually."
fi

# Pre-configure menu bar app defaults to match installer flags
if [[ "$DRY_RUN" -eq 0 ]]; then
  defaults write local.llm.toggle LocalLLMToggle.selectedModel -string "$MODEL_PRESET"
  defaults write local.llm.toggle LocalLLMToggle.selectedContext -int "$CTX_WINDOW"
fi

if [[ "$DOWNLOAD_MODEL" -eq 1 && -n "$QWEN4_QUANT" ]]; then
  log "Downloading Qwen4-35B-A3B (${QWEN4_QUANT}) + n-gram (${NGRAM_PRESET})"
  if [[ "$DRY_RUN" -eq 1 ]]; then
    "$SCRIPT_DIR/scripts/download_qwen4.sh" --quant "$QWEN4_QUANT" --ngram "$NGRAM_PRESET" --dry-run
  else
    "$SCRIPT_DIR/scripts/download_qwen4.sh" --quant "$QWEN4_QUANT" --ngram "$NGRAM_PRESET"
  fi
fi

run_cmd open /Applications/LocalLLMToggle.app

# ---------------------------------------------------------------------------
# Step 5: Register local llama-cpp provider in ~/.pi/agent/models.json
# ---------------------------------------------------------------------------
log "Step 5/6: Registering local provider in ~/.pi/agent/models.json (${CTX_WINDOW} context)"

PI_AGENT_DIR="$HOME/.pi/agent"
MODELS_FILE="$PI_AGENT_DIR/models.json"
SETTINGS_FILE="$PI_AGENT_DIR/settings.json"

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "  [dry-run] Merge 'llama-cpp' provider (qwen4-35b-a3b + inkling-2-mini-pi, contextWindow=${CTX_WINDOW}) into $MODELS_FILE"
else
  mkdir -p "$PI_AGENT_DIR"
  python3 - "$MODELS_FILE" "$CTX_WINDOW" <<'PY'
import json, sys
from pathlib import Path

path = Path(sys.argv[1])
ctx_window = int(sys.argv[2])

data = {}
if path.exists():
    try:
        loaded = json.loads(path.read_text(encoding="utf-8"))
        if isinstance(loaded, dict):
            data = loaded
    except json.JSONDecodeError:
        pass

providers = data.setdefault("providers", {})
if not isinstance(providers, dict):
    providers = {}
    data["providers"] = providers

providers["llama-cpp"] = {
    "baseUrl": "http://127.0.0.1:8080/v1",
    "api": "openai-completions",
    "apiKey": "local",
    "models": [
        {
            "id": "qwen4-35b-a3b",
            "name": "Qwen4-35B-A3B GSQ-RCO (local llama.cpp + SSD streaming)",
            "reasoning": True,
            "input": ["text"],
            "cost": {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0},
            "contextWindow": ctx_window,
            "maxTokens": 8192,
        },
        {
            "id": "inkling-2-mini-pi",
            "name": "Inkling-2-Mini-pi (local llama.cpp)",
            "reasoning": True,
            "input": ["text"],
            "cost": {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0},
            "contextWindow": min(ctx_window, 65536),
            "maxTokens": 4096,
        },
    ],
}

path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
print(f"Updated {path}")
PY
fi

# ---------------------------------------------------------------------------
# Step 6: Configure auto-compaction in ~/.pi/agent/settings.json
# ---------------------------------------------------------------------------
log "Step 6/6: Configuring auto-compaction in ~/.pi/agent/settings.json"

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "  [dry-run] Merge compaction (reserveTokens=${RESERVE_TOKENS}, keepRecentTokens=${KEEP_RECENT_TOKENS}) into $SETTINGS_FILE"
else
  python3 - "$SETTINGS_FILE" "$RESERVE_TOKENS" "$KEEP_RECENT_TOKENS" <<'PY'
import json, sys
from pathlib import Path

path = Path(sys.argv[1])
reserve_tokens = int(sys.argv[2])
keep_recent = int(sys.argv[3])

data = {}
if path.exists():
    try:
        loaded = json.loads(path.read_text(encoding="utf-8"))
        if isinstance(loaded, dict):
            data = loaded
    except json.JSONDecodeError:
        pass

data["compaction"] = {
    "enabled": True,
    "reserveTokens": reserve_tokens,
    "keepRecentTokens": keep_recent,
}

path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
print(f"Updated {path}")
PY
fi

cat <<EOF

Done! Summary:
  - llama-server:    $(command -v llama-server 2>/dev/null || echo "planned via brew")
  - pi harness:      $(command -v pi 2>/dev/null || echo "planned via npm")
  - Menu bar app:    /Applications/LocalLLMToggle.app (default: ${MODEL_PRESET}, ${CTX_LABEL})
  - Provider config: $MODELS_FILE (qwen4-35b-a3b + inkling-2-mini-pi, contextWindow=${CTX_WINDOW})
  - Compaction:      $SETTINGS_FILE (reserveTokens=${RESERVE_TOKENS}, keepRecentTokens=${KEEP_RECENT_TOKENS})

Next steps:
  1. If using Qwen4-35B-A3B and you haven't downloaded the weights yet:
       ./scripts/download_qwen4.sh --quant ${QWEN4_QUANT:-iq3_xxs} --ngram ${NGRAM_PRESET}
  2. Click "○ LLM" in your macOS menu bar -> Start server (${CTX_LABEL})
  3. Run pi in any project folder:
       pi --no-extensions --no-mcp --no-skills --model ${DEFAULT_PI_MODEL}
  4. (Optional) Add /Applications/LocalLLMToggle.app to System Settings -> General -> Login Items.
EOF
