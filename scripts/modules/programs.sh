#!/bin/bash
set -uo pipefail

# Get the directory where this script is located, resolving symlinks
SCRIPT_PATH="$(readlink -f "${BASH_SOURCE[0]}")"
SCRIPT_DIR="$(cd "$(dirname "$SCRIPT_PATH")" && pwd)"
ARCHINSTALLER_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CONFIGS_DIR="$ARCHINSTALLER_ROOT/configs"

source "$SCRIPT_DIR/../common.sh"

# ===== Globals =====
PROGRAMS_ERRORS=()
PROGRAMS_INSTALLED=()
PROGRAMS_REMOVED=()
pacman_programs=()           # Holds base pacman packages for all modes
essential_programs=()        # Holds final list of pacman packages to install
essential_programs_server=() # Holds server-specific pacman packages
yay_programs=()              # Holds final list of AUR packages to install
flatpak_programs=()          # Holds final list of flatpak packages to install
specific_install_programs=() # DE-specific installs
specific_remove_programs=() # DE-specific removals
# YAML-loaded lists (populated by load_package_lists_from_yaml via namerefs;
# initialized here so shellcheck SC2154 knows they are assigned).
pacman_descriptions=()
essential_programs_default=(); essential_descriptions_default=()
essential_programs_minimal=(); essential_descriptions_minimal=()
essential_descriptions_server=()
yay_programs_default=(); yay_descriptions_default=()
yay_programs_minimal=(); yay_descriptions_minimal=()
kde_install_programs=(); kde_remove_programs=()
gnome_install_programs=(); gnome_remove_programs=()
cosmic_install_programs=(); cosmic_remove_programs=()

# ===== Local Helper Functions =====
# Using centralized functions from common.sh to avoid duplication

pacman_remove() {
	local pkg="${1:-}"
	if ! pacman -Q "$pkg" &>/dev/null; then
		ui_info "Pacman package already absent: $pkg"
		return 0
	fi
	if [[ -t 1 ]]; then
		printf '%b' "${THEME_WARN}Removing Pacman package:${RESET} %-30s" "$pkg"
	else
		printf 'Removing Pacman package: %-30s\n' "$pkg"
	fi
	if sudo -n pacman -Rns --noconfirm "$pkg" >>"$INSTALL_LOG" 2>&1; then
		ui_line "$THEME_SUCCESS" "  ✓ Success"
		return 0
	else
		ui_line "$THEME_ERROR" "  ✗ Failed"
		return 1
	fi
}

# ===== YAML Parsing Functions =====
# Using centralized functions from config.sh library

# ===== Load All Package Lists from YAML =====
load_package_lists_from_yaml() {
	PROGRAMS_YAML="$CONFIGS_DIR/programs.yaml"
	if [[ ! -f "$PROGRAMS_YAML" ]]; then
		log_error "Programs configuration file not found: $PROGRAMS_YAML"
		return 1
	fi

	# Using config.sh library functions for YAML parsing
	read_yaml_packages_with_desc "$PROGRAMS_YAML" ".pacman.packages" pacman_programs pacman_descriptions
	read_yaml_packages_with_desc "$PROGRAMS_YAML" ".essential.default" essential_programs_default essential_descriptions_default
	read_yaml_packages_with_desc "$PROGRAMS_YAML" ".essential.minimal" essential_programs_minimal essential_descriptions_minimal
	read_yaml_packages_with_desc "$PROGRAMS_YAML" ".essential.server" essential_programs_server essential_descriptions_server
	read_yaml_packages_with_desc "$PROGRAMS_YAML" ".aur.default" yay_programs_default yay_descriptions_default
	read_yaml_packages_with_desc "$PROGRAMS_YAML" ".aur.minimal" yay_programs_minimal yay_descriptions_minimal
	read_yaml_packages "$PROGRAMS_YAML" ".desktop_environments.kde.install" kde_install_programs
	read_yaml_packages "$PROGRAMS_YAML" ".desktop_environments.kde.remove" kde_remove_programs
	read_yaml_packages "$PROGRAMS_YAML" ".desktop_environments.gnome.install" gnome_install_programs
	read_yaml_packages "$PROGRAMS_YAML" ".desktop_environments.gnome.remove" gnome_remove_programs
	read_yaml_packages "$PROGRAMS_YAML" ".desktop_environments.cosmic.install" cosmic_install_programs
	read_yaml_packages "$PROGRAMS_YAML" ".desktop_environments.cosmic.remove" cosmic_remove_programs
}

