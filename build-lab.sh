#!/usr/bin/env bash
# build-lab.sh — Uncensored AI for Offensive Security & Cybersecurity Lab
# Supports two deployment targets:
#   1. Local Machine   (--mode local)    : Provision Docker, Ollama, Open WebUI & models locally
#   2. AWS EC2         (--mode aws)      : Launch & bootstrap an AWS EC2 GPU instance via AWS CLI
#      AWS On-Host     (--mode aws-host) : Configure an existing AWS EC2 Ubuntu host directly
#
# Local / aws-host modes require root (sudo) unless --models-only is used.
# AWS provision mode (--mode aws) runs as a normal user with configured AWS CLI credentials.

set -euo pipefail

SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
LOG="/var/log/build-lab.log"

MODE="${LAB_MODE:-}"
MODEL_PROFILE="${MODEL_PROFILE:-}"
SKIP_DRIVERS=false
MODELS_ONLY=false
AUTO_REBOOT=false
ASSUME_YES=false

# Local / host networking defaults
BIND_HOST=""
WEBUI_PORT="${WEBUI_PORT:-8080}"

# AWS provisioning defaults
AWS_REGION="${AWS_REGION:-}"
AWS_INSTANCE_TYPE="${AWS_INSTANCE_TYPE:-g6.xlarge}"
AWS_VOLUME_SIZE="${AWS_VOLUME_SIZE:-120}"
AWS_KEY_NAME="${AWS_KEY_NAME:-}"
AWS_ALLOWED_CIDR="${AWS_ALLOWED_CIDR:-}"
AWS_INSTANCE_NAME="${AWS_INSTANCE_NAME:-offsec-ai-lab}"
AWS_AMI_ID="${AWS_AMI_ID:-}"
AWS_VPC_ID="${AWS_VPC_ID:-}"
AWS_SUBNET_ID="${AWS_SUBNET_ID:-}"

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
Usage: ./build-lab.sh [OPTIONS]

Provision a local machine or launch & bootstrap an AWS EC2 GPU instance with
Docker, Ollama, Open WebUI, and curated cybersecurity LLMs.

When run without --mode in an interactive terminal, displays a menu to choose
between Local Machine and AWS setup.

Deployment Mode Options:
  --mode <mode>            Target mode:
                             local    - Set up on this local Linux host (requires sudo)
                             aws      - Launch & bootstrap a new AWS EC2 GPU instance via AWS CLI
                             aws-host - Configure an existing AWS EC2 Ubuntu instance (requires sudo)

Model Options:
  --profile <name>         Model bundle: standard (default), heavy, minimal
                             standard (8-16 GB VRAM):
                               Foundation-Sec-8B-Reasoning, RedSage-Qwen3-8B-DPO,
                               DeepHat-V1-7B, dolphin3:8b
                             heavy (24 GB+ VRAM):
                               standard pack + huihui_ai/qwen3-coder-abliterated:30b
                             minimal (8 GB VRAM):
                               RedSage-Qwen3-8B-DPO, DeepHat-V1-7B
  --models-only            Only pull the selected Ollama models (skip host setup)

Host Options (local / aws-host):
  --skip-drivers           Skip NVIDIA driver installation
  --bind <ip>              Open WebUI bind address (default: 127.0.0.1 in local, 0.0.0.0 in aws-host)
  --port <port>            Open WebUI port (default: 8080)
  --auto-reboot            Automatically reboot if NVIDIA drivers were freshly installed

AWS Provisioning Options (--mode aws):
  --region <region>        AWS region (default: AWS_REGION, aws cli config, or us-east-1)
  --instance-type <type>   EC2 GPU instance type (default: g6.xlarge — 24GB NVIDIA L4)
  --volume-size <gb>       Encrypted gp3 root EBS volume size in GB (default: 120)
  --key-name <name>        EC2 SSH key pair name (optional; omit to use SSM Session Manager)
  --allowed-cidr <cidr>    CIDR allowed for port 8080 / SSH (default: your current public IP /32)
  --instance-name <name>   Name tag for EC2 instance & security group prefix (default: offsec-ai-lab)
  --ami-id <ami>           Override Ubuntu 24.04 AMI ID (default: auto-resolved via SSM)
  --vpc-id <vpc>           Target VPC ID (default: account default VPC)
  --subnet-id <subnet>     Target Subnet ID (optional)
  -y, --yes                Skip launch confirmation prompt

