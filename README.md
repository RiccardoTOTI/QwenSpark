<p align="center">
  <img src="./docs/qwenspark-icon.png" alt="QwenSpark App Icon" width="76" />
</p>

<h1 align="center">QwenSpark</h1>

<p align="center">
  <strong>Native macOS Apple Silicon control center for <code>Qwen4-35B-A3B</code>, <code>NemoChonk-Nano-95B-A7B</code> &amp; <code>Muse-Glimmer-1.5-30B</code></strong>
</p>

<p align="center">
  <a href="https://github.com/RiccardoTOTI/QwenSpark/releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/RiccardoTOTI/QwenSpark?label=release&color=007ec6" /></a>
  <a href="https://github.com/RiccardoTOTI/QwenSpark/actions/workflows/release.yml"><img alt="Release Build" src="https://img.shields.io/github/actions/workflow/status/RiccardoTOTI/QwenSpark/release.yml?label=build" /></a>
  <a href="./LICENSE"><img alt="License" src="https://img.shields.io/github/license/RiccardoTOTI/QwenSpark?color=007ec6" /></a>
  <a href="https://github.com/RiccardoTOTI/QwenSpark/releases"><img alt="Downloads" src="https://img.shields.io/github/downloads/RiccardoTOTI/QwenSpark/total?label=downloads&color=4c1" /></a>
  <a href="#quick-start"><img alt="Homebrew Cask" src="https://img.shields.io/badge/Homebrew-cask-FBB040?logo=homebrew&logoColor=white" /></a>
  <img alt="Apple Silicon arm64" src="https://img.shields.io/badge/Apple_Silicon-arm64-111111?logo=apple&logoColor=white" />
  <img alt="macOS 26+ Metal 4" src="https://img.shields.io/badge/macOS-26%2B_%C2%B7_Metal_4-0071E3?logo=apple&logoColor=white" />
  <img alt="Swift AppKit zero dependencies" src="https://img.shields.io/badge/Swift-AppKit_%C2%B7_0_deps-F05138?logo=swift&logoColor=white" />
</p>

<p align="center">
  <a href="#at-a-glance"><img alt="Qwen4 35B 135-163 tok/s" src="https://img.shields.io/badge/Qwen4_35B-135--163_tok%2Fs-10B981" /></a>
  <a href="#at-a-glance"><img alt="NemoChonk 95B 285 prefill 23 decode" src="https://img.shields.io/badge/NemoChonk_95B-285_prefill_%C2%B7_23_decode-7C3AED" /></a>
  <a href="#at-a-glance"><img alt="Muse-Glimmer 30B 36.5 tok/s DFlash-2" src="https://img.shields.io/badge/Muse--Glimmer_30B-36.5_tok%2Fs_%C2%B7_DFlash--2-F59E0B" /></a>
  <a href="#at-a-glance"><img alt="Context 512K / 128K" src="https://img.shields.io/badge/context-512K_%2F_128K-0EA5E9" /></a>
  <a href="#technical-details--benchmarks"><img alt="Vision mmproj Elastic" src="https://img.shields.io/badge/vision-mmproj_%C2%B7_Elastic-EC4899" /></a>
  <a href="https://github.com/RiccardoTOTI/strata-metal"><img alt="Engine Strata-Metal" src="https://img.shields.io/badge/engine-Strata--Metal-14B8A6" /></a>
  <img alt="RAM 24 GB+ Unified" src="https://img.shields.io/badge/RAM-24_GB%2B_Unified-6366F1" />
</p>

<p align="center">
  <img src="./docs/qwenspark-menu.webp" alt="QwenSpark macOS menu bar UI with live memory graph" width="360" />
</p>

---

## At a Glance