# ===== Package List Determination =====

determine_package_lists() {
	ui_info "Determining package lists for '$INSTALL_MODE' mode..."
	essential_programs=("${pacman_programs[@]}")

	case "$INSTALL_MODE" in
	"default")
		essential_programs+=("${essential_programs_default[@]}")
		yay_programs=("${yay_programs_default[@]}")
		;;
	"minimal")
		essential_programs+=("${essential_programs_minimal[@]}")
		yay_programs=("${yay_programs_minimal[@]}")
		;;
	"server")
		# Base pacman packages apply to every mode (programs.yaml says so
		# explicitly); the server list only adds server-specific entries.
		# It previously REPLACED the base list, silently dropping every
		# shared tool in server mode.
		essential_programs=("${pacman_programs[@]}" "${essential_programs_server[@]}")
		# Dedupe: the server list repeats several base entries and pacman
		# prefers its batch arguments unique (also keeps dry-run preview clean).
		local -A _seen=()
		local _dedup=() _p
		for _p in "${essential_programs[@]}"; do
			[[ ${_seen["$_p"]:-} ]] && continue
			_seen["$_p"]=1
			_dedup+=("$_p")
		done
		essential_programs=("${_dedup[@]}")
		# No AUR or Flatpak packages for server mode by default
		;;
	*)
		log_error "Unknown installation mode: $INSTALL_MODE"
		return 1
		;;
	esac
}

# Normalize desktop into one of: kde, gnome, cosmic, "" (unknown).
# Detection order: installed packages first (works from TTY, where
# XDG_CURRENT_DESKTOP is empty), then live env var as fallback.
# Substring match (not exact) because real-world values vary — e.g. some
# session managers report compound values. Shared by handle_de_packages and
# handle_flatpak_packages so the detection rule lives in exactly one place.
detect_normalized_de() {
	local raw="${XDG_CURRENT_DESKTOP:-}"
	# Installed-package detection works even when run from a TTY.
	if command -v pacman &>/dev/null; then
		if pacman -Q plasma-desktop &>/dev/null 2>&1 || pacman -Q plasma-workspace &>/dev/null 2>&1; then
			echo "kde"; return 0
		fi
		if pacman -Q gnome-shell &>/dev/null 2>&1 || pacman -Q gnome-session &>/dev/null 2>&1; then
			echo "gnome"; return 0
		fi
		if pacman -Q cosmic-session &>/dev/null 2>&1 || pacman -Q cosmic-comp &>/dev/null 2>&1; then
			echo "cosmic"; return 0
		fi
	fi
	local lower
	lower=$(echo "$raw" | tr '[:upper:]' '[:lower:]')
	case "$lower" in
	*kde*|*plasma*) echo "kde" ;;
	*gnome*) echo "gnome" ;;
	*cosmic*) echo "cosmic" ;;
	*) echo "" ;;
	esac
}

