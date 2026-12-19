# shellcheck shell=bash
# Layer installer module: cli_tools

install_starship() {
    log "Setting up Starship prompt..."

    local shell_rc
    local shell_name
    shell_rc="$(get_shell_rc)"
    shell_name="$(get_shell_name)"

    # Install starship binary
    if ! is_installed "starship"; then
        if is_installed "brew"; then
            brew install starship || log "Error installing starship via brew." "WARNING"
        elif [[ "$DISTRO" == "arch" ]]; then
            install_packages "starship"
        else
            local starship_bin_dir="/usr/local/bin"
            if [[ "$OS" == "Linux" ]] && no_admin_mode; then
                starship_bin_dir="$HOME/.local/bin"
                mkdir -p "$starship_bin_dir"
                log "NO_ADMIN=true: installing starship to $starship_bin_dir"
            else
                log "Installing starship via official installer..."
            fi

            curl -sS https://starship.rs/install.sh | sh -s -- -b "$starship_bin_dir" -y || {
                log "Failed to install starship." "ERROR"
                return 1
            }
        fi
    else
        log "starship is already installed."
    fi

    # Symlink starship config from repo
    log "Setting up Starship config..."
    mkdir -p "$HOME/.config"
    if install_dotfile_link "$GNU_DIR/starship.toml" "$HOME/.config/starship.toml"; then
        log "Symlinked Starship config."
    fi

    # Add starship init to shell RC (should be near end of file)
    if is_installed "starship"; then
        if ! grep -q 'eval "$(starship init' "$shell_rc" 2> /dev/null; then
            log "Adding Starship initialization to $shell_rc..."
            echo "" >> "$shell_rc"
            echo "# Starship prompt" >> "$shell_rc"
            echo "eval \"\$(starship init $shell_name)\"" >> "$shell_rc"
            log "Starship initialization added to $shell_rc." "SUCCESS"
        else
            log "Starship initialization already present in $shell_rc."
        fi
    fi

    log "Starship prompt setup complete!" "SUCCESS"
}

