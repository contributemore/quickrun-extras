# QuickRun Extras

Optional, user-run companion setup for **QuickRun** (Windows / Microsoft Store **QuickRun Bar**).

QuickRun itself never downloads external binaries, runs remote installer scripts, or creates startup tasks. If you want optional AI or translation backends, run the readable [`setup.ps1`](setup.ps1) script yourself — pick all three features or just the ones you want.

> **Store & Standard installs supported:** `setup.ps1` automatically finds `settings.txt` in both `%APPDATA%\QuickRun\` (installer) and `%LOCALAPPDATA%\Packages\*QuickRun*\LocalState\` (Microsoft Store), or accepts `-SettingsPath` for portable builds. A backup (`settings.txt.bak`) is saved before modifying anything.

---

## Quick Start (Interactive Menu)

Download this repository (or clone it) and run `setup.ps1` in PowerShell:

```powershell
git clone https://github.com/contributemore/quickrun-extras.git
cd quickrun-extras
powershell -NoProfile -ExecutionPolicy Bypass -File .\setup.ps1
```

*(If your PowerShell execution policy already allows local scripts, you can run `.\setup.ps1` directly.)*

You can also inspect what is installed and configured at any time without making changes:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\setup.ps1 -Status
```

Or run any single step non-interactively using the flags below.

---

## Local LLM

Powers QuickRun's `help <question>` syntax assistant — and optionally offline `tr` translation and natural-language answers too (all on `127.0.0.1`, works even with `Offline mode: true`).

```powershell
.\setup.ps1 -LocalLlm
```

You can choose between two backends:

- **llama.cpp** (default when auto-selected):
  - Auto-detects your GPU and picks the right official `ggml-org/llama.cpp` Windows x64 build:
    - **NVIDIA GPU** → CUDA 12.4 (`-Backend cuda`)
    - **AMD / Intel GPU** → Vulkan (`-Backend vulkan`)
    - **CPU fallback** → CPU (`-Backend cpu`)
  - Downloads `Qwen3.5-4B-UD-Q4_K_XL.gguf` (~2.8 GB) from Hugging Face to `%LOCALAPPDATA%\Programs\llama-server\models\`.
  - Creates a plain, readable `start-help-llm.ps1` launcher (no hidden `.vbs` scripts).
  - Configures `Help LLM endpoint: http://127.0.0.1:8081/v1/chat/completions` and `Help LLM model: quickrun-help`.
  - Pass `-AutoStart` if you want a Startup shortcut to start `llama-server` minimized when you sign in (off by default).
- **Ollama** (`-LlmProvider ollama`):
  - Uses your existing Ollama install (or offers to install it via `winget install --id Ollama.Ollama -e --source winget`).
  - Pulls `qwen3.5:4b` (override with `-Model <tag>`).
  - Configures `Help LLM endpoint: http://127.0.0.1:11434/v1/chat/completions` and `Help LLM model: qwen3.5:4b`.

Examples:

```powershell
.\setup.ps1 -LocalLlm -LlmProvider ollama
.\setup.ps1 -LocalLlm -LlmProvider llamacpp -Backend vulkan
.\setup.ps1 -LocalLlm -AlsoForGeneralLlm -AutoStart
```

Pass `-AlsoForGeneralLlm` to also set `LLM endpoint` and `LLM model` so `tr` translation and instant answers can share the same local server.

Once running, test in QuickRun:

```text
help how do I sum the prime factors of 360?
```

---

## Gemini

Sets up Google's official [`gemini-api-cli`](https://github.com/google-gemini/gemini-api-cli) so QuickRun's `gemini` command works (`gemini -min how to bake a cake`, thinking flags `-min`/`-l`/`-m`/`-h`).

```powershell
.\setup.ps1 -Gemini
```

What it does:

1. Runs the official `google-gemini/gemini-api-cli` PowerShell installer.
2. Refreshes `PATH` in the current session and verifies `gemini-api` is installed.
3. Launches `gemini-api auth login` so you sign in with your own Google AI API key.

> Manual alternative: install from <https://github.com/google-gemini/gemini-api-cli> and run `gemini-api auth login`. QuickRun automatically detects `gemini-api` on `PATH` or in `%LOCALAPPDATA%\Programs\gemini-api\gemini-api.exe`.

---

## Translation

Configures QuickRun's `tr` and `translate` commands using any of QuickRun's supported public providers (no unofficial scraping endpoints):

```powershell
.\setup.ps1 -Translate
```

| Provider | Flag | Privacy & Cost |
|---|---|---|
| **Local LLM** | `-TranslateProvider llm` | Free, private, runs locally on your PC (shares the endpoint from `#local-llm`). |
| **DeepL API** | `-TranslateProvider deepl` | Official API; free tier includes 500,000 chars/month (keys ending in `:fx`). You provide your own key from [deepl.com/pro-api](https://www.deepl.com/pro-api). |
| **LibreTranslate** | `-TranslateProvider libretranslate` | Open-source self-hosted server (default `http://localhost:5000/translate`). |
| **MyMemory** | `-TranslateProvider mymemory` | Free, no API key — **keeps the text you send**. Opt-in only; do not use for confidential text. |

Examples:

```powershell
.\setup.ps1 -Translate -TranslateProvider llm
.\setup.ps1 -Translate -TranslateProvider deepl
.\setup.ps1 -Translate -TranslateProvider libretranslate -TranslateEndpoint http://localhost:5000/translate
```

To run LibreTranslate locally with Docker:

```powershell
docker run -it --rm -p 5000:5000 libretranslate/libretranslate
```

Or with Python:

```powershell
pip install libretranslate
libretranslate --load-only en,es,fr,de
```

Once configured, test in QuickRun:

```text
tr af good morning
paste | tr en
```

> **Tip:** QuickRun's `Live preview: true` sends `tr` queries after you pause typing. If you pick an online provider (`deepl` or `mymemory`), avoid typing confidential text after `tr`, or use a local provider (`llm` / local `libretranslate`).

---

## All-in-One

Run Local LLM + Gemini + Translation in one command:

```powershell
.\setup.ps1 -All
```

For portable QuickRun builds, point to your portable settings file:

```powershell
.\setup.ps1 -All -SettingsPath "C:\Path\To\QuickRun\data\settings.txt"
```

Preview what would change without writing files:

```powershell
.\setup.ps1 -Status
.\setup.ps1 -LocalLlm -WhatIf
```

---

## Uninstall

Stops any `llama-server` launched by this script, removes the optional `QuickRun Help LLM.lnk` startup shortcut (if created), restores the managed lines in `settings.txt` back to commented defaults, and asks before deleting downloaded `llama-server` binaries/models:

```powershell
.\setup.ps1 -Uninstall
```

---

## Privacy

- `setup.ps1` has zero telemetry and only talks to the official services for the options you pick:
  - `api.github.com` / `github.com` (official `ggml-org/llama.cpp` releases and `google-gemini/gemini-api-cli`)
  - `huggingface.co` (`unsloth/Qwen3.5-4B-GGUF`, only when installing `llama.cpp`)
  - `ollama.com` / `winget` (only if you choose Ollama and it isn't installed yet)
- Your DeepL API key (if provided) is stored only in your local `settings.txt` and is never echoed back or sent anywhere except DeepL's API.

## License

[MIT](LICENSE)
