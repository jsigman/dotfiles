#!/bin/bash
set -ex

# Prevent interactive prompts during installation
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a

# coder dotfiles -y https://github.com/jsigman/dotfiles.git

# Tools installed below land in these directories; having them on PATH up front
# lets the "already installed?" checks work on re-runs.
export PATH="$HOME/.local/bin:$HOME/.cargo/bin:/usr/local/go/bin:$PATH"

# Optional steps run in a subshell with their own `set -e`/pipefail, so a failure
# inside one step aborts only that step. Failures are collected and reported at the end.
# Core steps (clone, linking dotfiles, base apt packages) stay outside `optional`
# so that a failure there still stops the script.
#
# Each step's full output is saved to $LOG_DIR/<step>.log (overwritten every run) and a
# summary of every step is printed at the end. To re-run only some steps:
#   ONLY="dvc fzf" bash ~/dotfiles/install.sh
LOG_DIR="$HOME/.cache/dotfiles-install"
mkdir -p "$LOG_DIR"
FAILED_STEPS=()
OK_STEPS=()
SKIPPED_STEPS=()
optional() {
  local name="$1"
  shift
  if [ -n "${ONLY:-}" ] && [[ " $ONLY " != *" $name "* ]]; then
    SKIPPED_STEPS+=("$name")
    return 0
  fi
  echo "=== $name ==="
  local status
  (
    set -e -o pipefail
    "$@"
  ) 2>&1 | tee "$LOG_DIR/$name.log"
  status=${PIPESTATUS[0]}
  if [ "$status" -eq 0 ]; then
    echo "=== $name: ok ==="
    OK_STEPS+=("$name")
  else
    echo "=== $name: FAILED (continuing) ==="
    FAILED_STEPS+=("$name")
  fi
}

print_summary() {
  { set +x; } 2>/dev/null
  echo
  echo "=============== INSTALL SUMMARY ==============="
  echo "OK      (${#OK_STEPS[@]}): ${OK_STEPS[*]:-none}"
  if [ "${#SKIPPED_STEPS[@]}" -gt 0 ]; then
    echo "SKIPPED (${#SKIPPED_STEPS[@]}, not in ONLY): ${SKIPPED_STEPS[*]}"
  fi
  if [ "${#FAILED_STEPS[@]}" -eq 0 ]; then
    echo "FAILED  (0): none"
  else
    echo "FAILED  (${#FAILED_STEPS[@]}): ${FAILED_STEPS[*]}"
    local step
    for step in "${FAILED_STEPS[@]}"; do
      echo
      echo "--- $step: last lines of $LOG_DIR/$step.log ---"
      tail -n 5 "$LOG_DIR/$step.log"
    done
    echo
    echo "Full logs: $LOG_DIR/<step>.log"
    echo "Re-run just the failed steps (safe to repeat):"
    echo "  ONLY=\"${FAILED_STEPS[*]}\" bash ~/dotfiles/install.sh"
  fi
  echo "================================================"
}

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

# --- Core steps: failures here stop the script ---

# Clone the dotfiles repo with submodules, or refresh an existing clone
if [ -d "$CLONE_DIR/.git" ]; then
  echo "Dotfiles repo already cloned at $CLONE_DIR; updating."
  git -C "$CLONE_DIR" pull --ff-only || echo "Warning: could not fast-forward $CLONE_DIR; using it as-is."
  git -C "$CLONE_DIR" submodule update --init --recursive
else
  git clone --recurse-submodules "$REPO_URL" "$CLONE_DIR"
fi

# Make a backup directory for existing dotfiles
mkdir -p "$BACKUP_DIR"

# Navigate to the clone directory and run the install script
cd "$CLONE_DIR"
python3 install.py

# Install necessary packages
sudo apt update
sudo apt install -y \
  pandoc direnv tmux texlive-latex-base fd-find build-essential sqlite3 libvterm-dev bat

# --- Optional steps: failures are reported at the end ---

install_starship() {
  command -v starship >/dev/null 2>&1 && return 0
  mkdir -p "$HOME/.local/bin"
  curl -sS https://starship.rs/install.sh | sh -s -- -y --bin-dir "$HOME/.local/bin"
}
optional "starship" install_starship

