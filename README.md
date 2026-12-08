# QwenSpark — Qwen4-35B-A3B on macOS Apple Silicon & `pi` Harness

<p align="center">
  <img src="./docs/qwenspark-menu.webp" alt="QwenSpark macOS menu bar UI with live memory graph" width="360" />
</p>

Lightweight, zero-dependency local LLM inference toolkit for **24 GB Apple Silicon Macs** (tested on **MacBook Pro M4 Pro, 24 GB unified memory, macOS**) powered by **`Qwen4-35B-A3B` GSQ-RCO**, dual-engine support (**`Strata-Metal`** Metal 4 up to **~105 tok/s** & **512K context** as default, plus **`llama.cpp`** NVMe SSD streaming), and the **`pi`** coding harness.

Supported engines & quantization profiles out of the box (`ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF` — 35B MoE, 3B active + 20.5B SSD-streamed n-gram table, hybrid Gated DeltaNet + Qwen Sparse Attention):
- **`Strata-Metal T=1`** *(default, macOS 26+ Metal 4)* — **~104.7 tok/s** with DFlash 2 speculative decoding, **512K** native `MFlashKV` context, ~12.2 GB RSS.
- **`Strata-Metal Looped T=3`** *(macOS 26+ Metal 4)* — **~92.1 tok/s**, **512K** context, ultra-low **~7.4 GB** RSS, `-22%` thinking tokens on long-context coding.
- **`llama.cpp`** *(Homebrew, macOS 13+)* — **~45–49 tok/s**, `IQ3_XXS` (14.0 GB Metal, recommended) or `IQ3_S` (15.1 GB), `32K / 64K / 128K` context (`q4_0` KV).

Includes:
1. **One-Command macOS Installer (`install.sh`)** — checks/optionally installs Homebrew and Node.js 22, installs/verifies `llama-server` (`brew install llama.cpp`) and `pi` harness, builds and installs `QwenSpark.app` into `/Applications`, registers `qwen4-35b-a3b` under the `llama-cpp` provider, and configures calibrated auto-compaction.
2. **Qwen4 SSD-Streaming Downloader (`scripts/download_qwen4.sh`)** — downloads the selected `IQ3_XXS` / `IQ3_S` weights plus the shared layer-2 n-gram shard (`BF16` or `Q8_0`), with GGUF header and size verification.
3. **Native macOS Menu Bar App (`QwenSpark.app`)** — one-click Start/Stop toggle with live health indicator (`●` / `◐` / `○`), Qwen4 quantization switcher (`IQ3_XXS` / `IQ3_S`), `32K / 64K / 128K` context presets, Speculative MTP toggle, live memory history chart, throughput/KV metrics, and log/models folder shortcuts.
4. **Reproducible Benchmarks (`benchmarks/`)** — automated coding evaluation scripts for the `pi` harness (`run_pi_eval.py`) and task definitions (`run_benchmark.py`).

---

## Quick Install (macOS Apple Silicon)

### Option A: Homebrew Cask (Pre-built binary, no Xcode required)

```bash
brew tap riccardototi/qwenspark https://github.com/RiccardoTOTI/QwenSpark.git
brew install --cask riccardototi/qwenspark/qwenspark
```

