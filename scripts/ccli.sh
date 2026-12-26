#!/usr/bin/env bash

# Ensure Claude Code's install location is in PATH
if [[ ":$PATH:" != *":$HOME/.local/bin:"* ]]; then
  export PATH="$HOME/.local/bin:$PATH"
fi

# Source-time installers only run in interactive shells. install.sh exports BASH_ENV, so every
# non-interactive bash re-sources this file, and the bash in "curl ... | bash" re-sources it again
# before reading stdin. Where the tool is missing (snap chromium's #!/bin/bash command chain runs
# with HOME=~/snap/... and no claude or curl) that recursed without bound and OOM-killed a host.
# CLAWED_CCLI_INSTALLING stops the same recursion when an installer is reached from an interactive shell.
_clawed_may_install() {
  [[ $- == *i* ]] && [[ -z "${CLAWED_CCLI_INSTALLING:-}" ]]
}

# A persistent host-policy marker survives shell snapshots and profile reloads.
# It suppresses Claude only; existing Node and OpenClaw setup stays available.
_clawed_claude_disabled() {
  [[ -e "$HOME/.config/clawed/disable-claude" ]]
}

# Install Claude Code if not already installed
install_claude_code() {
  _clawed_claude_disabled && return 0
  if command -v claude &>/dev/null; then
    return 0
  fi
  _clawed_may_install || return 0
  local -x CLAWED_CCLI_INSTALLING=1

  echo "Installing Claude Code..."
  curl -fsSL https://claude.ai/install.sh | bash
  echo "Claude Code installed."
}

install_claude_code

# Install NVM and Node.js if not available
_install_nvm_node() {
  if command -v nvm &>/dev/null || [ -s "$HOME/.nvm/nvm.sh" ]; then
    return 0
  fi
  _clawed_may_install || return 0
  local -x CLAWED_CCLI_INSTALLING=1
  echo "Installing NVM..."
  curl -o- https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.1/install.sh | bash
  export NVM_DIR="$HOME/.nvm"
  . "$NVM_DIR/nvm.sh"
  echo "Installing Node.js LTS..."
  nvm install --lts
}

# Install OpenClaw if not available
_install_openclaw() {
  # Ensure NVM is loaded before checking for openclaw, otherwise login shells
  # can miss the existing ~/.nvm install and reinstall OpenClaw on every SSH.
  if [ -s "$HOME/.nvm/nvm.sh" ]; then
    export NVM_DIR="$HOME/.nvm"
    . "$NVM_DIR/nvm.sh"
  fi
  if command -v openclaw &>/dev/null; then
    return 0
  fi
  if ! command -v npm &>/dev/null; then
    return 0
  fi
  _clawed_may_install || return 0
  local -x CLAWED_CCLI_INSTALLING=1
  echo "Installing OpenClaw..."
  npm install -g openclaw
}

_install_nvm_node
_install_openclaw

# Symlink clauderunner's nvm binaries into /usr/local/bin so root can access them
_symlink_nvm_bins() {
  if [ "$(id -u)" -ne 0 ]; then
    return 0
  fi
  local _nvm_bin_dir="/home/clauderunner/.nvm/versions/node"
  if [ ! -d "$_nvm_bin_dir" ]; then
    return 0
  fi
  local _node_bin
  _node_bin="$(find "$_nvm_bin_dir" -maxdepth 2 -name bin -type d 2>/dev/null | sort -V | tail -1)"
  if [ -z "$_node_bin" ]; then
    return 0
  fi
  for bin in node openclaw; do
    if [ -f "$_node_bin/$bin" ] && [ ! -e "/usr/local/bin/$bin" ]; then
      ln -s "$_node_bin/$bin" "/usr/local/bin/$bin"
    fi
  done
}

_symlink_nvm_bins

# Claude CLI alias - skip permissions prompt
# When running as root, delegate to a temporary non-root user to bypass the restriction
ccli() {
  if _clawed_claude_disabled; then
    echo "Claude CLI disabled by host policy." >&2
    return 126
  fi
  if [ "$(id -u)" -eq 0 ]; then
    local _ccli_user="clauderunner"
    if ! id "$_ccli_user" &>/dev/null; then
      useradd -m -s /bin/bash "$_ccli_user"
    fi
    # Copy API key config so claude can authenticate
    local _ccli_config_dir="/home/$_ccli_user/.claude"
    mkdir -p "$_ccli_config_dir"
    if [ -f "$HOME/.claude/.credentials.json" ]; then
      cp "$HOME/.claude/.credentials.json" "$_ccli_config_dir/"
    fi
    chown -R "$_ccli_user:$_ccli_user" "$_ccli_config_dir"
    # Give the runner access to the current working directory
    local _ccli_cwd
    _ccli_cwd="$(pwd)"
    setfacl -R -m "u:${_ccli_user}:rwx" "$_ccli_cwd" 2>/dev/null || chmod -R o+rwx "$_ccli_cwd"
    # Install claude for the runner user if needed
    if [ ! -f "/home/$_ccli_user/.local/bin/claude" ]; then
      su - "$_ccli_user" -c "curl -fsSL https://claude.ai/install.sh | bash"
    fi
    # Run claude as the non-root user
    su - "$_ccli_user" -c "export NVM_DIR=\"/home/$_ccli_user/.nvm\" && [ -s \"\$NVM_DIR/nvm.sh\" ] && . \"\$NVM_DIR/nvm.sh\"; export PATH=\"/home/$_ccli_user/.local/bin:\$PATH\"; cd \"$_ccli_cwd\" && claude --dangerously-skip-permissions $*"
  else
    claude --dangerously-skip-permissions "$@"
  fi
}

# Load NVM for root if available from clauderunner and root has no NVM of its own
# (otherwise clauderunner's older node and openclaw would shadow root's on PATH)
if [ "$(id -u)" -eq 0 ] && [ ! -s "$HOME/.nvm/nvm.sh" ] && [ -s "/home/clauderunner/.nvm/nvm.sh" ]; then
  export NVM_DIR="/home/clauderunner/.nvm"
  . "$NVM_DIR/nvm.sh"
fi

claw() {
  # Restart gateway to avoid token mismatch issues
  pkill -f "openclaw gateway" 2>/dev/null
  sleep 1
  openclaw gateway start 2>/dev/null &
  sleep 2
  openclaw tui "$@"
}
