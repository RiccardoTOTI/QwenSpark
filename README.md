<p align="center">
  <img src="./docs/qwenspark-icon.png" alt="QwenSpark App Icon" width="76" />
</p>

<h1 align="center">QwenSpark</h1>

<p align="center">
  <strong>Native macOS Apple Silicon control center for <code>Qwen4-35B-A3B</code></strong>
</p>

<p align="center">
  <a href="https://github.com/RiccardoTOTI/QwenSpark/releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/RiccardoTOTI/QwenSpark?label=release&color=007ec6" /></a>
  <a href="https://github.com/RiccardoTOTI/QwenSpark/actions/workflows/release.yml"><img alt="Release Build" src="https://img.shields.io/github/actions/workflow/status/RiccardoTOTI/QwenSpark/release.yml?label=build" /></a>
  <a href="./LICENSE"><img alt="License" src="https://img.shields.io/github/license/RiccardoTOTI/QwenSpark?color=007ec6" /></a>
  <a href="https://github.com/RiccardoTOTI/QwenSpark/releases"><img alt="Downloads" src="https://img.shields.io/github/downloads/RiccardoTOTI/QwenSpark/total?label=downloads&color=4c1" /></a>
  <a href="#step-1-install-qwenspark-via-homebrew"><img alt="Homebrew Cask" src="https://img.shields.io/badge/Homebrew-cask-FBB040?logo=homebrew&logoColor=white" /></a>
  <img alt="Apple Silicon arm64" src="https://img.shields.io/badge/Apple_Silicon-arm64-111111?logo=apple&logoColor=white" />
  <img alt="macOS 13+ / Metal 4" src="https://img.shields.io/badge/macOS-13%2B_%C2%B7_Metal_4_(26%2B)-0071E3?logo=apple&logoColor=white" />
  <img alt="Swift AppKit zero dependencies" src="https://img.shields.io/badge/Swift-AppKit_%C2%B7_0_deps-F05138?logo=swift&logoColor=white" />
</p>

<p align="center">
  <a href="#2-why-qwen4-35b-a3b-iq3_xxs-excels-on-24-gb-apple-silicon"><img alt="Model Qwen4-35B-A3B GSQ-RCO" src="https://img.shields.io/badge/model-Qwen4--35B--A3B_GSQ--RCO-7C3AED" /></a>
  <a href="#4-benchmarks--empirical-findings-24-gb-m4-pro"><img alt="Decode 135.3 tok/s Zero-Cut" src="https://img.shields.io/badge/decode-135.3_tok%2Fs_%C2%B7_Zero--Cut-10B981" /></a>
  <a href="#supported-inference-engines"><img alt="Context 512K MFlashKV" src="https://img.shields.io/badge/context-512K_%C2%B7_MFlashKV-0EA5E9" /></a>
  <a href="#1-menu-bar-controls-qwensparkapp"><img alt="Vision mmproj Elastic" src="https://img.shields.io/badge/vision-mmproj_%C2%B7_Elastic-EC4899" /></a>
  <a href="https://github.com/RiccardoTOTI/strata-metal"><img alt="Engines Strata-Metal | llama.cpp" src="https://img.shields.io/badge/engines-Strata--Metal_%7C_llama.cpp-14B8A6" /></a>
  <img alt="RAM 24 GB Unified" src="https://img.shields.io/badge/RAM-24_GB_Unified-6366F1" />
</p>

<p align="center">
  <img src="./docs/qwenspark-menu.webp" alt="QwenSpark macOS menu bar UI with live memory graph" width="360" />
</p>

Native, zero-dependency macOS menu bar control center and toolkit for running **`Qwen4-35B-A3B` GSQ-RCO** locally on **24 GB Apple Silicon Macs** (tested on **MacBook Pro M4 Pro, 24 GB unified memory, macOS 27.2.1**), with dual-engine support and **`pi`** coding harness integration.

### Supported Inference Engines

