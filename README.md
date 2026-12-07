# LocalLLM Toggle — macOS Apple Silicon Inference & `pi` Harness Setup

Lightweight, zero-dependency local LLM inference toolkit for **24 GB Apple Silicon Macs** (tested on **MacBook Pro M4 Pro, 24 GB unified memory, macOS**) powered by **`llama.cpp`**, native **NVMe SSD streaming (`--load-mode mmap --lazy-mode on --ple`)**, and the **`pi`** coding harness.

Supported local model profiles out of the box:
- **`Qwen4-35B-A3B` GSQ-RCO** (`ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF`, **`IQ3_XXS`** recommended / `IQ3_S` optional) — 35B MoE (3B active) + 20.5B SSD-streamed n-gram table, hybrid Gated DeltaNet + Qwen Sparse Attention.
- **`Inkling-2-Mini-pi-adapted`** (`metazero/Inkling-2-Mini-pi-adapted-GSQ-RCO-GGUF:IQ3_S`) — lightweight coding model via Hugging Face auto-cache.

Includes:
1. **One-Command macOS Installer (`install.sh`)** — checks/optionally installs Homebrew and Node.js 22, installs/verifies `llama-server` (`brew install llama.cpp`) and `pi` harness, builds and installs `LocalLLMToggle.app` into `/Applications`, registers both local models under the `llama-cpp` provider, and configures calibrated auto-compaction.
2. **Qwen4 SSD-Streaming Downloader (`scripts/download_qwen4.sh`)** — downloads the selected `IQ3_XXS` / `IQ3_S` weights plus the shared layer-2 n-gram shard (`BF16` or `Q8_0`).
3. **Native macOS Menu Bar App (`LocalLLMToggle.app`)** — one-click Start/Stop toggle with live health indicator (`●` / `◐` / `○`), model switcher (`Qwen4 IQ3_XXS`, `Qwen4 IQ3_S`, `Inkling-2-Mini`), `32K / 64K / 128K` context presets, optional Speculative MTP toggle, and log/models folder shortcuts.
4. **Reproducible Benchmarks (`benchmarks/`)** — automated coding evaluation scripts for the `pi` harness (`run_pi_eval.py`) and local agent experiments (`run_benchmark.py`).

---

## Quick Install (macOS Apple Silicon)

Prerequisites: **Homebrew**, **Node.js 22 (`npm`)**, and **`hf` CLI** (`pip install -U "huggingface_hub[cli]"` for downloading Qwen4).

```bash
# Default: Qwen4-35B-A3B (IQ3_XXS) + 64K context + compaction preset
./install.sh

# Also download Qwen4 IQ3_XXS + BF16 n-gram shard during install
./install.sh --download-model

# Or use the smaller Q8_0 n-gram shard (21.8 GB disk instead of 41.0 GB, 0 GB VRAM either way)
./install.sh --download-model --ngram q8_0

# Other presets: 32K (low RAM) or 128K (long context on Qwen4 hybrid attention)
./install.sh --context 128k

# Preview steps without modifying anything
./install.sh --dry-run
```

Or download Qwen4 weights separately at any time:

```bash
# Recommended for 24 GB M4 Pro (IQ3_XXS + BF16 n-gram streamed from SSD)
./scripts/download_qwen4.sh --quant iq3_xxs --ngram bf16

# Lower disk usage option (21.76 GB n-gram shard instead of 40.96 GB)
./scripts/download_qwen4.sh --quant iq3_xxs --ngram q8_0
```

---

## 1. Hardware Trade-Off Analysis: `IQ3_XXS` vs `IQ3_S` on 24 GB M4 Pro

On a **24 GB Apple Silicon Mac**, macOS caps default Metal wired memory at ~75% (~18 GB), and macOS + IDE/browser need ~4–6 GB.