General:
  -h, --help               Show this help message

Examples:
  # Interactive menu (choose Local or AWS)
  ./build-lab.sh

  # Local machine setup
  sudo ./build-lab.sh --mode local --profile standard

  # Provision & auto-bootstrap an AWS EC2 GPU instance
  ./build-lab.sh --mode aws --region us-east-1 --instance-type g6.xlarge --profile heavy

  # Configure an existing AWS EC2 instance you are SSH'd into
  sudo ./build-lab.sh --mode aws-host --profile heavy

  # Only refresh/pull models on an existing Ollama host
  ./build-lab.sh --models-only --profile heavy
EOF
}

require_arg() {
  if [[ "$2" -lt 2 ]]; then
    echo "Error: $1 requires a value." >&2
    exit 1
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode)
      require_arg "$1" $#
      MODE="$2"
      shift 2
      ;;
    --profile)
      require_arg "$1" $#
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
    --auto-reboot)
      AUTO_REBOOT=true
      shift
      ;;
    --bind)
      require_arg "$1" $#
      BIND_HOST="$2"
      shift 2
      ;;
    --port)
      require_arg "$1" $#
      WEBUI_PORT="$2"
      shift 2
      ;;
    --region)
      require_arg "$1" $#
      AWS_REGION="$2"
      shift 2
      ;;
    --instance-type)
      require_arg "$1" $#
      AWS_INSTANCE_TYPE="$2"
      shift 2
      ;;
    --volume-size)
      require_arg "$1" $#
      AWS_VOLUME_SIZE="$2"
      shift 2
      ;;
    --key-name)
      require_arg "$1" $#
      AWS_KEY_NAME="$2"
      shift 2
      ;;
    --allowed-cidr)
      require_arg "$1" $#
      AWS_ALLOWED_CIDR="$2"
      shift 2
      ;;
    --instance-name)
      require_arg "$1" $#
      AWS_INSTANCE_NAME="$2"
      shift 2
      ;;
    --ami-id)
      require_arg "$1" $#
      AWS_AMI_ID="$2"
      shift 2
      ;;
    --vpc-id)
      require_arg "$1" $#
      AWS_VPC_ID="$2"
      shift 2
      ;;
    --subnet-id)
      require_arg "$1" $#
      AWS_SUBNET_ID="$2"
      shift 2
      ;;
    -y|--yes)
      ASSUME_YES=true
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

prompt_interactive_mode() {
  echo "================================================"
  echo "  Uncensored AI & Cybersecurity Lab Setup"
  echo "================================================"
  echo "Select deployment target:"
  echo "  1) Local Machine   - Install Docker, Ollama, Open WebUI & models on this host"
  echo "  2) AWS (Provision) - Launch & bootstrap a new AWS EC2 GPU instance via AWS CLI"
  echo "  3) AWS (On-Host)   - Configure this existing AWS EC2 instance directly"
  echo ""
  local choice
  read -r -p "Enter choice [1-3] (default: 1): " choice
  case "${choice:-1}" in
    1|local) MODE="local" ;;
    2|aws) MODE="aws" ;;
    3|aws-host) MODE="aws-host" ;;
    *)
      echo "Error: Invalid selection '$choice'." >&2
      exit 1
      ;;
  esac
}