handle_de_packages() {
	# Optional pre-detected DE (main() detects once and shares it with
	# handle_flatpak_packages, so the 6× `pacman -Q` probes below run once
	# per install instead of twice). Falls back to detecting when empty.
	local _pre_de="${1:-}"
	if [[ "$INSTALL_MODE" == "server" ]]; then
		ui_info "Server mode selected, skipping desktop environment packages."
		return
	fi

	local de
	if [[ -n "$_pre_de" ]]; then
		de="$_pre_de"
	else
		de=$(detect_normalized_de)
	fi

	case "$de" in
	kde)
		specific_install_programs=("${kde_install_programs[@]}")
		specific_remove_programs=("${kde_remove_programs[@]}")
		;;
	gnome)
		specific_install_programs=("${gnome_install_programs[@]}")
		specific_remove_programs=("${gnome_remove_programs[@]}")
		;;
	cosmic)
		specific_install_programs=("${cosmic_install_programs[@]}")
		specific_remove_programs=("${cosmic_remove_programs[@]}")
		;;
	*)
		if [[ -z "${XDG_CURRENT_DESKTOP:-}" ]]; then
			ui_info "No desktop session detected (running from a TTY?) — skipping desktop-environment-specific packages. Run this from within your DE session to pick those up."
		else
			ui_warn "No specific package list for Desktop Environment: $XDG_CURRENT_DESKTOP"
		fi
		return
		;;
	esac

	if [[ ${#specific_install_programs[@]} -gt 0 ]]; then
		ui_info "Adding DE-specific packages for $de..."
		essential_programs+=("${specific_install_programs[@]}")
	fi
}

handle_flatpak_packages() {
	# Optional pre-detected DE (see handle_de_packages).
	local _pre_de="${1:-}"
	if [[ "$INSTALL_MODE" == "server" ]]; then
		return
	fi

	local de
	if [[ -n "$_pre_de" ]]; then
		de="$_pre_de"
	else
		de=$(detect_normalized_de)
	fi
	[[ -z "$de" ]] && de="generic"

	local de_flatpaks=()
	local de_descriptions=()

	read_yaml_packages_with_desc "$PROGRAMS_YAML" ".flatpak.$de.$INSTALL_MODE" de_flatpaks de_descriptions

	if [[ ${#de_flatpaks[@]} -eq 0 && "$de" != "generic" ]]; then
		read_yaml_packages_with_desc "$PROGRAMS_YAML" ".flatpak.generic.$INSTALL_MODE" de_flatpaks de_descriptions
	fi

	if [[ ${#de_flatpaks[@]} -gt 0 ]]; then
		ui_info "Adding Flatpak packages for $de ($INSTALL_MODE)..."
		flatpak_programs+=("${de_flatpaks[@]}")
	fi
}

# ===== Server Configuration Functions =====
configure_server_applications() {
	ui_info "Configuring server applications..."

	# Configure Docker
	if command -v docker >/dev/null; then
		step "Configuring Docker"
		if sudo -n systemctl enable --now docker >>"$INSTALL_LOG" 2>&1; then
			log_success "Docker service enabled and started."
		else
			log_error "Failed to enable or start Docker service."
			PROGRAMS_ERRORS+=("Docker service setup")
		fi

		step "Adding user to the docker group"
		if sudo -n usermod -aG docker "$USER"; then
			log_success "User '$USER' added to the docker group. Please log out and back in to apply changes."
		else
			log_error "Failed to add user to the docker group."
			PROGRAMS_ERRORS+=("docker group add")
		fi
	fi

	# Interactively install Portainer
	if command -v docker >/dev/null; then
		if ui_confirm "Install Portainer for Docker management?"; then
			step "Installing Portainer"
			if sudo -n docker volume create portainer_data >>"$INSTALL_LOG" 2>&1; then
				log_success "Created Docker volume for Portainer data."
			else
				log_warning "Could not create Portainer Docker volume (it might already exist)."
			fi

			step "Pulling Portainer image and starting container"
			# Stop and remove existing container to ensure a clean start
			sudo -n docker stop portainer >>"$INSTALL_LOG" 2>&1 || true
			sudo -n docker rm portainer >>"$INSTALL_LOG" 2>&1 || true

			if sudo -n docker run -d -p 8000:8000 -p 9443:9443 --name=portainer --restart=always -v /var/run/docker.sock:/var/run/docker.sock -v portainer_data:/data portainer/portainer-ce:latest >>"$INSTALL_LOG" 2>&1; then
				log_success "Portainer container is running."
				# The installer sets deny-incoming firewall policy, so open
				# Portainer's ports or the UI is unreachable.
				# Robust: firewall may not be active yet (step 4 vs 7) - defer to system_services if needed
				if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld 2>/dev/null; then
					sudo -n firewall-cmd --add-port=8000/tcp --add-port=9443/tcp --permanent >>"$INSTALL_LOG" 2>&1 || true
					sudo -n firewall-cmd --reload >>"$INSTALL_LOG" 2>&1 || true
					log_success "Opened ports 8000,9443/tcp in firewalld for Portainer."
				elif command -v ufw >/dev/null 2>&1 && sudo -n ufw status 2>/dev/null | grep -q "Status: active"; then
					sudo -n ufw allow 8000/tcp >>"$INSTALL_LOG" 2>&1 || true
					sudo -n ufw allow 9443/tcp >>"$INSTALL_LOG" 2>&1 || true
					log_success "Opened ports 8000,9443/tcp in UFW for Portainer."
				else
					log_info "Firewall not active yet - Portainer ports 8000,9443 will be opened when firewall is configured (system_services)"
					touch /var/tmp/archinstaller_portainer_ports_pending 2>/dev/null || true
				fi
				ui_info "You can access Portainer at https://<your-server-ip>:9443"
			else
				log_error "Failed to start the Portainer container."
				PROGRAMS_ERRORS+=("Portainer container start")
			fi
		else
			ui_info "Portainer installation skipped."
		fi
	fi

	# Interactively install Watchtower
	if command -v docker >/dev/null; then
		if ui_confirm "Install Watchtower for automatic container updates?"; then
			step "Installing Watchtower"
			# Stop and remove existing container to ensure a clean start
			sudo -n docker stop watchtower >>"$INSTALL_LOG" 2>&1 || true
			sudo -n docker rm watchtower >>"$INSTALL_LOG" 2>&1 || true

			if sudo -n docker run -d --name=watchtower --restart=always -v /var/run/docker.sock:/var/run/docker.sock containrrr/watchtower >>"$INSTALL_LOG" 2>&1; then
				log_success "Watchtower container is running."
				ui_info "Watchtower will now monitor your running containers and update them automatically."
			else
				log_error "Failed to start the Watchtower container."
				PROGRAMS_ERRORS+=("Watchtower container start")
			fi
		else
			ui_info "Watchtower installation skipped."
		fi
	fi
}

# ===== Installation Functions =====

install_pacman_packages() {
	if [[ ${#essential_programs[@]} -eq 0 ]]; then
		ui_info "No pacman packages to install."
		return
	fi
	ui_info "Installing ${#essential_programs[@]} pacman packages..."

	# Dry-run: preview the packages without modifying the system
	if [ "${DRY_RUN:-false}" = true ]; then
		ui_info "Dry-run: would install these packages via Pacman:"
		printf '  %s\n' "${essential_programs[@]}"
		PROGRAMS_INSTALLED+=("${essential_programs[@]}")
		return
	fi

	# Try batch install first for speed
	ui_info "Attempting batch installation..."
	if sudo -n pacman -S --noconfirm --needed "${essential_programs[@]}" >>"$INSTALL_LOG" 2>&1; then
		ui_success "✓ Batch installation successful"
		PROGRAMS_INSTALLED+=("${essential_programs[@]}")
		return
	fi

	ui_warn "! Batch installation failed. Falling back to individual installation..."
	for pkg in "${essential_programs[@]}"; do
		if pacman_install_single "$pkg" true; then PROGRAMS_INSTALLED+=("$pkg"); else PROGRAMS_ERRORS+=("$pkg (pacman)"); fi
	done
}

install_aur_packages() {
	if [[ ${#yay_programs[@]} -eq 0 ]]; then ui_info "No AUR packages to install."; return 0; fi
	if ! command -v yay >/dev/null; then
		ui_warn "yay is not installed. Skipping AUR packages: ${yay_programs[*]}"
		for pkg in "${yay_programs[@]}"; do
			PROGRAMS_ERRORS+=("$pkg (AUR — yay missing)")
		done
		return 1
	fi
	ui_info "Installing ${#yay_programs[@]} AUR packages with yay..."

	# Dry-run: preview the AUR packages without modifying the system
	if [ "${DRY_RUN:-false}" = true ]; then
		ui_info "Dry-run: would install these AUR packages with yay:"
		printf '  %s\n' "${yay_programs[@]}"
		for pkg in "${yay_programs[@]}"; do
			PROGRAMS_INSTALLED+=("$pkg (AUR)")
		done
		return
	fi

	# Try batch install first
	ui_info "Attempting batch installation..."
	if yay -S --noconfirm --needed "${yay_programs[@]}" >>"$INSTALL_LOG" 2>&1; then
		ui_success "✓ Batch installation successful"
		for pkg in "${yay_programs[@]}"; do
			PROGRAMS_INSTALLED+=("$pkg (AUR)")
		done
		return
	fi

	ui_warn "! Batch installation failed. Falling back to individual installation..."
	for pkg in "${yay_programs[@]}"; do
		if yay_install_single "$pkg" true; then PROGRAMS_INSTALLED+=("$pkg (AUR)"); else PROGRAMS_ERRORS+=("$pkg (AUR)"); fi
	done
}

install_flatpak_packages() {
	if [[ ${#flatpak_programs[@]} -eq 0 ]]; then ui_info "No Flatpak applications to install."; return 0; fi
	if ! command -v flatpak >/dev/null; then
		ui_warn "flatpak is not installed. Skipping Flatpak packages: ${flatpak_programs[*]}"
		for pkg in "${flatpak_programs[@]}"; do
			PROGRAMS_ERRORS+=("$pkg (Flatpak — flatpak missing)")
		done
		return 1
	fi
	# Flathub remote is added once in system_preparation.sh — no need to check here

	if flatpak_install_batch "${flatpak_programs[@]}"; then
		for pkg in "${flatpak_programs[@]}"; do
			PROGRAMS_INSTALLED+=("$pkg (Flatpak)")
		done
		return 0
	else
		PROGRAMS_ERRORS+=("flatpak batch (see log for per-app results)")
		return 1
	fi
}

remove_pacman_packages() {
	if [[ ${#specific_remove_programs[@]} -eq 0 ]]; then return; fi
	ui_info "Removing ${#specific_remove_programs[@]} conflicting/unnecessary packages..."
	for pkg in "${specific_remove_programs[@]}"; do
		if pacman_remove "$pkg"; then PROGRAMS_REMOVED+=("$pkg"); else PROGRAMS_ERRORS+=("$pkg (removal)"); fi
	done
}

configure_fastfetch() {
	if ! command -v fastfetch >/dev/null; then
		log_warning "fastfetch not installed, skipping config setup."
		return
	fi

	step "Configuring fastfetch"

	# Generate default config first so the directory exists
	if [ ! -d "$HOME/.config/fastfetch" ]; then
		bash -c 'fastfetch --gen-config' >>"$INSTALL_LOG" 2>&1 || true
	fi

	local src_ff="$CONFIGS_DIR/config.jsonc"
	local dst_ff="$HOME/.config/fastfetch/config.jsonc"

	if [ -f "$src_ff" ]; then
		mkdir -p "$HOME/.config/fastfetch"
		if cp "$src_ff" "$dst_ff"; then
			log_success "fastfetch config copied to $dst_ff"
		else
			log_error "Failed to copy fastfetch config" "cp exit code: $?"
			PROGRAMS_ERRORS+=("fastfetch config")
		fi
	else
		log_warning "Source config.jsonc not found at $src_ff"
	fi
}

# ===== Main Execution =====
main() {
	load_package_lists_from_yaml || return 1
	determine_package_lists || return 1
	# Detect the DE once and share it: each detection probes installed
	# packages, so sharing halves that cost.
	local _de
	_de=$(detect_normalized_de)
	handle_de_packages "$_de"
	handle_flatpak_packages "$_de"
	remove_pacman_packages
	# Flatpak shares no lock with pacman/yay, so on machines with >=4GB RAM
	# it runs in parallel with the pacman+AUR installs instead of waiting
	# behind them. Below that, triple contention (disk/network/memory)
	# thrashes and risks OOM kills — those systems install sequentially.
	# The background job can't touch parent arrays — its exit code travels
	# via a file and counts are merged after a bounded wait (a dead mirror
	# must fail the step, not hang the installer forever). All output stays
	# in the install log.
	local _flatpak_rc_file="" _flatpak_pid="" _flatpak_bg=false
	if command -v flatpak &>/dev/null && [[ ${#flatpak_programs[@]} -gt 0 ]]; then
		if flatpak_parallel_ok; then
			_flatpak_rc_file=$(mktemp /tmp/archinstaller_flatpak.XXXXXX)
			( flatpak_install_batch "${flatpak_programs[@]}" >>"$INSTALL_LOG" 2>&1; echo "$?" > "$_flatpak_rc_file" ) &
			_flatpak_pid=$!
			_flatpak_bg=true
		else
			ui_info "Low-memory system (<4GB RAM) — Flatpak installs sequentially after pacman/AUR to avoid overload"
		fi
	fi
	install_pacman_packages
	install_aur_packages
	if [[ "$_flatpak_bg" == true ]]; then
		local _flatpak_rc=1
		if wait_with_timeout "$_flatpak_pid" "${FLATPAK_TIMEOUT_S:-7200}"; then
			_flatpak_rc=$(cat "$_flatpak_rc_file" 2>/dev/null || echo 1)
		else
			log_warning "Flatpak background install timed out after ${FLATPAK_TIMEOUT_S:-7200}s — continuing without it (it keeps running in the background; see $INSTALL_LOG)"
		fi
		rm -f "$_flatpak_rc_file"
		if [[ "$_flatpak_rc" -eq 0 ]]; then
			PROGRAMS_INSTALLED+=("${flatpak_programs[@]}")
		else
			PROGRAMS_ERRORS+=("flatpak batch (see log for per-app results)")
		fi
	else
		install_flatpak_packages
	fi
	configure_fastfetch

	if [[ "$INSTALL_MODE" == "server" ]]; then
		configure_server_applications
	fi

	# Final summary — individual pacman_install_single/yay_install_single
	# failures already print a "✗ Failed" line as they happen, but that's
	# easy to miss scrolling back through a long install. Surface a clear
	# roll-up here so a partial failure is never silently invisible.
	echo ""
	if [[ ${#PROGRAMS_ERRORS[@]} -gt 0 ]]; then
		ui_warn "Programs Installation completed with ${#PROGRAMS_ERRORS[@]} failure(s): ${PROGRAMS_ERRORS[*]}"
		ui_info "Everything else installed successfully (${#PROGRAMS_INSTALLED[@]} package(s)). Check $INSTALL_LOG for details on the failure(s) above, or install them manually afterward."
		return 1
	else
		ui_success "Programs Installation complete — ${#PROGRAMS_INSTALLED[@]} package(s) installed, ${#PROGRAMS_REMOVED[@]} removed, 0 failures."
		return 0
	fi
}

if [[ "${DRY_RUN:-false}" == true ]]; then
  ui_info "Dry-run: this installation module would run here."
  exit 0
fi
main
