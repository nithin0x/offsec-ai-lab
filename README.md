# offsec-ai-lab

Bootstrap scripts for deploying an **Uncensored AI & Cybersecurity Lab** either **locally** or on **AWS EC2**, with Docker, Ollama, Open WebUI, and current open-weight cybersecurity LLMs.

## Included Scripts

| Script | Target OS | Deployment Options |
| --- | --- | --- |
| [`build-lab.sh`](build-lab.sh) | Linux (Ubuntu/Debian/Fedora), macOS (AWS CLI) | Interactive menu + CLI flags for **Local Machine** (`--mode local`), **AWS EC2 Provisioning** (`--mode aws`), and **AWS On-Host** (`--mode aws-host`). |
| [`build-lab.ps1`](build-lab.ps1) | Windows Server 2025 / Windows 11 | Interactive prompt + `-Mode Local` or `-Mode AWS` for local VMs vs AWS EC2 Windows hosts. |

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

---

## Usage

### Interactive Menu (Local or AWS)

Run `build-lab.sh` without `--mode` to select your deployment target and model profile interactively:

```bash
chmod +x build-lab.sh
./build-lab.sh
```

```text
Select deployment target:
  1) Local Machine   - Install Docker, Ollama, Open WebUI & models on this host
  2) AWS (Provision) - Launch & bootstrap a new AWS EC2 GPU instance via AWS CLI
  3) AWS (On-Host)   - Configure this existing AWS EC2 instance directly
```

### Option 1: Local Machine (`--mode local`)

Installs NVIDIA drivers only if an NVIDIA GPU is detected without working drivers (falls back cleanly to CPU mode if no GPU is present), installs Docker and Ollama if missing, pulls the selected models, and binds Open WebUI to `127.0.0.1:8080` by default.

```bash
# Default standard profile (binds to 127.0.0.1:8080)
sudo ./build-lab.sh --mode local

# 24GB+ VRAM local GPU (adds Qwen3-Coder 30B MoE abliterated)
sudo ./build-lab.sh --mode local --profile heavy

# Expose Open WebUI on your LAN instead of localhost only
sudo ./build-lab.sh --mode local --bind 0.0.0.0 --port 8080

# Only pull/update models on an existing Ollama machine
./build-lab.sh --models-only --profile heavy
```

### Option 2: AWS EC2 Provisioning (`--mode aws`)

Runs from your local machine using the AWS CLI (no `sudo` needed). It automatically:
- Resolves the latest official Ubuntu 24.04 LTS AMI via SSM Parameter Store
- Creates/reuses a Security Group restricted to **your current public IP (`/32`)** for Open WebUI (`8080`) and SSH (`22`, if a key pair is supplied)
- Launches a GPU instance (default `g6.xlarge` with 24 GB NVIDIA L4) with an **encrypted `gp3` EBS volume** (default `120 GB`) and **IMDSv2 enforced** (`HttpTokens=required`, `HttpPutResponseHopLimit=2` for containers)
- Embeds and runs `build-lab.sh --mode aws-host` via EC2 `user-data` (and auto-reboots once after NVIDIA driver install)

```bash
# Interactive AWS prompts (region, instance type, key pair, IP lock)
./build-lab.sh --mode aws

# Non-interactive AWS launch (example: g6.xlarge with heavy profile)
./build-lab.sh --mode aws \
  --region us-east-1 \
  --instance-type g6.xlarge \
  --volume-size 150 \
  --key-name my-ec2-key \
  --profile heavy \
  --yes
```

#### Configuring an Existing AWS EC2 Host (`--mode aws-host`)

If you already launched an Ubuntu GPU EC2 instance manually and SSH'd into it:

```bash
sudo ./build-lab.sh --mode aws-host --profile heavy
```

---

### Windows Lab Host (`build-lab.ps1`)

Run from an elevated PowerShell session (**Run as Administrator**). `-AdminPassword` is required and is never hardcoded.

```powershell
# Interactive prompt for Local vs AWS
.\build-lab.ps1 -AdminPassword 'YourSecurePassword!'

# Local VM / workstation (Domain & Private firewall profiles only)
.\build-lab.ps1 -Mode Local -AdminPassword 'YourSecurePassword!' -SkipRename

# AWS EC2 Windows instance (Domain/Private/Public firewall + IMDSv2 metadata check)
.\build-lab.ps1 -Mode AWS -AdminUserName Admin -AdminPassword 'YourSecurePassword!' -WindowsHostname UAI-OffSec
```

Logs are written to `/var/log/build-lab.log` (Linux) and `C:\Windows\Temp\build-lab.log` (Windows).

## Disclaimer

These scripts and models are intended strictly for **authorized security research, penetration testing, education, and defensive operations** within isolated lab environments or systems for which you have explicit permission.
