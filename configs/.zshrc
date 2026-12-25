# =============================================================================
# ZSH Configuration
# =============================================================================

# Path to your oh-my-zsh installation
export ZSH="$HOME/.oh-my-zsh"

# Add local bin to PATH if it exists
[ -d "$HOME/.local/bin" ] && export PATH="$HOME/.local/bin:$PATH"

# Themes
ZSH_THEME="agnoster"
DEFAULT_USER=$USER

# Oh-My-ZSH updates: keep shell startup offline/fast; run `omz update` manually.
zstyle ':omz:update' mode disabled
# Plugins
# git: Git integration with aliases and prompt info
# fzf: Fuzzy finder for commands (Ctrl+R), files (Ctrl+T), and directories (Alt+C)
plugins=(git fzf)

source $ZSH/oh-my-zsh.sh

# Manually source additional plugins
source /usr/share/zsh/plugins/zsh-autosuggestions/zsh-autosuggestions.zsh
source /usr/share/zsh/plugins/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh

# =============================================================================
# FZF Configuration - Compact list with colors
# =============================================================================

# Set FZF default options to inherit terminal colors
export FZF_DEFAULT_OPTS="
  --height 40%
  --layout=reverse
  --border
  --inline-info
  --color=fg:-1,bg:-1,hl:blue:bold
  --color=fg+:white,bg+:bright-black,hl+:blue:bold
  --color=info:magenta,prompt:blue,pointer:blue
  --color=marker:green,spinner:yellow,header:blue
  --color=border:bright-black
"

# FZF file search (Ctrl+T)
export FZF_CTRL_T_OPTS="
  --preview 'bat --color=always --style=numbers --line-range=:500 {}'
  --preview-window=right:50%:wrap
"

# FZF directory search (Alt+C)
export FZF_ALT_C_OPTS="
  --preview 'eza --tree --color=always --icons {} | head -200'
"

# FZF command history (Ctrl+R)
export FZF_CTRL_R_OPTS="
  --preview 'echo {}'
  --preview-window=down:3:wrap
"

# =============================================================================
# Aliases
# =============================================================================

# -----------------------------------------------------------------------------
# System Maintenance
# -----------------------------------------------------------------------------

