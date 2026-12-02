# Inkling-2-Mini macOS Menu Bar Toggle & `pi` Harness Setup

Lightweight, zero-dependency local coding setup for running **`Inkling-2-Mini-pi-adapted`** (`metazero/Inkling-2-Mini-pi-adapted-GSQ-RCO-GGUF:IQ3_S`) via **`llama.cpp`** on a **24 GB Apple Silicon Mac** (tested on MacBook Pro M4 Pro, 24 GB unified memory, macOS).

Includes:
1. **One-Command macOS Installer (`install.sh`)** — checks/optionally installs Homebrew and Node.js 22, installs `llama-server` (`brew install llama.cpp`) and `pi` harness, builds and installs `InklingToggle.app` into `/Applications`, registers the local `llama-cpp` provider, and configures auto-compaction.
2. **Native macOS Menu Bar App (`InklingToggle.app`)** — one-click Start/Stop toggle for the local `llama-server` with live health indicator (`●` / `◐` / `○`), 64K / 32K context presets, and log viewer.
3. **Tuned `pi` Harness Configuration** — 64K context with `q4_0` KV cache, `--no-mmproj`, `--no-reasoning-preserve`, and calibrated auto-compaction (**4/4 PASS** on the local coding suite at ~29.7 tok/s).
4. **Reproducible Benchmarks (`benchmarks/`)** — automated coding evaluation scripts for the `pi` harness (`run_pi_eval.py`) and local agent experiments (`run_benchmark.py`).

---

## Quick Install (macOS Apple Silicon)

Prerequisites: **Homebrew** and **Node.js 22 (`npm`)** — both are checked in Step 1 of [`install.sh`](./install.sh) with optional auto-install prompts.

```bash
# Default 64K context + compaction preset
./install.sh

# Or 32K context preset (lower RAM usage)
./install.sh --context 32k

# Preview steps without modifying anything
./install.sh --dry-run

# Non-interactive (auto-approve optional brew / node@22 installs)
./install.sh --yes
```

What [`install.sh`](./install.sh) does:
1. Verifies/optionally installs **Homebrew** and **Node.js 22 (`brew install node@22`)**.
2. Installs **`llama-server`** (`brew install llama.cpp`).
3. Installs the **`pi` harness** (`npm install -g @earendil-works/pi-coding-agent`).
4. Builds **`InklingToggle.app`**, installs it to `/Applications/InklingToggle.app`, and launches it.
5. Registers the local `llama-cpp` (`inkling-2-mini-pi`) provider in `~/.pi/agent/models.json` (preserving any existing providers).
6. Merges tuned `compaction` settings into `~/.pi/agent/settings.json` (preserving any existing packages/settings).

---

## 1. Optimal `llama-server` Configuration (24 GB Apple Silicon)

### 64K Context (Recommended Daily Sweet Spot — ~29.7 tok/s, ~15% Free RAM)

```bash
llama-server \
  -hf metazero/Inkling-2-Mini-pi-adapted-GSQ-RCO-GGUF:IQ3_S \
  -fa on -c 65536 -ctk q4_0 -ctv q4_0 -ub 128 -b 512 -np 1 --jinja \
  --no-mmproj --no-reasoning-preserve \
  --chat-template-kwargs '{"reasoning_effort":"high"}' \
  --temp 0.8 --top-p 1.0 --min-p 0.05 \
  --alias inkling-2-mini-pi \
  --host 127.0.0.1 --port 8080
```

### 32K Context (Lower Memory Footprint — ~29.4 tok/s, ~28% Free RAM)

Change `-c 65536` to `-c 32768`.

**Why these flags matter on 24 GB:**
- `--no-mmproj`: skips auto-loading the BF16 vision projector (~1–2 GB RAM saved for text/code tasks).
- `--no-reasoning-preserve`: prevents past `reasoning_content` from filling the context window across multi-turn tool loops.
- `-ctk q4_0 -ctv q4_0 -ub 128 -b 512`: keeps 64K KV cache and Metal scratch buffers safely out of macOS swap.

---

## 2. macOS Menu Bar Toggle (`InklingToggle.app`)

Located in [`macos_menubar/`](./macos_menubar):
- [`InklingToggle.swift`](./macos_menubar/InklingToggle.swift) — native Swift/AppKit `NSStatusBar` app (`LSUIElement=true`, no Dock icon, zero third-party dependencies).
- [`build.sh`](./macos_menubar/build.sh) — compiles and ad-hoc signs `InklingToggle.app`.