prompt_interactive_profile() {
  echo ""
  echo "Select cybersecurity model profile:"
  echo "  1) standard (8-16 GB VRAM) - Foundation-Sec-8B, RedSage-Qwen3-8B, DeepHat-V1-7B, Dolphin3-8B"
  echo "  2) heavy    (24 GB+ VRAM)  - standard + Qwen3-Coder-Abliterated 30B MoE"
  echo "  3) minimal  (8 GB VRAM)    - RedSage-Qwen3-8B, DeepHat-V1-7B"
  echo ""
  local choice
  read -r -p "Enter choice [1-3] (default: 1): " choice
  case "${choice:-1}" in
    1|standard) MODEL_PROFILE="standard" ;;
    2|heavy) MODEL_PROFILE="heavy" ;;
    3|minimal) MODEL_PROFILE="minimal" ;;
    *)
      echo "Error: Invalid selection '$choice'." >&2
      exit 1
      ;;
  esac
}

# Interactive selection when --mode is not supplied
if [[ "$MODELS_ONLY" == true ]]; then
  MODE="${MODE:-local}"
  MODEL_PROFILE="${MODEL_PROFILE:-standard}"
elif [[ -z "$MODE" ]]; then
  if [[ -t 0 ]]; then
    prompt_interactive_mode
    if [[ -z "$MODEL_PROFILE" ]]; then
      prompt_interactive_profile
    fi
  else
    MODE="local"
    MODEL_PROFILE="${MODEL_PROFILE:-standard}"
  fi
else
  MODEL_PROFILE="${MODEL_PROFILE:-standard}"
fi

case "$MODE" in
  local|aws|aws-host) ;;
  *)
    echo "Error: Invalid mode '$MODE'. Choose local, aws, or aws-host." >&2
    exit 1
    ;;
esac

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

pull_models() {
  echo "[4/5] Pulling cybersecurity models (profile: $MODEL_PROFILE)..."
  for model in "${MODELS[@]}"; do
    echo "  -> Pulling $model ..."
    ollama pull "$model"
  done
  echo "  All ${#MODELS[@]} models pulled."
}

get_ec2_public_ip() {
  local token ip
  token="$(curl -fsS --connect-timeout 2 -X PUT "http://169.254.169.254/latest/api/token" \
    -H "X-aws-ec2-metadata-token-ttl-seconds: 60" 2>/dev/null || true)"
  if [[ -n "$token" ]]; then
    ip="$(curl -fsS --connect-timeout 2 -H "X-aws-ec2-metadata-token: $token" \
      "http://169.254.169.254/latest/meta-data/public-ipv4" 2>/dev/null || true)"
    echo "$ip"
  fi
}

