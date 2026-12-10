#!/bin/bash
set -ex

# Prevent interactive prompts during installation
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a

# coder dotfiles -y https://github.com/jsigman/dotfiles.git

# Check for unattended-upgrades process
if pgrep -x "unattended-upgrade" >/dev/null; then
  echo "The unattended-upgrades process is currently running."
  echo "Please wait for it to complete or stop it gracefully using:"
  echo "    sudo systemctl stop unattended-upgrades"
  echo "Then restart this script."
  exit 1
fi

# Proceed with the script
echo "No conflicting processes detected. Proceeding with installation..."

# Preamble
CLONE_DIR="$HOME/dotfiles"
BACKUP_DIR="$HOME/dotfiles_backup"
REPO_URL="git@github.com:jsigman/dotfiles.git"

# Clone the dotfiles repo with submodules
git clone --recurse-submodules "$REPO_URL" "$CLONE_DIR"

# Make a backup directory for existing dotfiles
mkdir -p "$BACKUP_DIR"

# Navigate to the clone directory and run the install script
cd "$CLONE_DIR" && python3 install.py

# Install Starship to user directory (no sudo required)
mkdir -p "$HOME/.local/bin"
curl -sS https://starship.rs/install.sh | sh -s -- -y --bin-dir "$HOME/.local/bin"

