#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODE_PRESET="strata-t1"
AUTO_YES=0
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: ./install.sh [options]

Installs and configures QwenSpark for Qwen4-35B-A3B (Strata-Metal on Apple Silicon),
pi harness, QwenSpark.app in /Applications, local provider registration,
and calibrated auto-compaction.

Options:
  --mode <strata-t1|strata-t3|nemochonk|muse-glimmer>
                            Default Strata-Metal mode (default: strata-t1)
  -y, --yes                 Auto-approve optional prerequisite installs (brew, node@22)
  --dry-run                 Show planned steps without modifying the system
  -h, --help                Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode)
      MODE_PRESET="${2:-}"
      shift 2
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

case "$MODE_PRESET" in
  strata-t1|t1)
    MODE_PRESET="strata-t1"
    DEFAULT_PI_MODEL="qwenspark/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS:high"
    ;;
  strata-t3|t3)
    MODE_PRESET="strata-t3"
    DEFAULT_PI_MODEL="qwenspark/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-Looped-T3:high"
    ;;
  nemochonk|nc)
    MODE_PRESET="nemochonk"
    DEFAULT_PI_MODEL="qwenspark/NemoChonk-Nano-95B-Metal"
    ;;
  muse-glimmer|muse)
    MODE_PRESET="muse-glimmer"
    DEFAULT_PI_MODEL="qwenspark/Muse-Glimmer-1.5-30B-Metal:high"
    ;;
  *)
    echo "Invalid --mode value '$MODE_PRESET'. Use 'strata-t1', 'strata-t3', 'nemochonk', or 'muse-glimmer'." >&2
    exit 2
    ;;
esac

CTX_WINDOW=524288
RESERVE_TOKENS=16384
KEEP_RECENT_TOKENS=32768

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
log "Step 1/5: Checking prerequisites (Homebrew & Node.js 22)"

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
# Step 2: Install pi harness
# ---------------------------------------------------------------------------
log "Step 2/5: Installing pi harness"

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
# Step 3: Build QwenSpark.app and install to /Applications
# ---------------------------------------------------------------------------
log "Step 3/5: Building QwenSpark.app and installing to /Applications"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "swiftc not found. Install Xcode Command Line Tools first: xcode-select --install" >&2
  exit 1
fi

run_cmd chmod +x "$SCRIPT_DIR/macos_menubar/build.sh"
run_cmd "$SCRIPT_DIR/macos_menubar/build.sh"

# Stop any running QwenSpark (or legacy LocalLLMToggle) instance before replacing.
if [[ "$DRY_RUN" -eq 0 ]]; then
  while IFS= read -r pid; do
    [[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true
  done < <(ps -eo pid=,comm= | awk '/(QwenSpark|LocalLLMToggle)$/ {print $1}')
  sleep 0.5
fi

run_cmd rm -rf /Applications/QwenSpark.app /Applications/LocalLLMToggle.app
run_cmd cp -R "$SCRIPT_DIR/macos_menubar/QwenSpark.app" /Applications/QwenSpark.app

# Ensure the copied app is not quarantined and keeps a valid (ad-hoc) signature,
# so it can launch without Gatekeeper prompts or TCC issues.
if [[ "$DRY_RUN" -eq 0 ]]; then
  xattr -dr com.apple.quarantine /Applications/QwenSpark.app 2>/dev/null || true
  codesign --force --deep --sign - /Applications/QwenSpark.app 2>/dev/null || \
    echo "Warning: ad-hoc codesign failed; the app may need 'codesign --force -s -' manually."
fi

# Pre-configure menu bar app defaults to match installer flags
if [[ "$DRY_RUN" -eq 0 ]]; then
  defaults write com.riccardototi.qwenspark QwenSpark.selectedEngine -string "$MODE_PRESET"
fi

run_cmd open /Applications/QwenSpark.app

# ---------------------------------------------------------------------------
# Step 4: Register local qwenspark (Strata-Metal) provider in ~/.pi/agent/models.json
# ---------------------------------------------------------------------------
log "Step 4/5: Registering local provider in ~/.pi/agent/models.json (${CTX_WINDOW} context)"

PI_AGENT_DIR="$HOME/.pi/agent"
MODELS_FILE="$PI_AGENT_DIR/models.json"
SETTINGS_FILE="$PI_AGENT_DIR/settings.json"

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "  [dry-run] Merge 'qwenspark' provider (Strata-Metal, contextWindow=${CTX_WINDOW}) into $MODELS_FILE"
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

providers["qwenspark"] = {
    "baseUrl": "http://127.0.0.1:8080/v1",
    "api": "openai-completions",
    "apiKey": "local",
    "models": [
        {
            "id": "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS",
            "name": "Qwen4-35B-A3B (Strata-Metal T=1 · 512K)",
            "reasoning": True,
            "input": ["text"],
            "cost": {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0},
            "contextWindow": ctx_window,
            "maxTokens": 32768,
        },
        {
            "id": "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-Looped-T3",
            "name": "Qwen4-35B-A3B (Strata-Metal Looped T=3 · 512K)",
            "reasoning": True,
            "input": ["text"],
            "cost": {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0},
            "contextWindow": ctx_window,
            "maxTokens": 32768,
        },
        {
            "id": "NemoChonk-Nano-95B-Metal",
            "name": "NemoChonk-Nano-95B-A7B (Strata-Metal SSD Stream · 128K)",
            "reasoning": True,
            "input": ["text"],
            "cost": {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0},
            "contextWindow": 131072,
            "maxTokens": 32768,
        },
        {
            "id": "Muse-Glimmer-1.5-30B-Metal",
            "name": "Muse-Glimmer-1.5-30B GSQ-RCO-IQ3_S + DFlash-2 (Strata-Metal 128K)",
            "reasoning": True,
            "input": ["text"],
            "cost": {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0},
            "contextWindow": 131072,
            "maxTokens": 32768,
        },
    ],
}

path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
print(f"Updated {path}")
PY
fi

# ---------------------------------------------------------------------------
# Step 5: Configure auto-compaction in ~/.pi/agent/settings.json
# ---------------------------------------------------------------------------
log "Step 5/5: Configuring auto-compaction in ~/.pi/agent/settings.json"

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

if [[ "$MODE_PRESET" == "nemochonk" ]]; then
  SUMMARY_CTX="128K"
  START_LABEL="Start NemoChonk 95B (128K)"
elif [[ "$MODE_PRESET" == "muse-glimmer" ]]; then
  SUMMARY_CTX="128K"
  START_LABEL="Start Muse 30B (128K)"
else
  SUMMARY_CTX="512K"
  START_LABEL="Start Strata T1 (512K)"
fi

cat <<EOF

Done! Summary:
  - pi harness:      $(command -v pi 2>/dev/null || echo "planned via npm")
  - Menu bar app:    /Applications/QwenSpark.app (default: ${MODE_PRESET}, ${SUMMARY_CTX})
  - Provider config: $MODELS_FILE (qwenspark, contextWindow=${CTX_WINDOW})
  - Compaction:      $SETTINGS_FILE (reserveTokens=${RESERVE_TOKENS}, keepRecentTokens=${KEEP_RECENT_TOKENS})

Next steps:
  1. Click "○ Qwen4" (or "○ NemoChonk" / "○ Muse 30B") in your macOS menu bar -> Tools & Setup -> Install / Update Strata-Metal...
  2. Click "${START_LABEL}" in your macOS menu bar
  3. Run pi in any project folder:
       pi --no-extensions --no-mcp --no-skills --model ${DEFAULT_PI_MODEL}
  4. (Optional) Enable "Start at Login" from Preferences.
EOF