# Clean System (Arch Linux + KDE Desktop)
clean() {
  echo "🧹 Starting Arch Linux Deep Clean..."

  echo "→ Pruning pacman cache (keeping 3 versions)..."
  sudo paccache -rk3 --quiet
  sudo paccache -ruk0 --quiet

  echo "→ Cleaning AUR/yay cache..."
  # Double --noconfirm skips interactive repo removal prompts
  yay -Sc --noconfirm --noconfirm >/dev/null 2>&1

  echo "→ Removing unused Flatpaks..."
  if command -v flatpak >/dev/null 2>&1; then
    flatpak uninstall --unused -y >/dev/null 2>&1
  fi

  echo "→ Removing orphaned pacman packages..."
  local orphans=($(pacman -Qtdq 2>/dev/null))
  if (( ${#orphans[@]} > 0 )); then
    sudo pacman -Rns "${orphans[@]}" --noconfirm
  else
    echo "  No orphaned packages found."
  fi

  echo "→ Vacuuming systemd journal (keep 3 days)..."
  sudo journalctl --vacuum-time=3d --quiet

  echo "→ Clearing KDE & browser caches..."
  # (N) sets NULL_GLOB so empty matches pass without Zsh errors/prompts
  rm -rf ~/.cache/thumbnails/*(N) 2>/dev/null
  rm -rf ~/.cache/kioexec/krun/*(N) 2>/dev/null

  # Firefox cache cleanup (if installed)
  if [[ -d ~/.cache/mozilla/firefox ]]; then
    find ~/.cache/mozilla/firefox -name "cache2" -type d -exec rm -rf {} + 2>/dev/null
  fi

  echo "✅ System clean complete!"
}

alias sync='sudo pacman -Syy'                                                                           # Sync package databases
alias update='yay -Syyu && sudo flatpak update'                                                         # Update all packages (Pacman, AUR, Flatpak)
alias mirror='sudo rate-mirrors --allow-root --save /etc/pacman.d/mirrorlist arch && sudo pacman -Syy'  # Update mirror list
alias jctl='journalctl -p 3 -xb'                                                                        # Show boot errors

# -----------------------------------------------------------------------------
# System Power
# -----------------------------------------------------------------------------
alias sr='echo "Rebooting the system...\n" && sudo reboot'                          # Reboot system
alias ss='echo "Shutting down the system...\n" && sudo poweroff'                    # Shutdown system
alias bios='systemctl reboot --firmware-setup'                                      # Reboot to UEFI
alias windows='sudo bootctl set-oneshot windows.conf && systemctl reboot'           # Reboot to Windows
alias suspend='systemctl suspend'                                                   # Suspend system
alias hibernate='systemctl hibernate'                                               # Hibernate system

# -----------------------------------------------------------------------------
# File Listing (eza replaces ls)
# -----------------------------------------------------------------------------
alias ls='eza -al --color=always --group-directories-first --icons'               # Detailed listing with icons
alias la='eza -a --color=always --group-directories-first --icons'                # All files with icons
alias ll='eza -l --color=always --group-directories-first --icons'                # Long format
alias lt='eza -aT --color=always --group-directories-first --icons'               # Tree listing
alias l.="eza -a | grep -e '^\.'"                                                 # Show only dotfiles
alias lh='eza -ahl --color=always --group-directories-first --icons'              # Human-readable sizes

# -----------------------------------------------------------------------------
# Navigation
# -----------------------------------------------------------------------------
alias ..='cd ..'                                                                   # Go up one directory
alias ...='cd ../..'                                                               # Go up two directories
alias ....='cd ../../..'                                                           # Go up three directories
alias .....='cd ../../../..'                                                       # Go up four directories
alias -- -='cd -'                                                                  # Go to previous directory
alias home='cd ~'                                                                  # Go to home directory
alias docs='cd ~/Documents'                                                        # Go to Documents
alias down='cd ~/Downloads'                                                        # Go to Downloads

# -----------------------------------------------------------------------------
# Networking
# -----------------------------------------------------------------------------
alias ip='ip addr'                                                                 # Show IP addresses
alias ipa='ip -c -br addr'                                                         # Brief colored IP info
alias myip='curl -s ifconfig.me'                                                   # Show public IP
alias localip='hostname -I'                                                        # Show local IP
alias ports='netstat -tulanp'                                                      # Show all open ports
alias listenports='sudo lsof -i -P -n | grep LISTEN'                               # Show listening ports
alias scanports='nmap -p 1-1000'                                                   # Scan ports 1-1000
alias ping='ping -c 5'                                                             # Ping with 5 packets
alias fastping='ping -c 100 -s.2'                                                  # Fast ping test
alias wget='wget -c'                                                               # Resume wget downloads by default

# -----------------------------------------------------------------------------
# System Monitoring
# -----------------------------------------------------------------------------
alias top='btop'                                                                   # Use btop instead of top
alias htop='btop'                                                                  # Use btop instead of htop
alias hw='hwinfo --short'                                                          # Hardware info summary
alias cpu='lscpu'                                                                  # CPU information
alias gpu='lspci | grep -i vga'                                                    # GPU information
alias mem='free -mt'                                                               # Memory usage
alias gove='cat /sys/devices/system/cpu/cpu*/cpufreq/scaling_governor'             # CPU Governor
alias cpustat='cpupower frequency-info | grep -E "governor|current policy"'        # CPU Power Stats
alias psf='ps auxf'                                                                # Process tree
alias psg='ps aux | grep -v grep | grep -i -e VSZ -e'                              # Search processes
alias big='expac -H M "%m\t%n" | sort -h | nl'                                     # Largest installed packages
alias topcpu='ps auxf | sort -nr -k 3 | head -10'                                  # Top 10 CPU processes
alias topmem='ps auxf | sort -nr -k 4 | head -10'                                  # Top 10 memory processes

# -----------------------------------------------------------------------------
# Disk Usage
# -----------------------------------------------------------------------------
alias df='df -h'                                                                   # Human-readable disk usage
alias du='du -h'                                                                   # Human-readable directory size
alias duh='du -h --max-depth=1 | sort -h'                                          # Directory sizes sorted
alias duf='duf'                                                                    # Modern disk usage tool (if installed)

# -----------------------------------------------------------------------------
# Archive Operations
# -----------------------------------------------------------------------------
alias mktar='tar -acf'                                                             # Create tar archive
alias untar='tar -xvf'                                                             # Extract tar archive
alias mkzip='zip -r'                                                               # Create zip archive
alias lstar='tar -tvf'                                                             # List tar contents
alias lszip='unzip -l'                                                             # List zip contents

# -----------------------------------------------------------------------------
# File Operations
# -----------------------------------------------------------------------------
alias cp='cp -iv'                                                                  # Interactive and verbose copy
alias mv='mv -iv'                                                                  # Interactive and verbose move
alias rm='rm -Iv --preserve-root'                                                  # Interactive delete (ask for 3+ files)
alias mkdir='mkdir -pv'                                                            # Create parent directories as needed
alias grep='grep --color=auto'                                                     # Colored grep output
alias diff='diff --color=auto'                                                     # Colored diff output
alias fgrep='fgrep --color=auto'                                                   # Colored fgrep
alias egrep='egrep --color=auto'                                                   # Colored egrep

# -----------------------------------------------------------------------------
# Configuration & Editing
# -----------------------------------------------------------------------------
alias zshconfig='nano ~/.zshrc'                                                      # Edit zsh config
alias zshreload='source ~/.zshrc'                                                    # Reload zsh config
alias aliases='cat ~/.zshrc | grep "^alias" | sed "s/alias //" | column -t -s="# "'  # List all aliases

# -----------------------------------------------------------------------------
# SSH Connections
# -----------------------------------------------------------------------------

# -----------------------------------------------------------------------------
# Package Management
# -----------------------------------------------------------------------------
alias unlock='sudo rm /var/lib/pacman/db.lck'                                     # Remove pacman lock
alias rip='expac --timefmt="%d-%m-%Y %T" "%l\t%n %v" | sort | tail -200 | nl'     # Recently installed packages
alias orphans='sudo pacman -Rns $(pacman -Qtdq) 2>/dev/null'                      # Remove orphaned packages

# -----------------------------------------------------------------------------
# Utilities
# -----------------------------------------------------------------------------
alias weather='curl wttr.in'                                                       # Show weather
alias matrix='cmatrix'                                                             # Matrix effect
alias ports-used='netstat -tulanp | grep ESTABLISHED'                              # Show active connections

# =============================================================================
# Tool Initialization
# =============================================================================

# Zoxide - Smart cd replacement (use 'z dirname' to jump to frequently used directories)
eval "$(zoxide init zsh)"
alias cd='z'  # Replace cd with zoxide for smart directory jumping

# Starship - Modern prompt with git integration
eval "$(starship init zsh)"

# Fastfetch - Display system information on interactive shell start
if [[ $- == *i* ]] && command -v fastfetch >/dev/null 2>&1; then
  fastfetch
fi

# =============================================================================
# Additional Functions
# =============================================================================

# Extract any archive type
extract() {
  if [ -f "$1" ]; then
    case "$1" in
      *.tar.bz2)   tar xjf "$1"     ;;
      *.tar.gz)    tar xzf "$1"     ;;
      *.bz2)       bunzip2 "$1"     ;;
      *.rar)       unrar x "$1"     ;;
      *.gz)        gunzip "$1"      ;;
      *.tar)       tar xf "$1"      ;;
      *.tbz2)      tar xjf "$1"     ;;
      *.tgz)       tar xzf "$1"     ;;
      *.zip)       unzip "$1"       ;;
      *.Z)         uncompress "$1"  ;;
      *.7z)        7z x "$1"        ;;
      *)           echo "'$1' cannot be extracted via extract()" ;;
    esac
  else
    echo "'$1' is not a valid file"
  fi
}

# Create directory and cd into it
mkcd() {
  mkdir -p "$1" && cd "$1"
}

# Find and kill process by name
killp() {
  ps aux | grep -i "$1" | grep -v grep | awk '{print $2}' | xargs sudo kill -9
}

# =============================================================================
# End of Configuration
# =============================================================================
