#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONTEXT_PRESET="64k"
AUTO_YES=0
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: ./install.sh [options]

Installs and configures Inkling-2-Mini (llama-server), pi harness,
InklingToggle.app in /Applications, local provider registration, and compaction.

Options:
  --context <64k|32k>  Context window & compaction preset (default: 64k)
  -y, --yes            Auto-approve optional prerequisite installs (brew, node@22)
  --dry-run            Show planned steps without modifying the system
  -h, --help           Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --context)
      CONTEXT_PRESET="${2:-}"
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

case "$CONTEXT_PRESET" in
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
    echo "Invalid --context value '$CONTEXT_PRESET'. Use '64k' or '32k'." >&2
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
# Step 2: Install llama.cpp (llama-server) via Homebrew
# ---------------------------------------------------------------------------
log "Step 2/6: Installing llama-server (llama.cpp) via Homebrew"

if command -v llama-server >/dev/null 2>&1; then
  echo "llama-server already installed: $(command -v llama-server)"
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
# Step 4: Build InklingToggle.app and install to /Applications
# ---------------------------------------------------------------------------
log "Step 4/6: Building InklingToggle.app and installing to /Applications"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "swiftc not found. Install Xcode Command Line Tools first: xcode-select --install" >&2
  exit 1
fi

run_cmd chmod +x "$SCRIPT_DIR/macos_menubar/build.sh"
run_cmd "$SCRIPT_DIR/macos_menubar/build.sh"

# Stop any running InklingToggle instance before replacing the app bundle.
if [[ "$DRY_RUN" -eq 0 ]]; then
  while IFS= read -r pid; do
    [[ -n "$pid" ]] && kill "$pid" 2>/dev/null || true
  done < <(ps -eo pid=,comm= | awk '/InklingToggle$/ {print $1}')
  sleep 0.5
fi

run_cmd rm -rf /Applications/InklingToggle.app
run_cmd cp -R "$SCRIPT_DIR/macos_menubar/InklingToggle.app" /Applications/InklingToggle.app
run_cmd open /Applications/InklingToggle.app

# ---------------------------------------------------------------------------
# Step 5: Register local llama-cpp provider in ~/.pi/agent/models.json
# ---------------------------------------------------------------------------
log "Step 5/6: Registering local provider in ~/.pi/agent/models.json (${CTX_WINDOW} context)"

PI_AGENT_DIR="$HOME/.pi/agent"
MODELS_FILE="$PI_AGENT_DIR/models.json"
SETTINGS_FILE="$PI_AGENT_DIR/settings.json"

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "  [dry-run] Merge 'llama-cpp' provider (contextWindow=${CTX_WINDOW}) into $MODELS_FILE"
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
            "id": "inkling-2-mini-pi",
            "name": "Inkling-2-Mini-pi (local llama.cpp)",
            "reasoning": True,
            "input": ["text"],
            "cost": {"input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0},
            "contextWindow": ctx_window,
            "maxTokens": 4096,
        }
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
  - Menu bar app:    /Applications/InklingToggle.app
  - Provider config: $MODELS_FILE (contextWindow=${CTX_WINDOW})
  - Compaction:      $SETTINGS_FILE (reserveTokens=${RESERVE_TOKENS}, keepRecentTokens=${KEEP_RECENT_TOKENS})

Next steps:
  1. Click "○ Inkling" in your macOS menu bar -> "Start Inkling (${CTX_LABEL})"
  2. Run pi in any project folder:
       pi --no-extensions --no-mcp --no-skills --model llama-cpp/inkling-2-mini-pi
  3. (Optional) Add /Applications/InklingToggle.app to System Settings -> General -> Login Items.
EOF