setup_host() {
  local target_mode="$1"
  local driver_installed_now=false

  if [[ "$MODELS_ONLY" == true ]]; then
    if ! command -v ollama >/dev/null 2>&1; then
      echo "Error: ollama is not installed. Run without --models-only first." >&2
      exit 1
    fi
    pull_models
    echo "=== build-lab.sh (--models-only) finished $(date -u) ==="
    return 0
  fi

  if [[ "$EUID" -ne 0 ]]; then
    echo "Error: '$target_mode' mode requires root privileges." >&2
    echo "Run: sudo $0 --mode $target_mode --profile $MODEL_PROFILE" >&2
    exit 1
  fi

  exec > >(tee -a "$LOG") 2>&1
  echo "=== build-lab.sh started $(date -u) ==="
  echo "Mode: $target_mode | Profile: $MODEL_PROFILE (${#MODELS[@]} models)"

  if [[ -z "$BIND_HOST" ]]; then
    if [[ "$target_mode" == "aws-host" ]]; then
      BIND_HOST="0.0.0.0"
    else
      BIND_HOST="127.0.0.1"
    fi
  fi

  # ── [1/5] NVIDIA driver ──
  if [[ "$SKIP_DRIVERS" == true ]]; then
    echo "[1/5] Skipping NVIDIA driver installation (--skip-drivers)."
  elif command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi >/dev/null 2>&1; then
    echo "[1/5] Working NVIDIA driver already detected ($(nvidia-smi --query-gpu=name --format=csv,noheader | head -n1)); skipping install."
  else
    local has_nvidia_gpu=false
    if command -v lspci >/dev/null 2>&1 && lspci | grep -qi nvidia; then
      has_nvidia_gpu=true
    elif [[ "$target_mode" == "aws-host" ]] && command -v apt-get >/dev/null 2>&1; then
      # On AWS GPU instances pciutils may not be preinstalled yet
      apt-get update -qq
      apt-get install -y -qq pciutils
      if lspci | grep -qi nvidia; then
        has_nvidia_gpu=true
      fi
    fi

    if [[ "$has_nvidia_gpu" == true ]]; then
      if command -v apt-get >/dev/null 2>&1; then
        echo "[1/5] NVIDIA GPU detected. Installing NVIDIA driver (Ubuntu/Debian)..."
        apt-get update -qq
        apt-get install -y -qq ubuntu-drivers-common
        ubuntu-drivers install
        driver_installed_now=true
        echo "  NVIDIA driver installed. Reboot required before nvidia-smi works."
      elif command -v dnf >/dev/null 2>&1; then
        echo "[1/5] NVIDIA GPU detected on Fedora/RHEL without working nvidia-smi."
        echo "  Install RPM Fusion NVIDIA drivers (e.g., 'sudo dnf install akmod-nvidia xorg-x11-drv-nvidia-cuda') and reboot, or re-run with --skip-drivers."
      else
        echo "[1/5] NVIDIA GPU detected, but automatic driver install is only supported on Ubuntu/Debian. Continuing..."
      fi
    else
      echo "[1/5] No NVIDIA GPU detected; continuing in CPU mode."
    fi
  fi

  # ── [2/5] Docker ──
  echo "[2/5] Checking Docker..."
  if command -v docker >/dev/null 2>&1; then
    echo "  Docker already installed."
  elif command -v apt-get >/dev/null 2>&1; then
    echo "  Installing Docker (Ubuntu/Debian)..."
    apt-get update -qq
    apt-get install -y -qq docker.io
  elif command -v dnf >/dev/null 2>&1; then
    echo "  Installing Docker / Moby Engine (Fedora/RHEL)..."
    dnf install -y moby-engine
  else
    echo "Error: Docker is not installed and neither apt-get nor dnf was found." >&2
    exit 1
  fi
  systemctl enable --now docker
  local target_user="${SUDO_USER:-${USER:-ubuntu}}"
  if id "$target_user" >/dev/null 2>&1 && getent group docker >/dev/null 2>&1; then
    usermod -aG docker "$target_user"
  fi
  echo "  Docker is running."

  # ── [3/5] Ollama ──
  echo "[3/5] Checking Ollama..."
  if command -v ollama >/dev/null 2>&1; then
    echo "  Ollama already installed."
  else
    echo "  Installing Ollama..."
    curl -fsSL https://ollama.com/install.sh | sh
  fi
  systemctl enable --now ollama
  sleep 3
  echo "  Ollama is running."

  # ── [4/5] Pull models ──
  pull_models

  # ── [5/5] Open WebUI ──
  echo "[5/5] Starting Open WebUI (bind: ${BIND_HOST}:${WEBUI_PORT})..."
  if docker ps -a --format '{{.Names}}' | grep -qx 'open-webui'; then
    echo "  Existing open-webui container found; ensuring it is started..."
    docker start open-webui >/dev/null
  else
    docker run -d \
      --network=host \
      -v open-webui:/app/backend/data \
      -e HOST="$BIND_HOST" \
      -e PORT="$WEBUI_PORT" \
      -e OLLAMA_BASE_URL=http://127.0.0.1:11434 \
      -e 'DEFAULT_MODEL_METADATA={"capabilities":{"builtin_tools":false}}' \
      --name open-webui \
      --restart=always \
      ghcr.io/open-webui/open-webui:main
  fi
  echo "  Open WebUI running on ${BIND_HOST}:${WEBUI_PORT}."

  echo ""
  echo "=== build-lab.sh finished $(date -u) ==="

  local access_url="http://${BIND_HOST}:${WEBUI_PORT}"
  if [[ "$target_mode" == "aws-host" ]]; then
    local ec2_ip
    ec2_ip="$(get_ec2_public_ip)"
    if [[ -n "$ec2_ip" ]]; then
      access_url="http://${ec2_ip}:${WEBUI_PORT}"
    else
      access_url="http://<ec2-public-ip>:${WEBUI_PORT}"
    fi
  elif [[ "$BIND_HOST" == "0.0.0.0" ]]; then
    access_url="http://<your-ip>:${WEBUI_PORT}"
  fi

  if [[ "$driver_installed_now" == true ]]; then
    if [[ "$AUTO_REBOOT" == true ]]; then
      echo "Rebooting in 5 seconds to load the NVIDIA driver..."
      echo "After reboot, open: $access_url"
      echo "Log saved to $LOG"
      sleep 5
      reboot
    else
      echo "Reboot now to load the NVIDIA driver, then open: $access_url"
    fi
  else
    echo "Lab is ready! Open: $access_url"
  fi
  echo "Log saved to $LOG"
}