| Engine | Requirement | Decode Speed (M4 Pro 24 GB) | Max Context | RAM (RSS) | Best For |
|---|---|---:|---:|---:|---|
| **`Strata-Metal T=1`** *(Default)* | macOS 26+ (Metal 4) | **~135.3 tok/s** (`DFlash 2`, Zero-Cut) | **512K** (`MFlashKV`) | **~16.5 GB** *(or ~12.5 GB Balanced)* | Maximum speed, lossless `0`-cut decode, daily coding & long context |
| **`Strata-Metal Looped T=3`** | macOS 26+ (Metal 4) | **~92+ tok/s** (`DFlash 2`) | **512K** (`MFlashKV`) | **~7.5 GB** | Tight RAM headroom, `-22%` `<think>` tokens on large codebases |
| **`llama.cpp`** *(Fallback)* | macOS 13+ (Homebrew) | ~45–49 tok/s | 128K (`q4_0` KV) | ~14.0 GB | Zero-build setup via Homebrew, macOS 13–15 compatibility |

---

## Quick Start (macOS Apple Silicon)

### Step 1: Install QwenSpark via Homebrew

```bash
brew tap riccardototi/qwenspark https://github.com/RiccardoTOTI/QwenSpark.git
brew install --cask riccardototi/qwenspark/qwenspark
```

