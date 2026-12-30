#!/usr/bin/env bash
# build-lab.sh — Uncensored AI for Offensive Security & Cybersecurity Lab
# Installs NVIDIA drivers, Docker, Ollama, Open WebUI, and current open-weight
# cybersecurity models on an Ubuntu 22.04+ host with an NVIDIA GPU.
#
# Run as root or with sudo. Log: /var/log/build-lab.log

set -euo pipefail

LOG="/var/log/build-lab.log"
MODEL_PROFILE="${MODEL_PROFILE:-standard}"
SKIP_DRIVERS=false
MODELS_ONLY=false

STANDARD_MODELS=(
  "hf.co/mradermacher/Foundation-Sec-8B-Reasoning-GGUF:Q4_K_M"
  "hf.co/mradermacher/RedSage-Qwen3-8B-DPO-GGUF:Q4_K_M"
  "hf.co/mradermacher/DeepHat-V1-7B-GGUF:Q4_K_M"
  "dolphin3:8b"
)

HEAVY_EXTRA_MODELS=(
  "huihui_ai/qwen3-coder-abliterated:30b"
)

MINIMAL_MODELS=(
  "hf.co/mradermacher/RedSage-Qwen3-8B-DPO-GGUF:Q4_K_M"
  "hf.co/mradermacher/DeepHat-V1-7B-GGUF:Q4_K_M"
)

usage() {
  cat <<'EOF'
Usage: sudo ./build-lab.sh [OPTIONS]

Provision an Ubuntu 22.04+ GPU host with NVIDIA drivers, Docker, Ollama,
Open WebUI, and curated cybersecurity LLMs.

Options:
  --profile <name>   Model bundle to pull: standard (default), heavy, minimal
                     - standard (8-16 GB VRAM):
                         Foundation-Sec-8B-Reasoning, RedSage-Qwen3-8B-DPO,
                         DeepHat-V1-7B, dolphin3:8b
                     - heavy (24 GB+ VRAM):
                         standard pack + huihui_ai/qwen3-coder-abliterated:30b
                     - minimal (8 GB VRAM):
                         RedSage-Qwen3-8B-DPO, DeepHat-V1-7B
  --skip-drivers     Skip NVIDIA driver installation (use if already installed)
  --models-only      Only pull the selected Ollama models (skip host setup)
  -h, --help         Show this help message

Environment variables:
  MODEL_PROFILE      Same as --profile (CLI flag takes precedence)

Examples:
  sudo ./build-lab.sh
  sudo ./build-lab.sh --profile heavy
  sudo ./build-lab.sh --models-only --profile heavy
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --profile)
      if [[ $# -lt 2 ]]; then
        echo "Error: --profile requires an argument (standard, heavy, or minimal)." >&2
        exit 1
      fi
      MODEL_PROFILE="$2"
      shift 2
      ;;
    --skip-drivers)
      SKIP_DRIVERS=true
      shift
      ;;
    --models-only)
      MODELS_ONLY=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: Unknown option '$1'. Run with --help for usage." >&2
      exit 1
      ;;
  esac
done

case "$MODEL_PROFILE" in
  standard)
    MODELS=("${STANDARD_MODELS[@]}")
    ;;
  heavy)
    MODELS=("${STANDARD_MODELS[@]}" "${HEAVY_EXTRA_MODELS[@]}")
    ;;
  minimal)
    MODELS=("${MINIMAL_MODELS[@]}")
    ;;
  *)
    echo "Error: Invalid profile '$MODEL_PROFILE'. Choose standard, heavy, or minimal." >&2
    exit 1
    ;;
esac

if [[ "$MODELS_ONLY" == false && "$EUID" -ne 0 ]]; then
  echo "Error: Run this script as root or with sudo (or pass --models-only)." >&2
  exit 1
fi

if [[ "$EUID" -eq 0 ]]; then
  exec > >(tee -a "$LOG") 2>&1
fi

echo "=== build-lab.sh started $(date -u) ==="
echo "Selected model profile: $MODEL_PROFILE (${#MODELS[@]} models)"

pull_models() {
  echo "[4/5] Pulling cybersecurity models (profile: $MODEL_PROFILE)..."
  for model in "${MODELS[@]}"; do
    echo "  -> Pulling $model ..."
    ollama pull "$model"
  done
  echo "  All ${#MODELS[@]} models pulled."
}

if [[ "$MODELS_ONLY" == true ]]; then
  if ! command -v ollama >/dev/null 2>&1; then
    echo "Error: ollama is not installed. Run without --models-only first." >&2
    exit 1
  fi
  pull_models
  echo "=== build-lab.sh (--models-only) finished $(date -u) ==="
  exit 0
fi

# ── NVIDIA driver ──
if [[ "$SKIP_DRIVERS" == true ]]; then
  echo "[1/5] Skipping NVIDIA driver installation (--skip-drivers)."
else
  echo "[1/5] Installing NVIDIA driver..."
  apt-get update -qq
  apt-get install -y -qq ubuntu-drivers-common
  ubuntu-drivers install
  echo "  NVIDIA driver installed. Reboot required before nvidia-smi works."
fi

# ── Docker ──
echo "[2/5] Installing Docker..."
apt-get update -qq
apt-get install -y -qq docker.io
systemctl enable --now docker
if id "${SUDO_USER:-ubuntu}" >/dev/null 2>&1; then
  usermod -aG docker "${SUDO_USER:-ubuntu}"
fi
echo "  Docker installed. Log out and back in for the group to take effect."

# ── Ollama ──
echo "[3/5] Installing Ollama..."
curl -fsSL https://ollama.com/install.sh | sh
systemctl is-active --quiet ollama || systemctl start ollama
sleep 3
echo "  Ollama installed and running."

# ── Pull models ──
pull_models

# ── Open WebUI ──
echo "[5/5] Starting Open WebUI..."
if docker ps -a --format '{{.Names}}' | grep -qx 'open-webui'; then
  echo "  Existing open-webui container found; ensuring it is started..."
  docker start open-webui >/dev/null
else
  docker run -d \
    --network=host \
    -v open-webui:/app/backend/data \
    -e OLLAMA_BASE_URL=http://127.0.0.1:11434 \
    --name open-webui \
    --restart=always \
    ghcr.io/open-webui/open-webui:main
fi
echo "  Open WebUI running on port 8080."

echo ""
echo "=== build-lab.sh finished $(date -u) ==="
if [[ "$SKIP_DRIVERS" == false ]]; then
  echo "Reboot now to load the NVIDIA driver, then open http://<your-ip>:8080"
else
  echo "Open http://<your-ip>:8080 in your browser."
fi
echo "Log saved to $LOG"