| Metric | **`IQ3_XXS` (3.25 bpw) — Recommended** | `IQ3_S` (3.50 bpw) |
|---|---|---|
| Shard 1 file size | **15.54 GB** | 16.61 GB |
| **Metal GPU footprint (`-ngl 99`)** | **14.03 GB** (~13.07 GiB) | 15.11 GB (~14.07 GiB) |
| Token embedding (`token_embd`, BF16, CPU mmap) | 1.02 GB (lazy mmap) | 1.02 GB (lazy mmap) |
| Layer-2 N-gram PLE (`--ple`, SSD-streamed) | **0 GB VRAM** (40.96 GB BF16 or 21.76 GB Q8_0 on NVMe) | **0 GB VRAM** |
| Optional MTP draft layer (`--spec-type draft-mtp`) | +0.49 GB | +0.49 GB |
| **5-Benchmark Task Avg (`xhigh`)** | **76.08 (100.2% of BF16 base)** | 74.67 (98.4% of BF16 base) |
| Agentic coding (`TB 2.1` / `DeepSWE`) | **62.9 / 63.7** | 59.6 / 61.1 |
| Usable context on 24 GB RAM (`q4_0` KV) | **64K daily · 128K viable** | 32K–64K (tighter headroom) |

**Why `IQ3_XXS` wins on 24 GB M4 Pro:**
1. **Equal or better quality:** In ISTA-DASLab's official evaluation, `IQ3_XXS` reaches **100.2%** of the BF16 base model (outperforming `IQ3_S` on AIME25, GPQA-D, Terminal-Bench 2.1, and DeepSWE within benchmark noise).
2. **+1.08 GB extra Metal headroom:** Keeping the GPU core at **14.03 GB** instead of 15.11 GB leaves **~3.5–4.0 GB** of Metal headroom for KV cache, Gated DeltaNet recurrent states, compute scratch buffers, and optional MTP speculative decoding without triggering macOS swap thrashing.
3. **Hybrid Attention makes 64K–128K context cheap:** Qwen4-35B-A3B uses **30 Gated DeltaNet linear-attention layers** (constant $O(1)$ state, independent of context length) and only **10 Qwen Sparse Attention layers** that allocate KV cache. Combined with `-fa on -ctk q4_0 -ctv q4_0`, **64K** is rock-solid for daily use and **128K** is viable for large codebases.

### How `llama.cpp` SSD Streaming Works for Qwen4

Qwen4-35B-A3B's 20.5B-parameter layer-2 n-gram table (`ngram/Qwen4-35B-A3B-ngram-*.gguf`) is a sparse lookup table (only a few row reads per token, never a matrix multiplication). Passing:

```bash
--ple <path/to/ngram.gguf> --load-mode mmap --lazy-mode on -ngl 99
```

instructs `llama.cpp` (PR `ggml-org/llama.cpp#33626` / Homebrew `llama.cpp >= 1.1.1`) to keep the 14.03 GB MoE+attention core resident on Metal GPU while **memory-mapping and lazily streaming n-gram rows on demand directly from the Apple Silicon NVMe SSD** — avoiding pinning 21–41 GB in unified RAM.

---

## 2. Optimal `llama-server` Commands (24 GB Apple Silicon)

### Qwen4-35B-A3B (`IQ3_XXS`, 64K Context + NVMe SSD Streaming — Recommended)

```bash
llama-server \
  -m ~/.local/share/local-llm/models/qwen4-35b-a3b/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf \
  --ple ~/.local/share/local-llm/models/qwen4-35b-a3b/ngram/Qwen4-35B-A3B-ngram-BF16.gguf \
  --load-mode mmap --lazy-mode on -ngl 99 \
  -fa on -c 65536 -ctk q4_0 -ctv q4_0 -ub 128 -b 512 -np 1 --jinja \
  --no-mmproj --no-reasoning-preserve --reasoning-effort high \
  --temp 1.0 --top-p 0.95 --top-k 20 \
  --alias qwen4-35b-a3b \
  --host 127.0.0.1 --port 8080
```

- **Long context (`128K`):** change `-c 65536` to `-c 131072`.
- **Low RAM (`32K`):** change `-c 65536` to `-c 32768`.
- **Optional Speculative Decoding (+10–30% tok/s, +0.49 GB VRAM):** append `--spec-type draft-mtp --spec-draft-n-max 2`.

### Inkling-2-Mini (`IQ3_S`, 64K Context — Lightweight Fallback)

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

