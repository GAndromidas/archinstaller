#!/bin/bash
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIGS_DIR="$SCRIPT_DIR/../../configs"
source "$SCRIPT_DIR/../common.sh"

setup_shell() {
  step "Setting up ZSH shell environment"
  local shell_failed=false

  # Ensure $HOME exists (should always be true, but guard against weird subshell envs)
  if [ ! -d "$HOME" ]; then
    log_error "\$HOME directory does not exist: $HOME"
    return 1
  fi

  # Copy Starship prompt configuration
  local src_starship="$CONFIGS_DIR/starship.toml"
  local dst_starship="$HOME/.config/starship.toml"

  if [ -f "$src_starship" ]; then
    if ! mkdir -p "$HOME/.config"; then
      log_error "Failed to create $HOME/.config"
      shell_failed=true
    fi
    if [ -f "$dst_starship" ]; then
      local bak="$dst_starship.backup.$(date +%Y%m%d_%H%M%S)"
      log_info "Backing up existing starship config to $bak"
      cp -a "$dst_starship" "$bak" || log_warning "Failed to back up $dst_starship"
    fi
    log_info "Copying starship.toml: $src_starship -> $dst_starship"
    if cp "$src_starship" "$dst_starship"; then
      log_success "Starship prompt configuration copied to $dst_starship"
    else
      log_error "Failed to copy starship.toml" "cp exit code: $?"
      shell_failed=true
    fi
  else
    log_warning "Source starship.toml not found at $src_starship"
  fi

  # Install Oh-My-Zsh. Clone the repository directly instead of piping a
  # remote installer script into a shell; this is the same approach the full
  # ISO installer uses and avoids executing unverified network content.
  if [ ! -d "$HOME/.oh-my-zsh" ]; then
    log_info "Installing Oh-My-Zsh framework..."
    if ! command -v git >/dev/null 2>&1; then
      log_error "git is required to install Oh-My-Zsh"
      shell_failed=true
    elif git clone --depth 1 https://github.com/ohmyzsh/ohmyzsh.git "$HOME/.oh-my-zsh" >>"$INSTALL_LOG" 2>&1 &&
      [ -f "$HOME/.oh-my-zsh/oh-my-zsh.sh" ]; then
      log_success "Oh-My-Zsh installed successfully"
    else
      log_error "Oh-My-Zsh installation failed — see $INSTALL_LOG"
      # Remove only the incomplete checkout created by this attempt so a
      # later re-run does not mistake it for a working installation.
      rm -rf -- "$HOME/.oh-my-zsh"
      shell_failed=true
    fi
  elif [ -f "$HOME/.oh-my-zsh/oh-my-zsh.sh" ]; then
    log_info "Oh-My-Zsh already installed"
  else
    log_warning "Oh-My-Zsh directory exists but oh-my-zsh.sh is missing; leaving it untouched"
    shell_failed=true
  fi

  # Overwrite .zshrc AFTER Oh-My-Zsh so our config always wins
  local src_zshrc="$CONFIGS_DIR/.zshrc"
  local dst_zshrc="$HOME/.zshrc"

  if [ -f "$src_zshrc" ]; then
    if [ -f "$dst_zshrc" ]; then
      local bak="$dst_zshrc.backup.$(date +%Y%m%d_%H%M%S)"
      log_info "Backing up existing .zshrc to $bak"
      cp -a "$dst_zshrc" "$bak" || log_warning "Failed to back up $dst_zshrc"
    fi
    log_info "Copying .zshrc: $src_zshrc -> $dst_zshrc"
    if cp "$src_zshrc" "$dst_zshrc"; then
      log_success "ZSH configuration copied to $dst_zshrc"
    else
      log_error "Failed to copy .zshrc" "cp exit code: $?"
      shell_failed=true
    fi
  else
    log_warning "Source .zshrc not found at $src_zshrc"
  fi

  # Change default shell to ZSH
  local zsh_bin
  zsh_bin="$(command -v zsh 2>/dev/null || true)"
  if [[ "${SHELL:-}" == *zsh ]]; then
    log_info "Default shell is already ZSH"
  elif [[ -n "$zsh_bin" ]] && sudo -n chsh -s "$zsh_bin" "$USER" 2>/dev/null; then
    log_success "Default shell changed to ZSH"
  else
    log_warning "Failed to change default shell. You may need to do this manually."
    shell_failed=true
  fi

  if [[ "$shell_failed" == true ]]; then
    return 1
  fi
  return 0
}

# Main execution
if [[ "${DRY_RUN:-false}" == true ]]; then
  ui_info "Dry-run: this installation module would run here."
  exit 0
fi
setup_shell