This installs `/Applications/QwenSpark.app`, `llama.cpp` (`llama-server`), and the `download-qwen4` CLI command. Future updates are a single `brew upgrade`. You can also download the `.dmg` or `.zip` directly from [GitHub Releases](https://github.com/RiccardoTOTI/QwenSpark/releases).

### Option B: From Source (`install.sh`)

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

**Why these flags matter on 24 GB:**
- `--load-mode mmap --lazy-mode on --ple ...`: streams Qwen4's 20.5B n-gram table on demand from NVMe SSD instead of filling RAM.
- `--no-mmproj`: skips auto-loading the BF16 vision projector (~0.9–2 GB RAM saved for text/code tasks).
- `--no-reasoning-preserve`: prevents past `reasoning_content` from filling the context window across multi-turn tool loops.
- `-ctk q4_0 -ctv q4_0 -ub 128 -b 512`: keeps KV cache and Metal scratch buffers safely out of macOS swap.

---

## 3. macOS Menu Bar App (`QwenSpark.app`)

Located in [`macos_menubar/`](./macos_menubar):
- [`QwenSpark.swift`](./macos_menubar/QwenSpark.swift) — native Swift/AppKit `NSStatusBar` app (`LSUIElement=true`, no Dock icon, zero third-party dependencies).
- [`build.sh`](./macos_menubar/build.sh) — compiles and ad-hoc signs `QwenSpark.app`.

### Build & Install to `/Applications`

```bash
./macos_menubar/build.sh
cp -R macos_menubar/QwenSpark.app /Applications/QwenSpark.app
open /Applications/QwenSpark.app
```

To launch automatically on login, use the **Start at Login** menu item (or add `/Applications/QwenSpark.app` under **System Settings → General → Login Items**).

### Menu Bar Controls
- **`● Qwen4 XXS` / `● Qwen4 S` / `● Qwen4`** — healthy on `http://127.0.0.1:8080/health` (detects both app-managed and externally started servers)
- **`◐ ...`** — loading weights
- **`○ Qwen4`** — stopped
- **Memory & Avg tok/s:** the menu bar displays live model memory and average generation speed (`● Qwen4 XXS · 14.0 GB · 45.2 tok/s`, toggleable via "Show Avg tok/s in Menu Bar"). Opening the menu shows a full-width aligned history chart (model vs system-wide memory) sampled via zero-overhead `proc_pid_rusage`, plus current values: `Model memory: X.X GB of 24.0 GB (NN%)` and system used/free/compressed.
- **Inference Engine:** switch between **`Strata-Metal T=1`** *(default, ~105 tok/s, 512K)*, **`Strata-Metal Looped T=3`** *(~92 tok/s, 7.4 GB RSS, 512K)*, and **`llama.cpp`** *(~47 tok/s, 128K)* directly from the menu bar
- **Model Profile (`llama.cpp`):** switch between `Qwen4-35B-A3B (IQ3_XXS)` and `Qwen4-35B-A3B (IQ3_S)` (persisted across restarts)
- **Context Window (`llama.cpp`):** `32K` / `64K` / `128K` (`q4_0` KV cache)
- **Qwen4 Speculative MTP (+0.5 GB VRAM):** toggle `--spec-type draft-mtp --spec-draft-n-max 2` (`llama.cpp`)
- **Port:** configurable server port (default `8080`, shared across engines); changing it restarts a managed server automatically
- **Throughput & KV context:** live prompt/generation tok/s and KV context usage parsed from both Strata-Metal JSON `/metrics` and `llama-server` Prometheus `/metrics`
- **Crash auto-restart:** an app-managed server that exits unexpectedly is relaunched up to 3 times with backoff
- **Memory alerts:** a warning appears when system memory pressure exceeds 85%
- **Download Qwen4 Weights… / Install Strata-Metal…:** interactive Terminal installers for Qwen4 GGUF + n-gram PLE weights and `qoder3/Strata` Metal 4
- **Open Server Log** (`/tmp/qwenspark-llama-server.log` or active Strata log), **Open Models Folder** (`~/.local/share/local-llm/models/qwen4-35b-a3b`), **Start at Login**, **Quit**.

---

## 4. Wiring to the `pi` Harness

### 1. Local Provider (`~/.pi/agent/models.json`)

`install.sh` automatically registers `qwen4-35b-a3b` under `llama-cpp`:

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
```

Optional `~/.zshrc` alias:
```bash
alias pi-qwen4='pi --no-extensions --no-mcp --no-skills --model llama-cpp/qwen4-35b-a3b:high'
```

---

## 5. Repository Structure

```text
QwenSpark/
├── README.md
├── VERSION                       # Semantic Version source of truth (X.Y.Z)
├── install.sh                    # Automated macOS installer (brew, llama-server, pi, app, config)
├── pyproject.toml
├── .github/workflows/
│   └── release.yml               # SemVer CI build (.zip, .dmg, SHA256SUMS, Homebrew Cask)
├── Casks/
│   └── qwenspark.rb              # Homebrew Cask (auto-updated on release)
├── scripts/
│   └── download_qwen4.sh         # Downloads Qwen4-35B-A3B GGUF + n-gram PLE shard
├── macos_menubar/
│   ├── QwenSpark.swift           # Native Swift/AppKit Qwen4 menu bar app
│   ├── AppIcon.icns              # Emerald Spark Core macOS app icon
│   └── build.sh                  # Builds & ad-hoc signs QwenSpark.app
└── benchmarks/
    ├── run_pi_eval.py            # 4-task standalone pi harness coding benchmark
    └── run_benchmark.py          # Local coding task definitions
```

### Releasing a New Version (Semantic Versioning)

1. Bump `VERSION` and `pyproject.toml` (`MAJOR.MINOR.PATCH`, e.g. `2.0.0`).
2. Commit and push a matching SemVer tag:
   ```bash
   git tag v2.0.0
   git push origin v2.0.0
   ```
3. GitHub Actions ([`.github/workflows/release.yml`](./.github/workflows/release.yml)) automatically builds `QwenSpark.app` on `macos-15` (`arm64`), publishes `.zip`, `.dmg`, and `SHA256SUMS.txt` to GitHub Releases, and updates [`Casks/qwenspark.rb`](./Casks/qwenspark.rb) on `main` automatically using `GITHUB_TOKEN` (no extra repo or secret required).

---

## 6. Benchmarks & Empirical Findings (24 GB M4 Pro)

### `pi` Harness Evaluation (`benchmarks/run_pi_eval.py`)

```bash
# Evaluate Qwen4-35B-A3B (default, --thinking high)
PYTHONPATH=. python3 benchmarks/run_pi_eval.py
```

Results on **MacBook Pro M4 Pro (24 GB unified RAM, macOS 27.2.1)** with **Qwen4-35B-A3B `IQ3_XXS`**:

| Task | **`Strata-Metal T=1`** (512K, ~104.7 tok/s, 12.2 GB RSS) | `llama.cpp` (128K, ~45–49 tok/s, ~14 GB) | `Strata-Metal Looped T=3` (512K, ~92.1 tok/s, 7.4 GB RSS) | Verified |
|---|---|---|---|---|
| `bugfix_single_file` | **9.0s** (4 calls, 8,253 tok) | 10.1s (5 calls, 8,327 tok) | 21.3s (8 calls, 12,745 tok) | **PASS** |
| `multifile_feature_and_fix` | **15.6s** (7 calls, 11,033 tok) | 20.4s (8 calls, 11,102 tok) | 32.5s (8 calls, 13,648 tok) | **PASS** |
| `stateful_lru_cache_edges` | **15.7s** (5 calls, 10,830 tok) | 16.3s (5 calls, 11,087 tok) | 26.3s (5 calls, 10,951 tok) | **PASS** |
| `long_context_20_modules` | **26.3s** (11 calls, 27,170 tok) | 29.0s (11 calls, 27,731 tok) | 35.8s (9 calls, **21,526 tok**) | **PASS** |
| **Average / Score** | **avg 16.7s · 4/4 PASS** | **avg 19.0s · 4/4 PASS** | **avg 29.0s · 4/4 PASS** | **100%** |

### Key Takeaways
- **`Strata-Metal T=1` + DFlash 2** is **>2× faster in pure decode (`104.7 tok/s`)**, **12% faster end-to-end on `pi` agentic coding (`16.7s` vs `19.0s`)**, uses **less RAM (`12.2 GB`)**, and unlocks **512K context** via `MFlashKV` on a 24 GB Mac.
- **`Strata-Metal Looped T=3`** cuts RSS down to **~7.4 GB** and trims **22% thinking tokens** on long-context tasks when memory is tight.
- **`llama.cpp` SSD-streamed PLE (`--load-mode mmap --lazy-mode on --ple`)** remains a zero-build Homebrew fallback that works on macOS 13+.
