# offsec-ai-lab

Standalone bootstrap scripts for provisioning a local **Uncensored AI & Cybersecurity Lab** across Linux (NVIDIA GPU + Ollama + Open WebUI) and Windows lab hosts.

## Included Scripts

| Script | Target OS | Purpose |
| --- | --- | --- |
| [`build-lab.sh`](build-lab.sh) | Ubuntu 22.04+ (NVIDIA GPU) | Installs NVIDIA drivers, Docker, Ollama, Open WebUI (port `8080`), and pulls curated cybersecurity & uncensored LLMs. |
| [`build-lab.ps1`](build-lab.ps1) | Windows Server 2025 / Windows 11 | Configures local administrator accounts, firewall rules (RDP `3389`, SSH `22`, App `8080`), OpenSSH Server, and optional hostname. |

## Cybersecurity Models (`build-lab.sh`)

`build-lab.sh` supports three VRAM-aware model profiles via `--profile` (or `MODEL_PROFILE`):

| Model | Pull Identifier | Approx. Size | Role / Strength | Profiles |
| --- | --- | --- | --- | --- |
| **Foundation-Sec-8B-Reasoning** | `hf.co/mradermacher/Foundation-Sec-8B-Reasoning-GGUF:Q4_K_M` | ~5.0 GB | Cisco Foundation AI's cybersecurity reasoning model (CVE analysis, SecOps, threat intelligence, IR) | `standard`, `heavy` |
| **RedSage-Qwen3-8B-DPO** | `hf.co/mradermacher/RedSage-Qwen3-8B-DPO-GGUF:Q4_K_M` | ~5.1 GB | RISys-Lab (ICLR 2026) Qwen3-based cybersecurity generalist covering security frameworks, tools, and dual-use workflows | `minimal`, `standard`, `heavy` |
| **DeepHat-V1-7B** | `hf.co/mradermacher/DeepHat-V1-7B-GGUF:Q4_K_M` | ~4.7 GB | Evolution of WhiteRabbitNeo (Qwen2.5-Coder 7B, 128K context) tuned for red teaming, offensive reasoning, and code audits | `minimal`, `standard`, `heavy` |
| **Dolphin 3.0 (8B)** | `dolphin3:8b` | ~4.9 GB | Uncensored general-purpose Llama 3.1 8B assistant for instruction following and scripting | `standard`, `heavy` |
| **Qwen3-Coder Abliterated (30B MoE)** | `huihui_ai/qwen3-coder-abliterated:30b` | ~19 GB | Uncensored 30B MoE (3.3B active, 256K context) for deep code review, exploit development analysis, and agentic workflows | `heavy` |

### Profile Requirements
- **`minimal`** (8 GB VRAM): `RedSage-Qwen3-8B-DPO`, `DeepHat-V1-7B`
- **`standard`** *(default, 8–16 GB VRAM)*: `Foundation-Sec-8B-Reasoning`, `RedSage-Qwen3-8B-DPO`, `DeepHat-V1-7B`, `dolphin3:8b`
- **`heavy`** (24 GB+ VRAM): everything in `standard` + `huihui_ai/qwen3-coder-abliterated:30b`

## Usage

### Linux GPU Host (`build-lab.sh`)

```bash
chmod +x build-lab.sh

# Default (standard profile)
sudo ./build-lab.sh

# 24GB+ VRAM GPU (adds Qwen3-Coder 30B MoE abliterated)
sudo ./build-lab.sh --profile heavy

# Skip NVIDIA driver install (e.g., cloud GPU image with preinstalled drivers)
sudo ./build-lab.sh --skip-drivers

# Pull or refresh models on an existing Ollama host
./build-lab.sh --models-only --profile heavy
```

After rebooting (when installing NVIDIA drivers), open Open WebUI at `http://<host-ip>:8080`. Logs are written to `/var/log/build-lab.log`.

### Windows Lab Host (`build-lab.ps1`)

Run from an elevated PowerShell session (**Run as Administrator**). `-AdminPassword` is required and is not hardcoded in the script.

```powershell
# Basic setup
.\build-lab.ps1 -AdminPassword 'YourSecurePassword!'

# Skip computer rename
.\build-lab.ps1 -AdminPassword 'YourSecurePassword!' -SkipRename

# Custom admin user and NetBIOS hostname (<= 15 chars)
.\build-lab.ps1 -AdminUserName Admin -AdminPassword 'YourSecurePassword!' -WindowsHostname UAI-OffSec
```

Logs are written to `C:\Windows\Temp\build-lab.log`.

## Disclaimer

These scripts and models are intended strictly for **authorized security research, penetration testing, education, and defensive operations** within isolated lab environments or systems for which you have explicit permission.