install_syntax_highlighting() {
    log "Installing shell syntax highlighting..."

    local shell_name
    local partial_setup=false
    shell_name="$(get_shell_name)"

    if [[ "$shell_name" == "zsh" ]]; then
        log "Detected zsh - installing zsh plugins..."

        if is_installed "brew"; then
            # Batch zsh plugins into one Homebrew call (and skip if already present via Brewfile.cli_tools).
            local brew_prefix missing_zsh_plugins=()
            brew_prefix="$(brew --prefix 2> /dev/null || true)"
            [[ -n "$brew_prefix" && -d "$brew_prefix/opt/zsh-vi-mode" ]] || missing_zsh_plugins+=(zsh-vi-mode)
            [[ -n "$brew_prefix" && -d "$brew_prefix/share/zsh-autosuggestions" ]] || missing_zsh_plugins+=(zsh-autosuggestions)
            [[ -n "$brew_prefix" && -d "$brew_prefix/share/zsh-syntax-highlighting" ]] || missing_zsh_plugins+=(zsh-syntax-highlighting)
            if [[ ${#missing_zsh_plugins[@]} -gt 0 ]]; then
                brew install "${missing_zsh_plugins[@]}" || log "Error installing zsh plugins (${missing_zsh_plugins[*]}) via brew." "WARNING"
            else
                log "zsh plugins are already installed via Homebrew."
            fi
        else
            if [[ "$DISTRO" == "arch" ]]; then
                install_aur_packages "zsh-vi-mode" || _install_zsh_vi_mode_from_source
            else
                _install_zsh_vi_mode_from_source
            fi
            install_packages "zsh-autosuggestions" "zsh-syntax-highlighting"
        fi
    else
        log "Detected bash - installing blesh (Bash Line Editor)..."
        if [[ "$DISTRO" == "arch" ]]; then
            if ! install_aur_packages "blesh-git"; then
                log "AUR install failed, falling back to git clone..." "WARNING"
                if ! _install_blesh_from_source; then
                    partial_setup=true
                fi
            fi
        else
            if ! _install_blesh_from_source; then
                partial_setup=true
            fi
        fi

        # Symlink blesh config (.blerc) for keybinding and cursor overrides
        if [[ -f "$GNU_DIR/.blerc" ]]; then
            if install_dotfile_link "$GNU_DIR/.blerc" "$HOME/.blerc"; then
                log "Symlinked blesh config (.blerc)."
            fi
        fi
    fi

    if [[ "$partial_setup" == "true" ]]; then
        log "Shell syntax highlighting partially configured: bash line editing support was not fully installed." "WARNING"
    else
        log "Shell syntax highlighting setup complete!" "SUCCESS"
    fi
}

# Helper: build blesh from source into ~/.local
_install_blesh_from_source() {
    local blesh_dir="${HOME}/.local/share/blesh"

    if [[ -f "$blesh_dir/ble.sh" ]]; then
        log "blesh is already installed at $blesh_dir/ble.sh"
        return 0
    fi

    # gawk is required for the build
    if ! is_installed "gawk"; then
        log "Installing gawk (required for blesh build)..."
        install_packages "gawk"
        if ! is_installed "gawk" && is_installed "brew"; then
            log "Trying gawk via Homebrew/Linuxbrew..."
            brew install gawk || log "brew install gawk failed." "WARNING"
        fi
        if ! is_installed "gawk"; then
            if no_admin_mode; then
                log "NO_ADMIN=true: unable to install gawk automatically, so blesh will be skipped." "WARNING"
            else
                log "gawk is still unavailable after attempted install; cannot build blesh." "ERROR"
            fi
            return 1
        fi
    fi

    log "Cloning and building blesh..."
    local tmp_dir
    tmp_dir=$(mktemp -d)
    git clone --recursive --depth 1 https://github.com/akinomyoga/ble.sh.git "$tmp_dir/ble.sh" || {
        log "Failed to clone blesh." "ERROR"
        rm -rf "$tmp_dir"
        return 1
    }

    make -j"$(get_nproc)" -C "$tmp_dir/ble.sh" install PREFIX="$HOME/.local" || {
        log "Failed to build/install blesh." "ERROR"
        rm -rf "$tmp_dir"
        return 1
    }

    rm -rf "$tmp_dir"
    log "blesh installed to $blesh_dir" "SUCCESS"
}

# Helper: clone zsh-vi-mode into ~/.local/share for Debian/Ubuntu
_install_zsh_vi_mode_from_source() {
    local zvm_dir="${HOME}/.local/share/zsh-vi-mode"

    if [[ -f "$zvm_dir/zsh-vi-mode.plugin.zsh" ]]; then
        log "zsh-vi-mode is already installed at $zvm_dir"
        return 0
    fi

    log "Cloning zsh-vi-mode..."
    git clone --depth 1 https://github.com/jeffreytse/zsh-vi-mode.git "$zvm_dir" || {
        log "Failed to clone zsh-vi-mode." "ERROR"
        return 1
    }

    log "zsh-vi-mode installed to $zvm_dir" "SUCCESS"
}

# Install only the generic Smallstep CLI. CA names, fingerprints, provisioners,
# and enrollment policy belong to the consuming infrastructure repository.
install_step_cli() {
    if command -v step &> /dev/null; then
        log "Smallstep CLI is already installed: $(step version | head -n 1)"
        return 0
    fi

    if is_installed "brew"; then
        brew install step || {
            log "Failed to install Smallstep CLI through Homebrew." "ERROR"
            return 1
        }
    elif [[ "$DISTRO" == "debian" ]]; then
        if no_admin_mode; then
            log "NO_ADMIN=true: Smallstep CLI requires Homebrew or an administrator-installed step-cli package." "WARNING"
            return 0
        fi

        local key_file
        key_file=$(mktemp)
        install_packages "curl" "gpg" "ca-certificates"
        curl -fsSL https://packages.smallstep.com/keys/apt/repo-signing-key.gpg -o "$key_file"
        sudo install -d -m 0755 /etc/apt/keyrings
        sudo install -m 0644 "$key_file" /etc/apt/keyrings/smallstep.asc
        rm -f "$key_file"
        printf '%s\n' \
            'Types: deb' \
            'URIs: https://packages.smallstep.com/stable/debian' \
            'Suites: debs' \
            'Components: main' \
            'Signed-By: /etc/apt/keyrings/smallstep.asc' |
            sudo tee /etc/apt/sources.list.d/smallstep.sources > /dev/null
        sudo apt-get update
        sudo apt-get install -y step-cli
    elif [[ "$DISTRO" == "arch" ]]; then
        install_packages "step-cli"
        if ! command -v step &> /dev/null && command -v step-cli &> /dev/null; then
            mkdir -p "$HOME/.local/bin"
            ln -sf "$(command -v step-cli)" "$HOME/.local/bin/step"
            export PATH="$HOME/.local/bin:$PATH"
        fi
    else
        log "Smallstep CLI installation is not implemented for $DISTRO without Homebrew." "WARNING"
        return 0
    fi

    if ! command -v step &> /dev/null; then
        log "Smallstep CLI installation completed but 'step' is not on PATH." "ERROR"
        return 1
    fi
    step version
}

install_cli_tools_core() {
    log "Installing core CLI tools..."

    if [[ "$OS" == "Darwin" ]]; then
        install_packages "htop" "gpg" "cloc"

        if is_installed "brew"; then
            log "Installing CLI core via Homebrew..."
            brew bundle --file="$GNU_DIR/brewfiles/Brewfile.cli_tools" || log "Error with Brewfile.cli_tools" "WARNING"
        fi

        if ! xcode-select -p &> /dev/null; then
            log "Xcode Command Line Tools not found. Installing..."
            xcode-select --install || log "Error installing Xcode Command Line Tools." "WARNING"
        else
            log "Xcode Command Line Tools are already installed."
        fi
    elif is_installed "brew"; then
        log "Installing CLI core via Homebrew/Linuxbrew..."
        brew install htop gnupg cloc cmake || log "Error installing base CLI tools via Homebrew." "WARNING"
        brew bundle --file="$GNU_DIR/brewfiles/Brewfile.cli_tools" || log "Error with Brewfile.cli_tools" "WARNING"
    elif [[ "$DISTRO" == "arch" ]]; then
        log "Homebrew not found; falling back to distro packages for CLI core tools..."
        install_packages "htop" "gnupg" "cloc" "cmake" \
            "eza" "bat" "ripgrep" "fd" "fzf" "zoxide" "lazygit" "tmux" "starship"
    else
        log "Homebrew not found; falling back to distro packages for available CLI core tools..."
        install_packages "htop" "gpg" "cloc" "cmake" "tmux" "fzf" "ripgrep" "zoxide"
    fi

    install_step_cli
}

install_cli_tools_system() {
    log "Installing CLI system-integration extras..."

    if [[ "$OS" == "Darwin" ]]; then
        log "No separate CLI system extras needed on macOS."
    elif [[ "$DISTRO" == "arch" ]]; then
        install_packages "cups" "xclip" "libtool"
    else
        install_packages "cups" "cups-client" "lpr" "xclip" "libtool-bin"
    fi
}

install_cli_tools() {
    log "Installing general CLI tools..."

    # git is assumed to exist (used throughout, e.g. cloning oh-my-tmux).
    # If it's missing, fail early with a clear message instead of dying mid-run.
    if ! command -v git &> /dev/null; then
        log "git is required but not found in PATH. Install git first (company-approved method), then re-run." "ERROR"
        return 1
    fi

    # Get shell RC file and shell name for use throughout function
    local shell_rc
    local shell_name
    shell_rc="$(get_shell_rc)"
    shell_name="$(get_shell_name)"

    install_cli_tools_core

    if [[ "$OS" == "Linux" ]] && no_admin_mode; then
        log "NO_ADMIN=true: skipping CLI system-integration extras (printing, clipboard, libtool)." "WARNING"
        log "CLI core tools installed, but optional system extras were not configured." "WARNING"
    else
        install_cli_tools_system
    fi

    # Install oh-my-tmux (gpakosz/.tmux)
    log "Setting up oh-my-tmux..."
    if [[ ! -d "$HOME/.tmux" ]]; then
        log "Cloning oh-my-tmux..."
        git clone --depth 1 https://github.com/gpakosz/.tmux.git "$HOME/.tmux" || log "Error cloning oh-my-tmux." "WARNING"
    else
        log "oh-my-tmux already installed, updating..."
        git -C "$HOME/.tmux" pull || log "Error updating oh-my-tmux." "WARNING"
    fi

    # Create tmux config symlinks
    if [[ -d "$HOME/.tmux" ]]; then
        install_dotfile_link "$HOME/.tmux/.tmux.conf" "$HOME/.tmux.conf" || return 1
        install_dotfile_link "$GNU_DIR/.tmux.conf.local" "$HOME/.tmux.conf.local" || return 1
        log "oh-my-tmux configured with vi keybindings and Powerline symbols."
    fi

    # Configure Ghostty terminal
    log "Setting up Ghostty config..."
    mkdir -p "$HOME/.config/ghostty"
    install_dotfile_link "$GNU_DIR/ghostty/config" "$HOME/.config/ghostty/config" || return 1

    # Configure SSH for Ghostty compatibility
    # Ghostty uses xterm-ghostty terminfo which isn't on most remote servers
    # Setting TERM=xterm-256color ensures compatibility when SSHing
    if [ -f "$HOME/.ssh/config" ]; then
        if ! grep -q 'SetEnv TERM=xterm-256color' "$HOME/.ssh/config"; then
            log "Adding TERM override to SSH config for Ghostty compatibility..."
            # Prepend to ensure it applies to all hosts
            temp_ssh=$(mktemp)
            echo "Host *" > "$temp_ssh"
            echo "    SetEnv TERM=xterm-256color" >> "$temp_ssh"
            echo "" >> "$temp_ssh"
            cat "$HOME/.ssh/config" >> "$temp_ssh"
            # Write through rather than mv, so a symlinked ~/.ssh/config keeps
            # pointing at (and updates) its real file.
            cat "$temp_ssh" > "$HOME/.ssh/config"
            rm -f "$temp_ssh"
            chmod 600 "$HOME/.ssh/config"
            log "SSH config updated for Ghostty compatibility."
        else
            log "SSH config already has TERM override."
        fi
    else
        log "Creating SSH config with Ghostty TERM override..."
        mkdir -p "$HOME/.ssh"
        echo "Host *" > "$HOME/.ssh/config"
        echo "    SetEnv TERM=xterm-256color" >> "$HOME/.ssh/config"
        chmod 600 "$HOME/.ssh/config"
        log "SSH config created with Ghostty compatibility."
    fi

    # Configure shell aliases symlink (sourcing added at very end of function)
    log "Setting up shell aliases..."
    install_dotfile_link "$GNU_DIR/.shell_aliases" "$HOME/.shell_aliases" || return 1

    # Configure zoxide in shell RC (must be at the end)
    if is_installed "zoxide"; then

        if ! grep -q 'eval "$(zoxide init' "$shell_rc" 2> /dev/null; then
            log "Adding zoxide initialization to $shell_rc..."
            echo "" >> "$shell_rc"
            echo "# zoxide - smart cd (must be at the end)" >> "$shell_rc"
            echo "eval \"\$(zoxide init $shell_name)\"" >> "$shell_rc"
            log "zoxide initialization added to $shell_rc." "SUCCESS"
        else
            log "zoxide initialization already present in $shell_rc."
        fi
    fi

    # Configure vi mode for bash only (zsh vi mode is handled by
    # zsh-vi-mode plugin + zvm_after_init hook in .shell_aliases)
    if [[ "$shell_name" == "bash" ]]; then
        if ! grep -q '# Vi mode' "$shell_rc" 2> /dev/null; then
            log "Adding vi mode configuration to $shell_rc..."
            echo "" >> "$shell_rc"
            echo "# Vi mode for command line editing" >> "$shell_rc"
            cat >> "$shell_rc" << 'EOF'
set -o vi
bind '"jk":vi-movement-mode'
bind 'set keyseq-timeout 200'  # 200ms timeout for key sequences (matches vim/spacemacs)
EOF
            log "Vi mode configuration added to $shell_rc." "SUCCESS"
        else
            log "Vi mode configuration already present in $shell_rc."
        fi
    fi

    # Set up Starship prompt
    install_starship

    # Set up shell syntax highlighting
    install_syntax_highlighting

    # Source shell aliases LAST — blesh attaches at end of .shell_aliases,
    # so this must come after starship, zoxide, vi mode, etc.
    ensure_shell_aliases_last "$shell_rc"
}