**Why these flags matter on 24 GB:**
- `--load-mode mmap --lazy-mode on --ple ...`: streams Qwen4's 20.5B n-gram table on demand from NVMe SSD instead of filling RAM.
- `--no-mmproj`: skips auto-loading the BF16 vision projector (~0.9–2 GB RAM saved for text/code tasks).
- `--no-reasoning-preserve`: prevents past `reasoning_content` from filling the context window across multi-turn tool loops.
- `-ctk q4_0 -ctv q4_0 -ub 128 -b 512`: keeps KV cache and Metal scratch buffers safely out of macOS swap.

---

## 3. macOS Menu Bar Toggle (`LocalLLMToggle.app`)

Located in [`macos_menubar/`](./macos_menubar):
- [`LocalLLMToggle.swift`](./macos_menubar/LocalLLMToggle.swift) — native Swift/AppKit `NSStatusBar` app (`LSUIElement=true`, no Dock icon, zero third-party dependencies).
- [`build.sh`](./macos_menubar/build.sh) — compiles and ad-hoc signs `LocalLLMToggle.app`.

### Build & Install to `/Applications`

```bash
./macos_menubar/build.sh
cp -R macos_menubar/LocalLLMToggle.app /Applications/LocalLLMToggle.app
open /Applications/LocalLLMToggle.app
```

To launch automatically on login, use the **Launch at Login** menu item (or add `/Applications/LocalLLMToggle.app` under **System Settings → General → Login Items**).

### Menu Bar Controls
- **`● Qwen4 XXS` / `● Inkling` / `● LLM`** — healthy on `http://127.0.0.1:8080/health` (detects both app-managed and externally started servers)
- **`◐ ...`** — loading weights
- **`○ LLM`** — stopped
- **Memory graph:** a live sparkline of the model's memory footprint is drawn next to the status icon (toggleable via "Show Memory Graph in Menu Bar"). Opening the menu shows a larger history chart (model vs system-wide memory), plus current values: `Model memory: X.X GB of 24 GB (NN%)` and system used/free/compressed.
- **Model Profile:** switch between `Qwen4-35B-A3B (IQ3_XXS)`, `Qwen4-35B-A3B (IQ3_S)`, and `Inkling-2-Mini (IQ3_S)` (persisted across restarts)
- **Context Window:** `32K` / `64K` / `128K` (`q4_0` KV cache)
- **Qwen4 Speculative MTP (+0.5 GB VRAM):** toggle `--spec-type draft-mtp --spec-draft-n-max 2`
- **Port:** configurable llama-server port (default `8080`); changing it restarts an app-managed server automatically
- **Throughput:** live prompt/generation tok/s from llama-server `/metrics` (the app starts managed servers with `--metrics`)
- **KV context:** largest observed sequence length vs. the configured context size (⚠️ above 90%)
- **Crash auto-restart:** an app-managed server that exits unexpectedly is relaunched up to 3 times with backoff
- **Memory alerts:** a warning appears when system memory pressure exceeds 85%
- **Open Server Log** (`/tmp/local-llm-llama-server.log`), **Open Models Folder** (`~/.local/share/local-llm/models/qwen4-35b-a3b`), **Quit**.

---

## 4. Wiring to the `pi` Harness

### 1. Local Provider (`~/.pi/agent/models.json`)

`install.sh` automatically registers both local models under `llama-cpp`:

```json
{
  "providers": {
    "llama-cpp": {
      "baseUrl": "http://127.0.0.1:8080/v1",
      "api": "openai-completions",
      "apiKey": "local",
      "models": [
        {
          "id": "qwen4-35b-a3b",
          "name": "Qwen4-35B-A3B GSQ-RCO (local llama.cpp + SSD streaming)",
          "reasoning": true,
          "input": ["text"],
          "cost": { "input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0 },
          "contextWindow": 65536,
          "maxTokens": 8192
        },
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
```

### 2. Tuned Auto-Compaction (`~/.pi/agent/settings.json`)

| Context Preset | `reserveTokens` | `keepRecentTokens` |
|---|---|---|
| `32K` (`32768`) | `6144` | `8192` |
| `64K` (`65536`) | `10240` | `16384` |
| `128K` (`131072`) | `16384` | `32768` |

### 3. Run `pi` Without Heavy Extension Bloat