### Build & Install to `/Applications`

```bash
./macos_menubar/build.sh
cp -R macos_menubar/InklingToggle.app /Applications/InklingToggle.app
open /Applications/InklingToggle.app
```

To launch automatically on login, add `/Applications/InklingToggle.app` under **System Settings → General → Login Items**.

### Menu Bar Controls
- **`● Inkling`** — healthy on `http://127.0.0.1:8080/health` (detects both app-managed and externally started servers)
- **`◐ Inkling`** — loading weights
- **`○ Inkling`** — stopped
- **Start / Stop Inkling**, **Context: 64K / 32K (q4_0 KV)**, **Open Server Log** (`/tmp/inkling-llama-server.log`), **Quit**.

---

## 3. Wiring to the `pi` Harness

### 1. Register the Local Provider (`~/.pi/agent/models.json`)

```bash
cat <<'EOF' > ~/.pi/agent/models.json
{
  "providers": {
    "llama-cpp": {
      "baseUrl": "http://127.0.0.1:8080/v1",
      "api": "openai-completions",
      "apiKey": "local",
      "models": [
        {
          "id": "inkling-2-mini-pi",
          "name": "Inkling-2-Mini-pi (local llama.cpp)",
          "reasoning": true,
          "input": ["text"],
          "cost": { "input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0 },
          "contextWindow": 65536,
          "maxTokens": 4096
        }
      ]
    }
  }
}
EOF
```

### 2. Tune Auto-Compaction (`~/.pi/agent/settings.json`)

Add inside `~/.pi/agent/settings.json` (for 64K context):

```json
"compaction": {
  "enabled": true,
  "reserveTokens": 10240,
  "keepRecentTokens": 16384
}
```

*(For 32K context, use `reserveTokens: 6144` and `keepRecentTokens: 8192`.)*

### 3. Run `pi` Without Heavy Extension Bloat

```bash
pi --no-extensions --no-mcp --no-skills --model llama-cpp/inkling-2-mini-pi
```

Optional `~/.zshrc` alias:
```bash
alias pi-local='pi --no-extensions --no-mcp --no-skills --model llama-cpp/inkling-2-mini-pi'
```

---

## 4. Repository Structure

```text
inlink2-macos-toggle/
├── README.md
├── install.sh                # Automated macOS installer (brew, llama-server, pi, app, config)
├── pyproject.toml
├── macos_menubar/
│   ├── InklingToggle.swift   # Native Swift/AppKit menu bar toggle
│   └── build.sh              # Builds & ad-hoc signs InklingToggle.app
└── benchmarks/
    ├── run_pi_eval.py        # 4-task pi harness coding benchmark
    └── run_benchmark.py      # Local coding task definitions & runner
```

---

## 5. Benchmarks & Empirical Findings (24 GB M4 Pro)

### `pi` Harness Evaluation (`benchmarks/run_pi_eval.py`)

```bash
PYTHONPATH=. python3 benchmarks/run_pi_eval.py
```

| Task | 32K (`28%` free RAM) | 64K (`15%` free RAM) | Verified |
|---|---|---|---|
| `bugfix_single_file` | 3 calls, 7,842 tok, 21.4s | 5 calls, 12,436 tok, 27.8s | **PASS** |
| `multifile_feature_and_fix` | 3 calls, 10,620 tok, 34.6s | 4 calls, 14,861 tok, 42.8s | **PASS** |
| `stateful_lru_cache_edges` | 2 calls, 7,414 tok, 26.6s | 3 calls, 10,240 tok, 42.9s | **PASS** |
| `long_context_20_modules` | 5 calls, 15,446 tok, 32.1s | 7 calls, 23,480 tok, 44.5s | **PASS** |
| **Total** | **4/4 PASS (avg 28.7s)** | **4/4 PASS (avg 39.5s)** | **100%** |

### Key Takeaways
- **Single-model `Inkling-2-Mini-pi-adapted` + deterministic rules outperformed dual-model System-1 (`/v1/systemone`) on 24 GB RAM:** tiny CPU-only decision models (`Laya` 421M) added noisy hints on multi-file edits, while larger decision models (`Kev-4B`) competed for Metal GPU memory or timed out on CPU. Spending the RAM headroom on a larger Inkling context (`32K–64K`) yielded much higher reliability.
- **Native OpenAI `tool_calls` + `pi` harness** cut iteration count and solve time dramatically compared to raw JSON-in-content prompting.