Zero-dependency macOS menu bar app for running **`Qwen4-35B-A3B`**, **`NemoChonk-Nano-95B-A7B`**, and **`Muse-Glimmer-1.5-30B`** locally on **24 GB+ Apple Silicon Macs** via **[`Strata-Metal`](https://github.com/RiccardoTOTI/strata-metal)** (`v0.3.10-metal.1+`), with automatic engine release alerts and **`pi`** coding harness integration.

### Supported Models & Modes

| Mode | Speed (M4 Pro 24 GB) | Max Context | RAM (RSS) | Best For |
|:---|:---|:---:|:---:|:---|
| **`Qwen4-35B · Strata T=1`** *(Default)* | **`135–163 tok/s`** *(DFlash 2, `0` cuts)* | **`512K`** *(MFlashKV)* | `~16.9 GB` *(or `~12.5 GB` Balanced)* | Daily coding, max speed, lossless decode |
| **`Qwen4-35B · Strata Looped T=3`** | **`~92+ tok/s`** *(DFlash 2)* | **`512K`** *(MFlashKV)* | `~7.5 GB` | Tight RAM headroom, `-22%` `<think>` tokens |
| **`NemoChonk-Nano-95B`** *(SSD Stream)* | **`27.3 tok/s`** *(0K)* · **`22–23 tok/s`** *(128K)* · **`284.8 tok/s`** *(128K prefill)* | **`128K`** *(DSA)* | `~10.2 GB` | 95B MoE on 24 GB via contiguous `STRX` SSD streaming |
| **`Muse-Glimmer-1.5-30B`** *(DFlash-2)* | **`36.5 tok/s`** *(0K, `--spec 7`)* · **`25.1 tok/s`** *(4K)* · **`20.2 tok/s`** *(32K)* | **`128K`** *(Hybrid SWA)* | `~1.7 GB` dirty + `~13.8 GB` mmap | Dense hybrid 30B + DFlash-2 on 24 GB |

---

## Quick Start

### 1. Install QwenSpark via Homebrew

```bash
brew tap riccardototi/qwenspark https://github.com/RiccardoTOTI/QwenSpark.git
brew install --cask riccardototi/qwenspark/qwenspark
```

Upgrade anytime with `brew upgrade`, or grab the `.dmg` / `.zip` from [GitHub Releases](https://github.com/RiccardoTOTI/QwenSpark/releases).

> **First launch:** `QwenSpark.app` is ad-hoc signed. If macOS blocks it, run `xattr -dr com.apple.quarantine /Applications/QwenSpark.app`.

### 2. Install / Update the `Strata-Metal` Engine

1. Open **QwenSpark** from `/Applications` (or Spotlight).
2. Click **`○ Qwen4`** in the menu bar → **`Tools & Setup → Install / Update Strata-Metal…`**.
3. Follow the Terminal setup: it installs/updates the prebuilt `macos-arm64-metal4` engine binaries (`bin/strata`, `bin/strata-nemochonk`, `bin/strata-muse`, `bin/strata-vision` from `v0.3.10-metal.1+`, falling back to local source build if needed), then **interactively asks which model(s) to download** (`Qwen4-35B-A3B`, `Qwen4 Vision mmproj`, `NemoChonk-Nano-95B + STRX`, `Muse-Glimmer-1.5-30B + DFlash-2`, or `0` for engine binaries only) while keeping existing `models/`.

*(Auto-detected in `$STRATA_METAL_DIR`, `~/Desktop/strata-metal`, `~/.local/share/qwenspark/strata-metal`, or `~/strata-metal`. QwenSpark checks GitHub Releases every 4 hours and notifies you of new versions.)*

### 3. Pick a Model & Start

- **`Qwen4-35B-A3B` (`512K`):** select **`Qwen4-35B · Strata T=1`** (or **`Looped T=3`**) → click **`Start Strata T1 (512K)`**.
- **`NemoChonk-Nano-95B` (`128K`):** select **`NemoChonk-Nano-95B`** → open **`NemoChonk Options`** → click **`Download / Setup NemoChonk-Nano-95B…`** (or **`Select NemoChonk GGUF Model…`**) → click **`Start NemoChonk 95B (128K)`**.
- **`Muse-Glimmer-1.5-30B` (`128K` + DFlash-2):** select **`Muse-Glimmer-1.5-30B`** → open **`Muse-Glimmer Options`** → click **`Download / Setup Muse-Glimmer-1.5-30B…`** (or select model/draft GGUFs) → click **`Start Muse 30B (128K)`**.

---

## Technical Details & Benchmarks

<details>
<summary><strong>Menu Bar Controls &amp; Options (<code>QwenSpark.app</code>)</strong></summary>

Located in [`macos_menubar/`](./macos_menubar):
- [`QwenSpark.swift`](./macos_menubar/QwenSpark.swift) — native Swift/AppKit `NSStatusBar` app (`LSUIElement=true`, no Dock icon, zero third-party dependencies).
- [`AppIcon.icns`](./macos_menubar/AppIcon.icns) — Emerald Spark Core macOS app icon.
- [`build.sh`](./macos_menubar/build.sh) — compiles, bundles `AppIcon.icns`, and ad-hoc signs `QwenSpark.app`.

### Features
- **Live Status & Menu Bar Telemetry:** `● Strata T1 · 16.9 GB · 135+ tok/s`, `● NemoChonk 95B · 10.2 GB`, `● Muse 30B · 36.5 tok/s`, `◐ ...` while loading, `○ Qwen4` / `○ NemoChonk` / `○ Muse 30B` when stopped (with an unobtrusive `↑` indicator when a new Strata-Metal release is available). Toggle `Show Avg tok/s in Menu Bar` anytime.
- **Automatic Strata-Metal Release Update Alerts:** checks [GitHub Releases](https://github.com/RiccardoTOTI/strata-metal/releases/latest) at launch and every 4 hours (plus manual **Check for Engine Updates**), fires a native macOS notification once per new release tag, surfaces a top-level **`Update Available: Strata-Metal vX.Y.Z…`** banner, and highlights **`Tools & Setup • Update → Update Strata-Metal (vOld → vNew)…`** with one-click Terminal upgrade & release notes.
- **Memory History Graph:** full-width aligned chart inside the menu (Model vs System memory) sampled via zero-overhead `proc_listchildpids` + `proc_pid_rusage` syscalls, with high-pressure alerts above 85%.
- **Mode Switcher:** switch between **`Qwen4-35B · Strata T=1`** *(default)*, **`Qwen4-35B · Strata Looped T=3`**, **`NemoChonk-Nano-95B`**, and **`Muse-Glimmer-1.5-30B`** — restarts a running server automatically on the same port.
- **`Strata-Metal Options` (Qwen4):** toggle **Metal 4 Boost** (`Zero-Cut`, `MFlashKV` hot-pool zero-cut, `simdgroup_matrix` HC & Dense GEMV, `2×1` Q6_K LM-head MMA, fused shared-expert SwiGLU, FP16 routed IQ MoE, dynamic `XPREP_MASK`, flat dispatch, and `MTLBinaryArchive` pipeline cache — 100% lossless, enabled by default), switch `T=1` expert arena between **`Resident Zero-Cut (12.7 GB)`** and **`Balanced (9.5 GB)`**, and enable **Elastic Vision (`mmproj-F16.gguf`)** on **`Metal GPU`** (`~0.45s/img`, automatic CPU fallback) or **`CPU`** (`0 Metal VRAM`) — both load on demand and auto-unload after 120s idle (`0 GB` idle RAM), with a built-in one-click **`Install / Download Vision (mmproj)`** installer.
- **`NemoChonk Options` (95B):** contextual submenu with **`32K / 64K / 128K`** context selector, **`11.0 GB / 8.0 GB / Auto`** SSD-streaming arena, opt-in lossless **`--spec 6`** suffix speculative decoding for copy/edit/JSON tasks, **`Select NemoChonk GGUF Model…`**, **`Pack STRX Experts (.experts)…`**, and one-click **`Download / Setup NemoChonk-Nano-95B…`** (`UD-IQ2_XXS`). Automatically loads and persists `nc_profile.bin` alongside the model for fast cold starts.
- **`Muse-Glimmer Options` (30B):** contextual submenu with **`32K / 64K / 128K`** context selector, **`Q4_1 / FP16`** Global KV cache, **`DFlash-2 (n_max=7 / n_max=6 / Off)`** speculative decoding, default reasoning effort (**`low / medium / high / xhigh`**), **`Select Muse-Glimmer GGUF Model…`**, **`Select DFlash-2 Draft GGUF…`**, and one-click **`Download / Setup Muse-Glimmer-1.5-30B…`** (`UD-IQ3_M` ~12 GB + `DFlash-2` ~1.8 GB from Hugging Face). Uses Meta's recommended sampling defaults (`temp=1.0`, `top_p=0.95`, `top_k=64`).
- **Live JSON Metrics:** parses **Strata-Metal JSON `/metrics`** for live prompt/generation throughput and KV context usage (preserving the last non-zero avg tok/s between turns).
- **Port & Lifecycle:** configurable port (default `8080`), clean process-tree shutdown (`SIGTERM` to child Metal binary), crash auto-restart with backoff, **Open Server Log**, **Install / Update Strata-Metal…** (installs all engine binaries and interactively asks which model(s) to download, or `0` for engine-only), **Check for Engine Updates**, **Open Models Folder**, and **Start at Login**.

</details>

<details>
<summary><strong>Install from Source (<code>install.sh</code>) &amp; <code>pi</code> Coding Harness</strong></summary>

### Install from Source (`install.sh`)

Builds `QwenSpark.app` from source and auto-configures the `pi` harness (`Homebrew`, `Node.js 22`, `pi`, `~/.pi/agent/models.json` & `settings.json`):

```bash
./install.sh                    # Default: Strata-Metal T=1 (512K)
./install.sh --mode strata-t3   # Default: Strata-Metal Looped T=3 (512K)
./install.sh --mode nemochonk   # Default: NemoChonk-Nano-95B (128K)
./install.sh --mode muse-glimmer # Default: Muse-Glimmer-1.5-30B (128K)
./install.sh --dry-run          # Preview without modifying the system
```

### Register All Modes in `~/.pi/agent/models.json`

`Strata-Metal` serves an OpenAI-compatible API on `http://127.0.0.1:8080/v1`:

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
          "id": "NemoChonk-Nano-95B-Metal",
          "name": "NemoChonk-Nano-95B-A7B (Strata-Metal SSD Stream · 128K)",
          "reasoning": true,
          "input": ["text"],
          "cost": { "input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0 },
          "contextWindow": 131072,
          "maxTokens": 32768
        },
        {
          "id": "Muse-Glimmer-1.5-30B-Metal",
          "name": "Muse-Glimmer-1.5-30B UD-IQ3_M + DFlash-2 (Strata-Metal 128K)",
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

> **Note for Qwen4:** Qwen4's chat template supports `reasoning_effort` values `low`, `high`, and `xhigh` (not `medium`, which is `pi`'s default). Always pass `:high` or `--thinking high`. When **Strata-Metal Vision (`mmproj`)** is enabled, set `"input": ["text", "image"]` on the Strata model entry so `pi` can send image attachments.

```bash
# With Strata-Metal T=1 (default)
pi --no-extensions --no-mcp --no-skills --model qwenspark/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS:high

# With Strata-Metal Looped T=3
pi --no-extensions --no-mcp --no-skills --model qwenspark/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-Looped-T3:high

# With NemoChonk-Nano-95B (128K)
pi --no-extensions --no-mcp --no-skills --model qwenspark/NemoChonk-Nano-95B-Metal

# With Muse-Glimmer-1.5-30B (128K + DFlash-2)
pi --no-extensions --no-mcp --no-skills --model qwenspark/Muse-Glimmer-1.5-30B-Metal:high
```

### Tuned Auto-Compaction (`~/.pi/agent/settings.json`)

| Context Preset | `reserveTokens` | `keepRecentTokens` |
|---|---|---|
| `32K` (`32768`) | `6144` | `8192` |
| `64K` (`65536`) | `10240` | `16384` |
| `128K+` (`131072` / `524288`) | `16384` | `32768` |

</details>

<details>
<summary><strong>Benchmarks &amp; Empirical Findings (M4 Pro 24 GB)</strong></summary>

### `Qwen4-35B-A3B` Decode Benchmark (`RiccardoTOTI/strata-metal`, Greedy `--temp 0`)

Measured on **MacBook Pro M4 Pro (24 GB unified RAM)** with `Qwen4-35B-A3B GSQ-RCO-IQ3_XXS` + `DFlash 2 --spec 8` (`512K` MFlashKV) across the 3-task `repro_metal.py` code & math suite (`LRUCache`, `merge_intervals`, modular arithmetic, verified with live Python `exec()`):

| Configuration | Quality | Mean Decode (`tok/s`) | Speedup | Cuts | Footprint (`GB`) |
|---|---|---:|---:|---:|---:|
| Upstream `qoder3/Strata` (`T=1`, `9.5 GB` arena) | **3/3 PASS (`EXEC_OK`)** | `80.62` | `1.00×` | `8,730` *(240-tok)* | `~13.3` |
| **`RiccardoTOTI/strata-metal` Lossless** (`12.7 GB` Resident, Metal 4 Boost) | **3/3 PASS (`EXEC_OK`)** | **`135.34`** | **`1.68×`** | **`0`** | `~16.5` |

### `NemoChonk-Nano-95B-A7B` (`UD-IQ2_XXS`, `context=131072`, Round 3 vs `llama.cpp`)

Measured on **Apple M4 Pro 24 GB (`273 GB/s`, macOS 27.2.1)** with `strata-nemochonk` (`--arena-gb 11.0 --prompt-chunk 1024 --expert-profile nc_profile.bin --nfcheck`, `moe_mm=1`, `spec=0`):

| Metric | `llama.cpp` (`8 GiB`) | **`strata-nemochonk` Round 3 (`11 GB`)** | vs `llama.cpp` |
|:---|---:|---:|---:|
| **0K Decode Mean** (`3/3` `exec()`) | `16.9 tok/s` | **`27.3 tok/s`** (`27.0 / 28.5 / 26.5`) | **`+62%`** |
| **4K Prefill / Decode T1–T2** (`3/3` NIAH) | `164.4` / `13.1–15.3 tok/s` | **`283.8`** / **`21.8–23.8 tok/s`** | **`+73%` prefill** |
| **32K Prefill / Decode T1–T2** (`3/3` NIAH) | `171.9` / `14.0–15.0 tok/s` | **`275.5`** / **`22.0–23.5 tok/s`** | **`+60%` prefill** |
| **128K Prefill / Decode T1–T2** (`3/3` NIAH) | `134.7` / `14.2–15.2 tok/s` | **`284.8`** / **`22.1–23.3 tok/s`** | **`2.11×` prefill** |
| **128K Warm TTFT / RSS** | `4.22 s` / `9.97 GB` | **`1.87 s`** / **`10.20 GB`** | **`2.26×` TTFT** |

> Opt-in **`--spec 6`** (`EXACT GREEDY MATCH: True`): `26.7 → 31.9 tok/s` (`+19.5%`, `74.2%` acc) on repetitive JSON/edit prompts.

### `Muse-Glimmer-1.5-30B` (`UD-IQ3_M + DFlash-2`, `context=131072`, vs `llama.cpp`)

Measured on **Apple M4 Pro 24 GB (`273 GB/s`, macOS 27.2.1)** with `strata-muse` (`--kv-type q4_1`, Meta sampling defaults `temp=1.0, top_p=0.95, top_k=64`, `effort=high`):

| Metric | `llama.cpp` (`223a76a`) | `strata-muse --spec 6` | **`strata-muse --spec 7`** *(default)* | vs `llama.cpp` |
|:---|---:|---:|---:|---:|
| **0K Decode Mean** (`3/3` `exec()`) | `30.2 tok/s` (`n_max=6`) | `34.4 tok/s` | **`36.5 tok/s`** (`36.6 / 38.2 / 34.8`) | **`+20.9%`** |
| **4K Prefill / Decode** (`3/3` NIAH) | `120.9` / `21.1 tok/s` | `120.7–122.8` / **`25.1 tok/s`** | — | **`+19.0%` dec** |
| **4K Turn 2 Cached / TTFT** | `3,523` / `2.34 s` | **`3,510` / `2.58 s`** *(low: `PASS` `2.03 s`)* | — | **100% cache hit** |
| **32K Prefill / Decode** (`3/3` NIAH) | `241.1 s` / `15.1 tok/s` | `243.3 s` (`111.0`) / **`20.2 tok/s`** | — | **`+33.8%` dec** |
| **32K Turn 2 Cached / TTFT** | `26,987` / `2.66 s` | **`26,974` / `3.10 s`** | — | **100% cache hit** |

> Live `pi` harness verified with default `--spec 7`: Q&A (`--thinking high`, `391`), `read` tool call with numeric `offset=1, limit=20` (`44.5 tok/s` T1, `37.8 tok/s` T2, `1,248/1,248` cache hit), parallel `bash`+`read` in `--mode json` (`41.0 tok/s`, `isError=False`, `1,548/1,548` cache hit). 64-token greedy parity: **64/64 exact**, **`37.9 tok/s`**, warm startup **`141–172 ms`**.

### `pi` Harness Evaluation (`benchmarks/run_pi_eval.py`)

```bash
PYTHONPATH=. python3 benchmarks/run_pi_eval.py --model strata-metal/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS --thinking high
```

*(Use `--model qwenspark/Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS` if your `~/.pi/agent/models.json` uses the `qwenspark` provider name.)*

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
- **`Strata-Metal T=1` (`RiccardoTOTI/strata-metal` + Metal 4 Boost + DFlash 2)** reaches **`135+ tok/s`** decode (`+67.9%` over upstream `qoder3/Strata`), runs **100% lossless with `0` host cuts** at `12.7 GB` Resident arena (`~16.9 GB` RSS) — or switch to **`Balanced (9.5 GB)`** to save `~4 GB` RAM — and unlocks **512K context** via `MFlashKV`.
- **`Strata-Metal Looped T=3`** cuts RSS down to **~7.5 GB** and trims **22% thinking tokens** on long-context tasks when memory is tight.
- **`NemoChonk-Nano-95B`** delivers **flat `~285 tok/s` prefill and `22–23 tok/s` decode up to 128K** on 24 GB Unified Memory (`~10.2 GB` RSS) via contiguous `STRX` SSD streaming.
- **`Muse-Glimmer-1.5-30B`** hits **`36.5 tok/s`** (`0K`, `--spec 7`), **`25.1 tok/s`** (`4K`), and **`20.2 tok/s`** (`32K`) with DFlash-2 lossless speculative decoding and 100% multi-turn prefix cache reuse via prompt-end SWA+DFlash KV snapshots.

</details>

<details>
<summary><strong>Why <code>Qwen4-35B</code>, <code>NemoChonk-95B</code> &amp; <code>Muse-Glimmer-30B</code> Fit on 24 GB Apple Silicon</strong></summary>

On a **24 GB Apple Silicon Mac**, macOS caps default Metal wired memory at ~75% (~18 GB), leaving ~4–6 GB for macOS and your IDE/browser.

| Metric | **`IQ3_XXS` (3.25 bpw) — Recommended** | `IQ3_S` (3.50 bpw) |
|---|---|---|
| Shard 1 file size | **15.54 GB** | 16.61 GB |
| Strata-Metal RSS (`T=1 Resident` / `T=1 Balanced` / `Looped T=3`) | **~16.9 GB / ~12.5 GB / ~7.5 GB** | ~17.5 GB / ~13.3 GB / ~8.5 GB |
| Layer-2 N-gram PLE (SSD-streamed) | **0 GB VRAM** (NVMe SSD) | **0 GB VRAM** |
| **5-Benchmark Task Avg (`xhigh`)** | **76.08 (100.2% of BF16 base)** | 74.67 (98.4% of BF16 base) |
| Agentic coding (`TB 2.1` / `DeepSWE`) | **62.9 / 63.7** | 59.6 / 61.1 |

1. **Hybrid Attention makes long context cheap:** `Qwen4-35B-A3B` uses **30 Gated DeltaNet layers** ($O(1)$ state) + **10 Qwen Sparse Attention layers** (`512K` with `MFlashKV + K4V4`); `NemoChonk-Nano-95B` uses **32 Gated DeltaProduct layers** ($O(1)$ state) + **8 DSA MQA-16 layers** (`128K`, `top_k=2048`); `Muse-Glimmer-1.5-30B` uses **39 SWA-2048 FP16 ring layers** + **13 Global Q4_1 NoPE layers** (`128K`).
2. **NVMe SSD Streaming:** `Strata-Metal` streams sparse Layer-2 N-gram PLE lookups (`--ple-gguf`) and contiguous `STRX` v1 MoE experts directly from Apple Silicon NVMe SSD (`F_NOCACHE`) instead of exhausting Unified Memory.

</details>

<details>
<summary><strong>Repository Structure &amp; Releasing New Versions</strong></summary>

```text
QwenSpark/
├── README.md
├── LICENSE                       # MIT License
├── VERSION                       # Semantic Version source of truth (X.Y.Z)
├── install.sh                    # Automated macOS installer (brew, pi, app, config)
├── pyproject.toml
├── .github/workflows/
│   └── release.yml               # SemVer CI build (.zip, .dmg, SHA256SUMS, Homebrew Cask)
├── Casks/
│   └── qwenspark.rb              # Homebrew Cask (auto-updated on release)
├── docs/
│   ├── qwenspark-icon.png        # App icon for README header
│   └── qwenspark-menu.webp       # Menu bar UI screenshot
├── macos_menubar/
│   ├── QwenSpark.swift           # Native Swift/AppKit Strata-Metal menu bar app
│   ├── AppIcon.icns              # Emerald Spark Core macOS app icon
│   └── build.sh                  # Builds & ad-hoc signs QwenSpark.app
└── benchmarks/
    ├── run_pi_eval.py            # 4-task standalone pi harness coding benchmark
    └── run_benchmark.py          # Local coding task definitions
```

### Releasing a New Version (Semantic Versioning)

1. Bump `VERSION` and `pyproject.toml` (`MAJOR.MINOR.PATCH`, e.g. `3.0.0`).
2. Commit and push a matching SemVer tag:
   ```bash
   git tag v3.0.0
   git push origin v3.0.0
   ```
3. GitHub Actions ([`.github/workflows/release.yml`](./.github/workflows/release.yml)) automatically builds `QwenSpark.app` on `macos-15` (`arm64`), publishes `.zip`, `.dmg`, and `SHA256SUMS.txt` to GitHub Releases, and updates [`Casks/qwenspark.rb`](./Casks/qwenspark.rb) on `main` using `GITHUB_TOKEN`.

</details>

---

## License

Licensed under the **MIT License** — see [LICENSE](./LICENSE).