> **Note for Qwen4:** Qwen4's chat template supports `reasoning_effort` values `low`, `high`, and `xhigh` (not `medium`, which is `pi`'s default). Append `:high` (or pass `--thinking high`).

```bash
# Qwen4-35B-A3B
pi --no-extensions --no-mcp --no-skills --model llama-cpp/qwen4-35b-a3b:high

# Inkling-2-Mini
pi --no-extensions --no-mcp --no-skills --model llama-cpp/inkling-2-mini-pi
```

Optional `~/.zshrc` aliases:
```bash
alias pi-qwen4='pi --no-extensions --no-mcp --no-skills --model llama-cpp/qwen4-35b-a3b:high'
alias pi-inkling='pi --no-extensions --no-mcp --no-skills --model llama-cpp/inkling-2-mini-pi'
```

---

## 5. Repository Structure

```text
local-llm-macos/
├── README.md
├── install.sh                    # Automated macOS installer (brew, llama-server, pi, app, config)
├── pyproject.toml
├── scripts/
│   └── download_qwen4.sh         # Downloads Qwen4-35B-A3B GGUF + n-gram PLE shard
├── macos_menubar/
│   ├── LocalLLMToggle.swift      # Native Swift/AppKit multi-model menu bar toggle
│   └── build.sh                  # Builds & ad-hoc signs LocalLLMToggle.app
└── benchmarks/
    ├── run_pi_eval.py            # 4-task standalone pi harness coding benchmark
    └── run_benchmark.py          # Local coding task definitions & runner
```

---

## 6. Benchmarks & Empirical Findings (24 GB M4 Pro)

### `pi` Harness Evaluation (`benchmarks/run_pi_eval.py`)

```bash
# Evaluate Qwen4-35B-A3B (default, --thinking high)
PYTHONPATH=. python3 benchmarks/run_pi_eval.py

# Evaluate Inkling-2-Mini
PYTHONPATH=. python3 benchmarks/run_pi_eval.py --model llama-cpp/inkling-2-mini-pi
```

Head-to-head results on **MacBook Pro M4 Pro (24 GB unified RAM)**:

| Task | **Qwen4-35B-A3B `IQ3_XXS`** (128K, SSD PLE, ~45–49 tok/s) | Inkling-2-Mini `IQ3_S` (32K, ~29.4 tok/s) | Inkling-2-Mini `IQ3_S` (64K, ~29.7 tok/s) | Verified |
|---|---|---|---|---|
| `bugfix_single_file` | 5 calls, 8,327 tok, **10.1s** | 3 calls, 7,842 tok, 21.4s | 5 calls, 12,436 tok, 27.8s | **PASS** |
| `multifile_feature_and_fix` | 8 calls, 11,102 tok, **20.4s** | 3 calls, 10,620 tok, 34.6s | 4 calls, 14,861 tok, 42.8s | **PASS** |
| `stateful_lru_cache_edges` | 5 calls, 11,087 tok, **16.3s** | 2 calls, 7,414 tok, 26.6s | 3 calls, 10,240 tok, 42.9s | **PASS** |
| `long_context_20_modules` | 11 calls, 27,731 tok, **29.0s** | 5 calls, 15,446 tok, 32.1s | 7 calls, 23,480 tok, 44.5s | **PASS** |
| **Total** | **4/4 PASS (avg 19.0s)** | **4/4 PASS (avg 28.7s)** | **4/4 PASS (avg 39.5s)** | **100%** |

### Key Takeaways
- **Qwen4-35B-A3B (`IQ3_XXS`, 128K) is ~2.1× faster than Inkling-2-Mini (64K)** (`19.0s` vs `39.5s` avg wall time, ~45–49 tok/s decode vs ~29.7 tok/s) while delivering **2× the context window** (`128K` vs `64K`) and **4/4 PASS**.
- **SSD-streamed PLE (`--load-mode mmap --lazy-mode on --ple`)** unlocks 35B+20B-engram class models like `Qwen4-35B-A3B` on 24 GB unified memory without sacrificing context length.
- **Native OpenAI `tool_calls` + `pi` harness** cut iteration count and solve time dramatically compared to raw JSON-in-content prompting.