# Detect whether an NVIDIA GPU is physically attached (PCI vendor ID 0x10de)
has_nvidia_gpu() {
  if command -v lspci &>/dev/null; then
    lspci -n | grep -qi ' 10de:' && return 0
  fi
  grep -qsi '^0x10de' /sys/bus/pci/devices/*/vendor
}

install_nvidia() {
  NVIDIA_DRIVER_VERSION="nvidia-driver-560"
  if ! command -v nvidia-smi &>/dev/null; then
    echo "Installing NVIDIA drivers..."
    sudo apt update
    sudo apt install -y "$NVIDIA_DRIVER_VERSION"
    echo "Installed $NVIDIA_DRIVER_VERSION"
  else
    echo "NVIDIA drivers are already installed. Skipping installation."
  fi

  # Configure Nvidia for display
  sudo nvidia-xconfig --preserve-busid --enable-all-gpus
}

if has_nvidia_gpu; then
  optional "nvidia" install_nvidia
else
  echo "No NVIDIA GPU detected. Skipping NVIDIA driver install and configuration."
fi

# Install yq (mikefarah, latest). The apt/PPA version is too old for the monorepo's
# .gitlab/discover-services-v2.sh. Installed to /usr/bin because /usr/bin precedes
# ~/.local/bin and /usr/local/bin on PATH.
install_yq() {
  if yq --version 2>/dev/null | grep -q mikefarah; then
    echo "yq (mikefarah) is already installed."
    return 0
  fi
  sudo curl -fsSL "https://github.com/mikefarah/yq/releases/latest/download/yq_linux_amd64" -o /usr/bin/yq
  sudo chmod +x /usr/bin/yq
}
optional "yq" install_yq

install_docker_compose() {
  command -v docker-compose >/dev/null 2>&1 && return 0
  echo "Installing docker-compose"
  sudo curl -fL "https://github.com/docker/compose/releases/download/1.24.1/docker-compose-$(uname -s)-$(uname -m)" -o /usr/local/bin/docker-compose
  sudo chmod +x /usr/local/bin/docker-compose
}
optional "docker-compose" install_docker_compose

install_rust() {
  if command -v rustup >/dev/null 2>&1; then
    rustup update
  else
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
  fi
}
optional "rust" install_rust

install_claude() {
  curl -fsSL https://claude.ai/install.sh | bash
}
optional "claude" install_claude

# Install hunk (diff review)
install_hunk() {
  curl -fsSL https://hunk.dev/install.sh | sh
}
optional "hunk" install_hunk

# Install herdr (terminal multiplexer for coding agents)
install_herdr() {
  curl -fsSL https://herdr.dev/install.sh | sh
}
optional "herdr" install_herdr

# Install pup (Datadog CLI for AI agents)
install_pup() {
  if command -v pup >/dev/null 2>&1; then
    echo "pup is already installed."
    return 0
  fi
  echo "Installing pup..."
  local url
  if command -v jq >/dev/null 2>&1; then
    url=$(curl -s https://api.github.com/repos/DataDog/pup/releases/latest | jq -r '.assets[] | select(.name | contains("Linux_x86_64.tar.gz") and (contains(".sbom") | not)) | .browser_download_url')
  else
    # Fallback without jq
    url=$(curl -s https://api.github.com/repos/DataDog/pup/releases/latest | grep -o '"browser_download_url": "[^"]*Linux_x86_64\.tar\.gz"' | grep -v sbom | head -1 | cut -d '"' -f 4)
  fi
  if [ -z "$url" ]; then
    echo "Could not fetch pup latest release URL (GitHub API rate limit?)"
    return 1
  fi
  mkdir -p "$HOME/.local/bin"
  curl -fL -o /tmp/pup.tar.gz "$url"
  tar -xzf /tmp/pup.tar.gz -C "$HOME/.local/bin"
  chmod +x "$HOME/.local/bin/pup"
  rm -f /tmp/pup.tar.gz
  echo "pup installed successfully"
}
optional "pup" install_pup

# Install crane (container registry CLI, used by appeals `make start`)
install_crane() {
  if command -v crane >/dev/null 2>&1; then
    echo "crane is already installed."
    return 0
  fi
  echo "Installing crane..."
  mkdir -p "$HOME/.local/bin"
  curl -fsSL "https://github.com/google/go-containerregistry/releases/latest/download/go-containerregistry_Linux_x86_64.tar.gz" |
    tar -xzf - -C "$HOME/.local/bin" crane
  chmod +x "$HOME/.local/bin/crane"
}
optional "crane" install_crane

install_go() {
  if command -v go >/dev/null 2>&1; then
    echo "Go is already installed."
    return 0
  fi
  echo "Installing Go..."
  local go_version="1.21.5"
  local tarball="/tmp/go.tar.gz"
  wget -O "$tarball" "https://golang.org/dl/go${go_version}.linux-amd64.tar.gz"
  sudo rm -rf /usr/local/go
  sudo tar -C /usr/local -xzf "$tarball"
  rm -f "$tarball"
  grep -qsF '/usr/local/go/bin' "$HOME/.bashrc" ||
    echo 'export PATH=$PATH:/usr/local/go/bin' >>"$HOME/.bashrc"
}
optional "go" install_go

# Glow, markdown viewer
install_glow() {
  snap list glow >/dev/null 2>&1 && return 0
  sudo snap install glow
}
optional "glow" install_glow

# Install fzf
install_fzf() {
  if [ -d "$HOME/.fzf/.git" ]; then
    git -C "$HOME/.fzf" pull --ff-only || echo "Warning: could not update ~/.fzf; using existing checkout."
  else
    git clone --depth 1 https://github.com/junegunn/fzf.git "$HOME/.fzf"
  fi
  "$HOME/.fzf/install" --all
}
optional "fzf" install_fzf

# Switch to multi-user target and back to graphical target, then enable DCV.
# Only relevant on machines that have the DCV server installed.
setup_dcv() {
  if ! systemctl list-unit-files dcvserver.service 2>/dev/null | grep -q dcvserver; then
    echo "dcvserver is not installed. Skipping display restart and DCV enable."
    return 0
  fi
  sudo systemctl isolate multi-user.target
  sudo systemctl isolate graphical.target
  sudo systemctl enable dcvserver
}
optional "dcv" setup_dcv

# File syncing
install_unison_step() {
  if command -v unison >/dev/null 2>&1; then
    echo "unison is already installed."
    return 0
  fi
  OCAML_VERSION=5.2.0 "$CLONE_DIR/install_unison.sh"
}
optional "unison" install_unison_step

# Install UV, then DVC (uv is on PATH via ~/.local/bin set above)
install_uv() {
  command -v uv >/dev/null 2>&1 || curl -LsSf https://astral.sh/uv/install.sh | sh
}
optional "uv" install_uv

install_dvc() {
  command -v dvc >/dev/null 2>&1 && return 0
  uv tool install "dvc[s3]"
}
optional "dvc" install_dvc

# Install NVM and language servers (the LSP servers need node from nvm)
install_nvm_and_lsp() {
  mkdir -p ~/.nvm
  if [ ! -s "$HOME/.nvm/nvm.sh" ]; then
    curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.1/install.sh | bash
  fi
  . "$HOME/.nvm/nvm.sh"
  nvm install --lts
}
optional "nvm" install_nvm_and_lsp

install_emacs() {
  snap list emacs >/dev/null 2>&1 && return 0
  sudo snap install emacs --beta --classic
}
optional "emacs" install_emacs

install_lsp_servers() {
  . "$HOME/.nvm/nvm.sh"
  "$HOME/.emacs.d/install_lsp_servers.sh"
}
optional "lsp-servers" install_lsp_servers

# Shortcuts
add_bookmarks() {
  mkdir -p ~/.config/gtk-3.0
  local bookmarks=~/.config/gtk-3.0/bookmarks
  local line
  for line in "file://$HOME/Desktop" "file:///data Data drive"; do
    grep -qxF "$line" "$bookmarks" 2>/dev/null || echo "$line" >>"$bookmarks"
  done
}
optional "bookmarks" add_bookmarks

echo "Installation and configuration completed."
print_summary