provision_aws() {
  if ! command -v aws >/dev/null 2>&1; then
    echo "Error: AWS CLI ('aws') is required for --mode aws." >&2
    echo "Install it from https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html" >&2
    exit 1
  fi

  echo "=== AWS EC2 GPU Lab Provisioner ==="
  echo "Checking AWS credentials..."
  local caller_arn
  if ! caller_arn="$(aws sts get-caller-identity --query 'Arn' --output text 2>&1)"; then
    echo "Error: AWS credentials are not configured or expired." >&2
    echo "$caller_arn" >&2
    echo "Run 'aws login' or 'aws configure' and try again." >&2
    exit 1
  fi
  echo "  Authenticated as: $caller_arn"

  if [[ -z "$AWS_REGION" ]]; then
    AWS_REGION="$(aws configure get region 2>/dev/null || true)"
    AWS_REGION="${AWS_REGION:-us-east-1}"
  fi

  if [[ -z "$AWS_ALLOWED_CIDR" ]]; then
    local my_ip
    my_ip="$(curl -fsS --connect-timeout 5 https://checkip.amazonaws.com 2>/dev/null | tr -d '[:space:]' || true)"
    if [[ -n "$my_ip" ]]; then
      AWS_ALLOWED_CIDR="${my_ip}/32"
    fi
  fi

  # Interactive prompts for AWS settings when TTY is attached and --yes wasn't passed
  if [[ -t 0 && "$ASSUME_YES" == false ]]; then
    local input
    echo ""
    read -r -p "AWS Region [$AWS_REGION]: " input
    AWS_REGION="${input:-$AWS_REGION}"

    read -r -p "EC2 GPU Instance Type (e.g. g6.xlarge=24GB L4, g5.xlarge=24GB A10G, g4dn.xlarge=16GB T4) [$AWS_INSTANCE_TYPE]: " input
    AWS_INSTANCE_TYPE="${input:-$AWS_INSTANCE_TYPE}"

    read -r -p "Root EBS Volume Size in GB [$AWS_VOLUME_SIZE]: " input
    AWS_VOLUME_SIZE="${input:-$AWS_VOLUME_SIZE}"

    read -r -p "EC2 Key Pair Name (leave blank for SSM Session Manager only) [${AWS_KEY_NAME:-none}]: " input
    if [[ -n "$input" && "$input" != "none" ]]; then
      AWS_KEY_NAME="$input"
    fi

    read -r -p "Allowed CIDR for Open WebUI/SSH [${AWS_ALLOWED_CIDR:-required}]: " input
    AWS_ALLOWED_CIDR="${input:-$AWS_ALLOWED_CIDR}"
  fi

  if [[ -z "$AWS_ALLOWED_CIDR" ]]; then
    echo "Error: Could not auto-detect your public IP. Pass --allowed-cidr <ip>/32." >&2
    exit 1
  fi

  if [[ "$AWS_ALLOWED_CIDR" == "0.0.0.0/0" ]]; then
    echo "Warning: --allowed-cidr is set to 0.0.0.0/0 (world-accessible). Consider restricting to <your-ip>/32." >&2
  fi

  # Resolve Ubuntu 24.04 LTS AMI via SSM Parameter Store
  if [[ -z "$AWS_AMI_ID" ]]; then
    echo "Resolving latest Ubuntu 24.04 LTS AMI in $AWS_REGION..."
    AWS_AMI_ID="$(aws ssm get-parameter \
      --region "$AWS_REGION" \
      --name /aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id \
      --query 'Parameter.Value' \
      --output text)"
  fi

  # Resolve VPC
  if [[ -z "$AWS_VPC_ID" ]]; then
    AWS_VPC_ID="$(aws ec2 describe-vpcs \
      --region "$AWS_REGION" \
      --filters Name=is-default,Values=true \
      --query 'Vpcs[0].VpcId' \
      --output text)"
    if [[ -z "$AWS_VPC_ID" || "$AWS_VPC_ID" == "None" ]]; then
      echo "Error: No default VPC found in $AWS_REGION. Specify --vpc-id and --subnet-id." >&2
      exit 1
    fi
  fi

  echo ""
  echo "Launch Summary:"
  echo "  Region        : $AWS_REGION"
  echo "  Instance Name : $AWS_INSTANCE_NAME"
  echo "  Instance Type : $AWS_INSTANCE_TYPE"
  echo "  AMI ID        : $AWS_AMI_ID"
  echo "  EBS Volume    : ${AWS_VOLUME_SIZE} GB gp3 (encrypted)"
  echo "  VPC           : $AWS_VPC_ID"
  echo "  Key Pair      : ${AWS_KEY_NAME:-<none - use SSM Session Manager>}"
  echo "  Allowed CIDR  : $AWS_ALLOWED_CIDR"
  echo "  Model Profile : $MODEL_PROFILE (${#MODELS[@]} models)"
  echo "  Open WebUI    : TCP $WEBUI_PORT"
  echo ""

  if [[ "$ASSUME_YES" == false ]]; then
    if [[ -t 0 ]]; then
      local confirm
      read -r -p "Launch this billable AWS EC2 GPU instance? [y/N]: " confirm
      if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        echo "Aborted."
        exit 0
      fi
    else
      echo "Error: Non-interactive AWS launch requires --yes." >&2
      exit 1
    fi
  fi

  # Create or reuse Security Group
  local sg_name="${AWS_INSTANCE_NAME}-sg"
  local sg_id
  sg_id="$(aws ec2 describe-security-groups \
    --region "$AWS_REGION" \
    --filters "Name=group-name,Values=${sg_name}" "Name=vpc-id,Values=${AWS_VPC_ID}" \
    --query 'SecurityGroups[0].GroupId' \
    --output text 2>/dev/null || true)"

  if [[ -z "$sg_id" || "$sg_id" == "None" ]]; then
    echo "Creating security group '$sg_name'..."
    sg_id="$(aws ec2 create-security-group \
      --region "$AWS_REGION" \
      --group-name "$sg_name" \
      --description "OffSec AI Lab access (Open WebUI / SSH)" \
      --vpc-id "$AWS_VPC_ID" \
      --query 'GroupId' \
      --output text)"
  else
    echo "Reusing existing security group '$sg_name' ($sg_id)..."
  fi

  echo "Authorizing TCP $WEBUI_PORT from $AWS_ALLOWED_CIDR..."
  aws ec2 authorize-security-group-ingress \
    --region "$AWS_REGION" \
    --group-id "$sg_id" \
    --protocol tcp \
    --port "$WEBUI_PORT" \
    --cidr "$AWS_ALLOWED_CIDR" >/dev/null 2>&1 || true

  if [[ -n "$AWS_KEY_NAME" ]]; then
    echo "Authorizing SSH (TCP 22) from $AWS_ALLOWED_CIDR..."
    aws ec2 authorize-security-group-ingress \
      --region "$AWS_REGION" \
      --group-id "$sg_id" \
      --protocol tcp \
      --port 22 \
      --cidr "$AWS_ALLOWED_CIDR" >/dev/null 2>&1 || true
  fi

  # Compress this script into a compact EC2 user-data bootstrap (< 16 KB limit)
  local encoded_script userdata_file
  encoded_script="$(gzip -c "$SCRIPT_PATH" | base64 | tr -d '\n')"
  userdata_file="$(mktemp)"
  trap 'rm -f "$userdata_file"' EXIT

  cat >"$userdata_file" <<EOF
#!/usr/bin/env bash
set -euo pipefail
echo "${encoded_script}" | base64 -d | gunzip > /usr/local/bin/build-lab.sh
chmod +x /usr/local/bin/build-lab.sh
/usr/local/bin/build-lab.sh --mode aws-host --profile "${MODEL_PROFILE}" --port "${WEBUI_PORT}" --auto-reboot
EOF

  local run_args=(
    --region "$AWS_REGION"
    --image-id "$AWS_AMI_ID"
    --instance-type "$AWS_INSTANCE_TYPE"
    --security-group-ids "$sg_id"
    --user-data "file://${userdata_file}"
    --metadata-options "HttpTokens=required,HttpEndpoint=enabled,HttpPutResponseHopLimit=2"
    --block-device-mappings "[{\"DeviceName\":\"/dev/sda1\",\"Ebs\":{\"VolumeSize\":${AWS_VOLUME_SIZE},\"VolumeType\":\"gp3\",\"Encrypted\":true,\"DeleteOnTermination\":true}}]"
    --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${AWS_INSTANCE_NAME}},{Key=Project,Value=offsec-ai-lab}]"
    --query 'Instances[0].InstanceId'
    --output text
  )

  if [[ -n "$AWS_KEY_NAME" ]]; then
    run_args+=(--key-name "$AWS_KEY_NAME")
  fi

  if [[ -n "$AWS_SUBNET_ID" ]]; then
    run_args+=(--subnet-id "$AWS_SUBNET_ID")
  fi

  echo "Launching EC2 instance..."
  local instance_id
  instance_id="$(aws ec2 run-instances "${run_args[@]}")"
  echo "  Launched instance: $instance_id"
  echo "Waiting for instance to enter 'running' state..."
  aws ec2 wait instance-running --region "$AWS_REGION" --instance-ids "$instance_id"

  local public_ip
  public_ip="$(aws ec2 describe-instances \
    --region "$AWS_REGION" \
    --instance-ids "$instance_id" \
    --query 'Reservations[0].Instances[0].PublicIpAddress' \
    --output text)"

  echo ""
  echo "================================================"
  echo "  AWS Lab Instance Launched!"
  echo "================================================"
  echo "  Instance ID   : $instance_id"
  echo "  Region        : $AWS_REGION"
  echo "  Public IP     : ${public_ip:-<none>}"
  echo "  Security Grp  : $sg_id ($AWS_ALLOWED_CIDR)"
  echo "  Open WebUI    : http://${public_ip:-<private-ip>}:${WEBUI_PORT}"
  echo ""
  echo "Bootstrap (NVIDIA drivers, Docker, Ollama, models & reboot) is running via user-data."
  echo "Allow ~10-20 minutes depending on the selected model profile ($MODEL_PROFILE)."
  echo ""
  if [[ -n "$AWS_KEY_NAME" && -n "$public_ip" && "$public_ip" != "None" ]]; then
    echo "Monitor progress via SSH:"
    echo "  ssh ubuntu@${public_ip} 'sudo tail -f /var/log/build-lab.log'"
  else
    echo "Monitor progress via AWS Systems Manager (if an SSM instance profile is attached):"
    echo "  aws ssm start-session --region $AWS_REGION --target $instance_id"
  fi
  echo ""
  echo "Remember to stop or terminate the GPU instance when done to avoid charges:"
  echo "  aws ec2 stop-instances --region $AWS_REGION --instance-ids $instance_id"
  echo "  aws ec2 terminate-instances --region $AWS_REGION --instance-ids $instance_id"
}

case "$MODE" in
  local|aws-host)
    setup_host "$MODE"
    ;;
  aws)
    provision_aws
    ;;
esac