# Detect whether an NVIDIA GPU is physically attached (PCI vendor ID 0x10de)
has_nvidia_gpu() {
  if command -v lspci &>/dev/null; then
    lspci -n | grep -qi ' 10de:' && return 0
  fi
  grep -qsi '^0x10de' /sys/bus/pci/devices/*/vendor
}

if has_nvidia_gpu; then
  # Function to check if NVIDIA drivers are installed
  check_nvidia_drivers() {
    if ! command -v nvidia-smi &>/dev/null; then
      echo "NVIDIA drivers are not installed."
      return 1
    else
      echo "NVIDIA drivers are already installed."
      return 0
    fi
  }

  # Function to get the latest NVIDIA driver version
  get_latest_nvidia_driver() {
    apt-cache search nvidia-driver | grep -oP 'nvidia-driver-[0-9]+' | sort -V | tail -n1
  }
  NVIDIA_DRIVER_VERSION="nvidia-driver-560"

  # Check and install NVIDIA drivers if needed
  if ! check_nvidia_drivers; then
    echo "Installing NVIDIA drivers..."
    sudo apt update
    if [ -z "$NVIDIA_DRIVER_VERSION" ]; then
      NVIDIA_DRIVER_VERSION=$(get_latest_nvidia_driver)
    fi
    sudo apt install -y $NVIDIA_DRIVER_VERSION
    echo "Installed $NVIDIA_DRIVER_VERSION"
  else
    echo "NVIDIA drivers are already installed. Skipping installation."
  fi

  # Configure Nvidia for display
  sudo nvidia-xconfig --preserve-busid --enable-all-gpus
else
  echo "No NVIDIA GPU detected. Skipping NVIDIA driver install and configuration."
fi

# Install necessary packages
sudo apt update && sudo apt install -y \
  pandoc direnv tmux texlive-latex-base fd-find build-essential sqlite3 libvterm-dev bat

# Install yq (mikefarah, latest). The apt/PPA version is too old for the monorepo's
# .gitlab/discover-services-v2.sh. Installed to /usr/bin because /usr/bin precedes
# ~/.local/bin and /usr/local/bin on PATH.
sudo curl -sSL "https://github.com/mikefarah/yq/releases/latest/download/yq_linux_amd64" -o /usr/bin/yq
sudo chmod +x /usr/bin/yq

# Install docker-compose
if ! command -v docker-compose >/dev/null 2>&1; then
  echo "Installing docker-compose"
  sudo curl -L "https://github.com/docker/compose/releases/download/1.24.1/docker-compose-$(uname -s)-$(uname -m)" -o /usr/local/bin/docker-compose
  sudo chmod +x /usr/local/bin/docker-compose
fi

# Update Rust
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
source "$HOME/.cargo/env"
rustup update

# install claude
curl -fsSL https://claude.ai/install.sh | bash

# Install hunk (diff review)
curl -fsSL https://hunk.dev/install.sh | sh

# Install herdr (terminal multiplexer for coding agents)
curl -fsSL https://herdr.dev/install.sh | sh

# Install pup (Datadog CLI for AI agents)
if ! command -v pup >/dev/null 2>&1; then
  echo "Installing pup..."
  if command -v jq >/dev/null 2>&1; then
    PUP_LATEST_URL=$(curl -s https://api.github.com/repos/DataDog/pup/releases/latest | jq -r '.assets[] | select(.name | contains("Linux_x86_64.tar.gz") and (contains(".sbom") | not)) | .browser_download_url')
  else
    # Fallback without jq
    PUP_LATEST_URL=$(curl -s https://api.github.com/repos/DataDog/pup/releases/latest | grep -o '"browser_download_url": "[^"]*Linux_x86_64\.tar\.gz"' | grep -v sbom | head -1 | cut -d '"' -f 4)
  fi
  if [ -n "$PUP_LATEST_URL" ]; then
    curl -L -o /tmp/pup.tar.gz "$PUP_LATEST_URL"
    mkdir -p "$HOME/.local/bin"
    tar -xzf /tmp/pup.tar.gz -C "$HOME/.local/bin"
    chmod +x "$HOME/.local/bin/pup"
    rm /tmp/pup.tar.gz
    echo "pup installed successfully"
  else
    echo "Warning: Could not fetch pup latest release URL"
  fi
else
  echo "pup is already installed."
fi

# Install crane (container registry CLI, used by appeals `make start`)
if ! command -v crane >/dev/null 2>&1; then
  echo "Installing crane..."
  mkdir -p "$HOME/.local/bin"
  curl -sSL "https://github.com/google/go-containerregistry/releases/latest/download/go-containerregistry_Linux_x86_64.tar.gz" |
    tar -xzf - -C "$HOME/.local/bin" crane
  chmod +x "$HOME/.local/bin/crane"
else
  echo "crane is already installed."
fi

# Install Go
if ! command -v go >/dev/null 2>&1; then
  echo "Installing Go..."
  GO_VERSION="1.21.5"
  wget -O go.tar.gz "https://golang.org/dl/go${GO_VERSION}.linux-amd64.tar.gz"
  sudo rm -rf /usr/local/go
  sudo tar -C /usr/local -xzf go.tar.gz
  rm go.tar.gz
  echo 'export PATH=$PATH:/usr/local/go/bin' >>"$HOME/.bashrc"
  export PATH=$PATH:/usr/local/go/bin
else
  echo "Go is already installed."
fi

# Glow, markdown viewer
sudo snap install glow

# Install fzf
git clone --depth 1 https://github.com/junegunn/fzf.git ~/.fzf
~/.fzf/install --all

# Switch to multi-user target and back to graphical target
sudo systemctl isolate multi-user.target
sudo systemctl isolate graphical.target

# Enable dcvserver service
sudo systemctl enable dcvserver

# File syncing
OCAML_VERSION=5.2.0 ./install_unison.sh

# Install UV
curl -LsSf https://astral.sh/uv/install.sh | sh

# Add UV to PATH for current session
source "$HOME/.local/bin/env"

# Install DVC
uv tool install "dvc[s3]"

# Install NVM and language servers
mkdir -p ~/.nvm
curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.1/install.sh | bash
. "$HOME/.nvm/nvm.sh" && nvm install --lts

sudo snap install emacs --beta --classic
~/.emacs.d/install_lsp_servers.sh

# Shortcuts
mkdir -p ~/.config/gtk-3.0
echo "file://$HOME/Desktop" >>~/.config/gtk-3.0/bookmarks
echo "file:///data Data drive" >>~/.config/gtk-3.0/bookmarks

echo "Installation and configuration completed."