This installs `/Applications/QwenSpark.app`, `llama.cpp` (`llama-server`), and the `download-qwen4` CLI command. Future updates are a single `brew upgrade`. You can also download the `.dmg` or `.zip` directly from [GitHub Releases](https://github.com/RiccardoTOTI/QwenSpark/releases).

> **First launch note:** `QwenSpark.app` is ad-hoc signed. If macOS blocks the first launch, run:
> ```bash
> xattr -dr com.apple.quarantine /Applications/QwenSpark.app
> ```

### Step 2: Set Up Your Chosen Engine

#### Option A: `Strata-Metal` (Default — ~135 tok/s lossless, 512K context, macOS 26+)
1. Open **QwenSpark** from `/Applications` (or Spotlight).
2. Click **`○ Qwen4`** in the menu bar → **`Tools & Setup → Install / Update Strata-Metal…`**.
3. Follow the Terminal window: it installs or upgrades [`RiccardoTOTI/strata-metal`](https://github.com/RiccardoTOTI/strata-metal) (`main`, optimized Metal 4 fork of [`qoder3/Strata`](https://github.com/qoder3/Strata)), downloads the **latest prebuilt standalone `macos-arm64-metal4` binary** from [GitHub Releases](https://github.com/RiccardoTOTI/strata-metal/releases/latest) (falling back to local compilation if unavailable), downloads `PLE-Q4`, `DFlash 2`, and `Looped v4` (automatically reusing any `IQ3_XXS` GGUF already in `~/.local/share/local-llm/models/qwen4-35b-a3b/` and preserving existing `models/`), and generates `config-t1.json` / `config-t3.json`.
4. Click **`Start Strata T1 (512K)`** in the menu bar!

*(QwenSpark auto-detects Strata-Metal — both prebuilt `bin/strata` and source-built `build-q4-metal/strata` — in `$STRATA_METAL_DIR`, `~/Desktop/strata-metal`, `~/.local/share/qwenspark/strata-metal`, or `~/strata-metal`.)*

#### Option B: `llama.cpp` (Fallback — ~47 tok/s, 128K context, macOS 13+)
1. Click **`Download Qwen4 Weights…`** in the QwenSpark menu bar (or run in Terminal):
   ```bash
   # Recommended for 24 GB M4 Pro (IQ3_XXS + BF16 n-gram streamed from SSD)
   download-qwen4 --quant iq3_xxs --ngram bf16

   # Lower disk usage option (21.8 GB n-gram shard instead of 41.0 GB, 0 GB VRAM either way)
   download-qwen4 --quant iq3_xxs --ngram q8_0
   ```
2. Select **`Inference Engine → llama.cpp`** in the menu bar and click **`Start Qwen4 XXS`**.

### Alternative: Install Everything from Source (`install.sh`)

If you prefer building `QwenSpark.app` from source and auto-configuring the `pi` harness (`Homebrew`, `Node.js 22`, `llama.cpp`, `pi`, `~/.pi/agent/models.json` & `settings.json`):

```bash
./install.sh                    # Default: Qwen4 IQ3_XXS + 64K preset
./install.sh --download-model   # Also download Qwen4 IQ3_XXS + BF16 n-gram shard
./install.sh --context 128k     # 32k | 64k | 128k compaction preset
./install.sh --dry-run          # Preview without modifying the system
```

---

## 1. Menu Bar Controls (`QwenSpark.app`)

Located in [`macos_menubar/`](./macos_menubar):
- [`QwenSpark.swift`](./macos_menubar/QwenSpark.swift) — native Swift/AppKit `NSStatusBar` app (`LSUIElement=true`, no Dock icon, zero third-party dependencies).
- [`AppIcon.icns`](./macos_menubar/AppIcon.icns) — Emerald Spark Core macOS app icon.
- [`build.sh`](./macos_menubar/build.sh) — compiles, bundles `download_qwen4.sh` + `AppIcon.icns`, and ad-hoc signs `QwenSpark.app`.

### Features
- **Live Status & Menu Bar Telemetry:** `● Strata T1 · 16.5 GB · 135.3 tok/s` (or `● Qwen4 XXS` for `llama.cpp`), `◐ ...` while loading, `○ Qwen4` when stopped. Toggle `Show Avg tok/s in Menu Bar` anytime.
- **Memory History Graph:** full-width aligned chart inside the menu (Model vs System memory) sampled via zero-overhead `proc_listchildpids` + `proc_pid_rusage` syscalls, with high-pressure alerts above 85%.
- **Inference Engine Switcher:** switch between **`Strata-Metal T=1`** *(default)*, **`Strata-Metal Looped T=3`**, and **`llama.cpp`** — restarts a running server automatically on the same port.
- **Strata-Metal Options (Metal 4 Boost & Vision `mmproj`):** built-in submenu for [`RiccardoTOTI/strata-metal`](https://github.com/RiccardoTOTI/strata-metal) to toggle **Metal 4 Boost** (`Zero-Cut`, `MFlashKV` hot-pool zero-cut, `simdgroup_matrix` HC & Dense GEMV, FP16 routed IQ MoE — 100% lossless, enabled by default), switch `T=1` expert arena between **`Resident Zero-Cut (12.7 GB · ~135 tok/s)`** and **`Balanced (9.5 GB · ~12.5 GB RSS)`**, and enable **Elastic Vision (`mmproj-F16.gguf`)** on **`Metal GPU`** (`~0.45s/img`, automatic CPU fallback) or **`CPU`** (`0 Metal VRAM`) — both load on demand and auto-unload after 120s idle (`0 GB` idle RAM), with a built-in one-click **`Install / Download Vision (mmproj)`** installer.
- **Unified Live Metrics:** parses both **Strata-Metal JSON `/metrics`** and **`llama-server` Prometheus `/metrics`** for live prompt/generation throughput and KV context usage (preserving the last non-zero avg tok/s between turns).
- **`llama.cpp` Presets:** switch `IQ3_XXS` / `IQ3_S`, `32K / 64K / 128K` context (`q4_0` KV), and optional **Speculative MTP (+0.5 GB VRAM)**.
- **Port & Lifecycle:** configurable port (default `8080`, shared across engines), clean process-tree shutdown (`SIGTERM` to child `strata` Metal binary), crash auto-restart with backoff, **Open Server Log**, **Download Qwen4 GGUF Weights…**, **Install / Update Strata-Metal…**, **Open Models Folder**, and **Start at Login**.

---

## 2. Why `Qwen4-35B-A3B` (`IQ3_XXS`) Excels on 24 GB Apple Silicon

On a **24 GB Apple Silicon Mac**, macOS caps default Metal wired memory at ~75% (~18 GB), leaving ~4–6 GB for macOS and your IDE/browser.

| Metric | **`IQ3_XXS` (3.25 bpw) — Recommended** | `IQ3_S` (3.50 bpw) |
|---|---|---|
| Shard 1 file size | **15.54 GB** | 16.61 GB |
| Metal GPU footprint (`llama.cpp`, `-ngl 99`) | **14.03 GB** | 15.11 GB |
| Strata-Metal RSS (`T=1 Resident` / `T=1 Balanced` / `Looped T=3`) | **~16.5 GB / ~12.5 GB / ~7.5 GB** | ~17.5 GB / ~13.3 GB / ~8.5 GB |
| Layer-2 N-gram PLE (SSD-streamed) | **0 GB VRAM** (NVMe SSD) | **0 GB VRAM** |
| **5-Benchmark Task Avg (`xhigh`)** | **76.08 (100.2% of BF16 base)** | 74.67 (98.4% of BF16 base) |
| Agentic coding (`TB 2.1` / `DeepSWE`) | **62.9 / 63.7** | 59.6 / 61.1 |

1. **Hybrid Attention makes long context cheap:** Qwen4-35B-A3B uses **30 Gated DeltaNet linear-attention layers** ($O(1)$ constant state) and only **10 Qwen Sparse Attention layers** that allocate KV cache. With `Strata-Metal`'s `MFlashKV + K4V4`, context scales to **512K** at near-constant RAM.
2. **NVMe SSD Streaming for the 20.5B N-gram PLE table:** both `Strata-Metal` (`--ple-gguf` + `STRX` single-read experts) and `llama.cpp` (`--load-mode mmap --lazy-mode on --ple`) stream sparse lookup rows directly from Apple Silicon NVMe SSD instead of filling unified RAM.

### Manual `llama-server` Command (Reference)

```bash
llama-server \
  -m ~/.local/share/local-llm/models/qwen4-35b-a3b/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf \
  --ple ~/.local/share/local-llm/models/qwen4-35b-a3b/ngram/Qwen4-35B-A3B-ngram-BF16.gguf \
  --load-mode mmap --lazy-mode on -ngl 99 \
  -fa on -c 65536 -ctk q4_0 -ctv q4_0 -ub 128 -b 512 -np 1 --jinja \
  --no-mmproj --no-reasoning-preserve --reasoning-effort high \
  --temp 1.0 --top-p 0.95 --top-k 20 \
  --alias qwen4-35b-a3b --metrics \
  --host 127.0.0.1 --port 8080
```

---

## 3. Wiring to the `pi` Coding Harness

Both engines serve an OpenAI-compatible API on `http://127.0.0.1:8080/v1`. Register both model IDs in `~/.pi/agent/models.json`:

```json
{
  "providers": {
    "qwenspark": {
      "baseUrl": "http://127.0.0.1:8080/v1",
      "api": "openai-completions",
      "apiKey": "local",
      "models": [
        {
          "id": "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS",
          "name": "Qwen4-35B-A3B (Strata-Metal T=1 · 512K)",
          "reasoning": true,
          "input": ["text"],
          "cost": { "input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0 },
          "contextWindow": 524288,
          "maxTokens": 32768
        },
        {
          "id": "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-Looped-T3",
          "name": "Qwen4-35B-A3B (Strata-Metal Looped T=3 · 512K)",
          "reasoning": true,
          "input": ["text"],
          "cost": { "input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0 },
          "contextWindow": 524288,
          "maxTokens": 32768
        },
        {
          "id": "qwen4-35b-a3b",
          "name": "Qwen4-35B-A3B (llama.cpp · 128K)",
          "reasoning": true,
          "input": ["text"],
          "cost": { "input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0 },
          "contextWindow": 131072,
          "maxTokens": 32768
        }
      ]
    }
  }
}
```

> **Note for Qwen4:** Qwen4's chat template supports `reasoning_effort` values `low`, `high`, and `xhigh` (not `medium`, which is `pi`'s default). Always pass `:high` or `--thinking high`. When **Strata-Metal Vision (`mmproj`)** is enabled, set `"input": ["text", "image"]` on the Strata model entry in `~/.pi/agent/models.json` so `pi` can send image attachments.

```bash
# With Strata-Metal T=1 (default)
pi --no-extensions --no-mcp --no-skills --model qwenspark/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS:high

# With llama.cpp
pi --no-extensions --no-mcp --no-skills --model qwenspark/qwen4-35b-a3b:high
```

### Tuned Auto-Compaction (`~/.pi/agent/settings.json`)

| Context Preset | `reserveTokens` | `keepRecentTokens` |
|---|---|---|
| `32K` (`32768`) | `6144` | `8192` |
| `64K` (`65536`) | `10240` | `16384` |
| `128K+` (`131072` / `524288`) | `16384` | `32768` |

---

## 4. Benchmarks & Empirical Findings (24 GB M4 Pro)

### `Strata-Metal` Decode Benchmark (`RiccardoTOTI/strata-metal`, Greedy `--temp 0`)

Measured on **MacBook Pro M4 Pro (24 GB unified RAM)** with `Qwen4-35B-A3B GSQ-RCO-IQ3_XXS` + `DFlash 2 --spec 8` (`512K` MFlashKV) across the 3-task `repro_metal.py` code & math suite (`LRUCache`, `merge_intervals`, modular arithmetic, verified with live Python `exec()`):

| Configuration | Quality | Mean Decode (`tok/s`) | Speedup | Cuts | Footprint (`GB`) |
|---|---|---:|---:|---:|---:|
| Upstream `qoder3/Strata` (`T=1`, `9.5 GB` arena) | **3/3 PASS (`EXEC_OK`)** | `80.62` | `1.00×` | `8,730` *(240-tok)* | `~13.3` |
| **`RiccardoTOTI/strata-metal` Lossless** (`12.7 GB` Resident, Metal 4 Boost) | **3/3 PASS (`EXEC_OK`)** | **`135.34`** | **`1.68×`** | **`0`** | `~16.5` |

### `pi` Harness Evaluation (`benchmarks/run_pi_eval.py`)

```bash
PYTHONPATH=. python3 benchmarks/run_pi_eval.py --model strata-metal/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS --thinking high
```

*(Use `--model qwenspark/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS` if your `~/.pi/agent/models.json` uses the `qwenspark` provider name from Section 3.)*

Measured on **MacBook Pro M4 Pro (24 GB unified RAM, macOS 27.2.1)** with **Qwen4-35B-A3B `GSQ-RCO-IQ3_XXS`** (`--thinking high`):

| Task | **`Strata-Metal T=1` (`RiccardoTOTI` fork, 512K)** | Upstream `Strata-Metal T=1` (512K, ~104.7 tok/s, 12.2 GB RSS) | `llama.cpp` (128K, ~45–49 tok/s, ~14 GB) | `Strata-Metal Looped T=3` (512K, ~92.1 tok/s, 7.4 GB RSS) | Verified |
|---|---|---|---|---|---|
| `bugfix_single_file` | 13.7s (4 calls, 0 failed, 6,908 tok) | **9.0s** (4 calls, 8,253 tok) | 10.1s (5 calls, 8,327 tok) | 21.3s (8 calls, 12,745 tok) | **PASS** |
| `multifile_feature_and_fix` | **15.1s** (5 calls, 1 failed, 11,389 tok) | 15.6s (7 calls, 11,033 tok) | 20.4s (8 calls, 11,102 tok) | 32.5s (8 calls, 13,648 tok) | **PASS** |
| `stateful_lru_cache_edges` | **13.1s** (5 calls, 1 failed, 11,183 tok) | 15.7s (5 calls, 10,830 tok) | 16.3s (5 calls, 11,087 tok) | 26.3s (5 calls, 10,951 tok) | **PASS** |
| `long_context_20_modules` | **14.9s** (6 calls, 0 failed, 13,428 tok) | 26.3s (11 calls, 27,170 tok) | 29.0s (11 calls, 27,731 tok) | 35.8s (9 calls, 21,526 tok) | **PASS** |
| **Average / Score** | **avg 14.2s · 4/4 PASS** *(56.8s total, 42,908 tok)* | avg 16.7s · 4/4 PASS | avg 19.0s · 4/4 PASS | avg 29.0s · 4/4 PASS | **100%** |

#### `Strata-Metal` Engine Launch Command Used

```bash
<strata_dir>/build-q4-metal/strata --serve \
  --pack <model_dir>/pack \
  --native <model_dir>/trunk40.gguf \
  --native-dense-gguf <model_dir>/trunk40.gguf \
  --ple-gguf <model_dir>/Qwen4-35B-A3B-PLE-Q4.gguf \
  --expert-profile <model_dir>/expert-profile-en-code-ru.bin \
  --expert-cache 64 --mmap-experts --prefill auto --max-context 524288 \
  --prompt-cache-root 1024 --prompt-cache-spread \
  --conversation-cache-mib 1024 --conversation-cache-slots 2 \
  --conversation-cache-min-tokens 512 --conversation-cache-min-free-mib 384 \
  --conversation-spill-dir <model_dir>/spill --conversation-spill-mib 12288 --conversation-spill-persist \
  --spec 8 --draft dflash2 --draft-model <model_dir>/dflash2-q4_0-sel4.pack --draft-fallback none \
  --mtp-draft-vocab <model_dir>/vocabs/draft_vocab_en_code_ru_85k.bin \
  --draft-conf 0.35 --draft-tap block-input \
  --draft-costs ~/.config/strata/draft-costs/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-bd71564af6ed.costs \
  --draft-costs-key "engine file 5674456 bytes"
```

### Key Takeaways
- **`Strata-Metal T=1` (`RiccardoTOTI/strata-metal` + Metal 4 Boost + DFlash 2)** reaches **`135.3 tok/s`** mean decode (`+67.9%` over upstream `qoder3/Strata`, nearly **3× faster than `llama.cpp`**), runs **100% lossless with `0` host cuts** at `12.7 GB` Resident arena (`~16.5 GB` RSS) — or switch to **`Balanced (9.5 GB)`** right from the menu bar to save `~4 GB` RAM — and unlocks **512K context** via `MFlashKV`.
- **`Strata-Metal Looped T=3`** cuts RSS down to **~7.5 GB** and trims **22% thinking tokens** on long-context tasks when memory is tight.
- **`llama.cpp` SSD-streamed PLE** remains a zero-build Homebrew fallback that works on macOS 13+.

---

## 5. Repository Structure & Releases

```text
QwenSpark/
├── README.md
├── LICENSE                       # MIT License
├── VERSION                       # Semantic Version source of truth (X.Y.Z)
├── install.sh                    # Automated macOS installer (brew, llama-server, pi, app, config)
├── pyproject.toml
├── .github/workflows/
│   └── release.yml               # SemVer CI build (.zip, .dmg, SHA256SUMS, Homebrew Cask)
├── Casks/
│   └── qwenspark.rb              # Homebrew Cask (auto-updated on release)
├── docs/
│   ├── qwenspark-icon.png        # App icon for README header
│   └── qwenspark-menu.webp       # Menu bar UI screenshot
├── scripts/
│   └── download_qwen4.sh         # Downloads Qwen4-35B-A3B GGUF + n-gram PLE shard
├── macos_menubar/
│   ├── QwenSpark.swift           # Native Swift/AppKit dual-engine menu bar app
│   ├── AppIcon.icns              # Emerald Spark Core macOS app icon
│   └── build.sh                  # Builds & ad-hoc signs QwenSpark.app
└── benchmarks/
    ├── run_pi_eval.py            # 4-task standalone pi harness coding benchmark
    └── run_benchmark.py          # Local coding task definitions
```

### Releasing a New Version (Semantic Versioning)

1. Bump `VERSION` and `pyproject.toml` (`MAJOR.MINOR.PATCH`, e.g. `2.1.1`).
2. Commit and push a matching SemVer tag:
   ```bash
   git tag v2.1.1
   git push origin v2.1.1
   ```
3. GitHub Actions ([`.github/workflows/release.yml`](./.github/workflows/release.yml)) automatically builds `QwenSpark.app` on `macos-15` (`arm64`), publishes `.zip`, `.dmg`, and `SHA256SUMS.txt` to GitHub Releases, and updates [`Casks/qwenspark.rb`](./Casks/qwenspark.rb) on `main` using `GITHUB_TOKEN`.
