# shellcheck shell=bash
# Layer installer module: system

# =============================================================================
# Arch Linux Package Mappings
# Maps Debian package names to Arch equivalents.
# Keep this bash-3 compatible for macOS' system bash.
# =============================================================================
translate_arch_pkg() {
    local pkg="$1"
    case "$pkg" in
        # Dev libraries
        libsecret-1-0 | libsecret-1-dev) echo "libsecret" ;;
        libcurl4-openssl-dev) echo "curl" ;;
        libssl-dev) echo "openssl" ;;
        libxml2-dev) echo "libxml2" ;;
        # R language
        r-base | r-base-dev) echo "r" ;;
        # LaTeX
        texlive-latex-extra) echo "texlive-latexextra" ;;
        # System tools
        cups-client) echo "cups" ;;
        lpr) echo "" ;; # Part of cups on Arch
        libtool-bin) echo "libtool" ;;
        python3-pip) echo "python-pip" ;;
        lldb) echo "lldb" ;;
        xclip) echo "xclip" ;;
        *) echo "$pkg" ;;
    esac
}

# Translate package name for current distro
translate_pkg() {
    local pkg="$1"
    if [[ "$DISTRO" == "arch" ]]; then
        translate_arch_pkg "$pkg"
    else
        echo "$pkg"
    fi
}

# Install packages with automatic translation
install_packages_translated() {
    local pkgs=()
    for pkg in "$@"; do
        local translated
        translated=$(translate_pkg "$pkg")
        if [[ -n "$translated" ]]; then
            pkgs+=("$translated")
        fi
    done
    if [[ ${#pkgs[@]} -gt 0 ]]; then
        install_packages "${pkgs[@]}"
    fi
}

# WSL-specific setup
setup_wsl_config() {
    if grep -q WSL /proc/version; then
        log "Checking WSL configuration..."
        # Check if /etc/wsl.conf contains the appendwindowspath setting
        if grep -q "appendwindowspath = false" /etc/wsl.conf 2> /dev/null; then
            log "WSL configuration already set. No changes made."
        else
            log "Configuring WSL to disable Windows PATH inheritance..."
            if [[ -w /etc/wsl.conf ]] || [[ $(id -u) -eq 0 ]]; then
                echo -e "[interop]\nappendwindowspath = false" | tee -a /etc/wsl.conf
            elif [[ "$NO_ADMIN" == "true" ]]; then
                log "NO_ADMIN=true: not modifying /etc/wsl.conf automatically." "WARNING"
                log "To disable Windows PATH inheritance, manually add to /etc/wsl.conf:" "WARNING"
                log "  [interop]" "WARNING"
                log "  appendwindowspath = false" "WARNING"
                return 0
            elif command -v sudo &> /dev/null; then
                echo -e "[interop]\nappendwindowspath = false" | sudo tee -a /etc/wsl.conf
            else
                log "Cannot write to /etc/wsl.conf (no sudo available)." "WARNING"
                log "To disable Windows PATH inheritance, manually add to /etc/wsl.conf:" "WARNING"
                log "  [interop]" "WARNING"
                log "  appendwindowspath = false" "WARNING"
                return 0
            fi
            log "WSL configuration updated successfully."
        fi
    fi
}

# Install WSL utilities (wslu) for browser integration
install_wsl_utils() {
    if grep -q WSL /proc/version 2> /dev/null; then
        if ! is_installed "wslview"; then
            log "Installing wslu for WSL browser integration..."
            if is_installed "brew"; then
                # Prefer Homebrew (no sudo required)
                brew install wslutilities/wslu/wslu || log "Error installing wslu via brew." "WARNING"
            elif [[ "$NO_ADMIN" == "true" ]]; then
                log "NO_ADMIN=true: skipping wslu installation because it would require a system package manager." "WARNING"
            elif command -v sudo &> /dev/null; then
                sudo apt-get update && sudo apt-get install -y wslu
            else
                log "Cannot install wslu: no brew or sudo available." "WARNING"
                log "Install Homebrew first, or ask IT to run: apt install wslu" "WARNING"
            fi
        else
            log "wslu is already installed."
        fi
    else
        log "Not running on WSL, skipping wslu installation."
    fi
}

# Install Homebrew on Linux
install_homebrew() {
    if [[ "$OS" == "Linux" ]]; then
        local brew_bin=""

        brew_bin="$(find_brew_bin || true)"

        if [[ -n "$brew_bin" ]]; then
            log "Homebrew is already installed at $brew_bin"
            eval "$("$brew_bin" shellenv)"
            add_to_shell_rc "eval \"\$($brew_bin shellenv)\"" "Homebrew (Linux)"
            return 0
        fi

        if [[ "$NO_ADMIN" == "true" ]]; then
            log "NO_ADMIN=true: not attempting Homebrew bootstrap automatically." "WARNING"
            log "Install or expose an existing Linuxbrew manually, then rerun this target." "WARNING"
            log "Expected common locations: /home/linuxbrew/.linuxbrew or ~/.linuxbrew" "WARNING"
            return 0
        fi

        if ! is_installed "brew"; then
            log "Installing Homebrew for Linux..."
            # Let local runs stay interactive. The Homebrew installer treats any
            # non-empty CI value as non-interactive, so only request unattended
            # mode when this script is actually running under CI.
            if [[ "${CI:-}" == "true" || "${CI:-}" == "1" ]]; then
                NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
            else
                CI='' /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
            fi
            brew_bin="$(find_brew_bin || true)"
            if [[ -n "$brew_bin" ]]; then
                eval "$("$brew_bin" shellenv)"
                add_to_shell_rc "eval \"\$($brew_bin shellenv)\"" "Homebrew (Linux)"
            else
                log "Homebrew installer finished, but brew was not found in the expected locations." "WARNING"
            fi
        else
            log "Homebrew is already installed."
        fi
    fi
}

ensure_uv_installed() {
    export PATH="$HOME/.local/bin:$PATH"
    if command -v uv > /dev/null 2>&1 && uv --version > /dev/null 2>&1; then
        return 0
    fi

    log "Installing uv..."
    if is_installed "brew" && [[ "${MACOS_CI:-false}" != "true" ]]; then
        brew install uv || log "Brew install for uv failed, falling back to official installer." "WARNING"
    fi

    if ! command -v uv > /dev/null 2>&1 || ! uv --version > /dev/null 2>&1; then
        local uv_installer
        uv_installer="$(mktemp "${TMPDIR:-/tmp}/uv-install.XXXXXX")"
        if ! curl -fsSL --retry 3 --retry-delay 5 https://astral.sh/uv/install.sh -o "$uv_installer" ||
            ! env UV_NO_MODIFY_PATH=1 sh "$uv_installer"; then
            rm -f "$uv_installer"
            log "Failed to install uv." "ERROR"
            return 1
        fi
        rm -f "$uv_installer"
        export PATH="$HOME/.local/bin:$PATH"
        add_to_path "$HOME/.local/bin" "uv"
        hash -r 2> /dev/null || true
    fi

    if ! command -v uv > /dev/null 2>&1 || ! uv --version > /dev/null 2>&1; then
        log "uv is not runnable after installation." "ERROR"
        return 1
    fi

    return 0
}

# Install NodeJS and NPM via nvm for version management
install_nodejs() {
    log "Installing Node.js via nvm..."

    # Source versions.conf for NODE_VERSION
    source "$GNU_DIR/versions.conf"
    local node_version="${NODE_VERSION:-22}"

    # Set up NVM_DIR
    export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"

    # nvm is sensitive to npm prefix overrides; clear them for the entire nvm
    # bootstrap/install flow, then restore them afterward.
    local saved_npm_config_prefix="${npm_config_prefix-}"
    local saved_NPM_CONFIG_PREFIX="${NPM_CONFIG_PREFIX-}"
    unset npm_config_prefix
    unset NPM_CONFIG_PREFIX

    _restore_npm_prefix() {
        [[ -n "${saved_npm_config_prefix}" ]] && export npm_config_prefix="$saved_npm_config_prefix"
        [[ -n "${saved_NPM_CONFIG_PREFIX}" ]] && export NPM_CONFIG_PREFIX="$saved_NPM_CONFIG_PREFIX"
    }

    # Install nvm if not present. Create $NVM_DIR beforehand because nvm's
    # install.sh rejects a non-existent NVM_DIR=$HOME/.nvm whenever
    # XDG_CONFIG_HOME is set (since its default dir switches to $XDG_CONFIG_HOME/nvm).
    if [[ ! -s "$NVM_DIR/nvm.sh" ]]; then
        log "Installing nvm..."
        mkdir -p "$NVM_DIR"
        local nvm_installer
        nvm_installer="$(mktemp "${TMPDIR:-/tmp}/nvm-install.XXXXXX")"
        if ! curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.1/install.sh -o "$nvm_installer" ||
            ! bash "$nvm_installer"; then
            rm -f "$nvm_installer"
            _restore_npm_prefix
            log "Failed to install nvm." "ERROR"
            return 1
        fi
        rm -f "$nvm_installer"
    else
        log "nvm is already installed at $NVM_DIR"
    fi

    # Source nvm for current shell session
    # shellcheck source=/dev/null
    [[ -s "$NVM_DIR/nvm.sh" ]] && source "$NVM_DIR/nvm.sh"

    if ! command -v nvm &> /dev/null; then
        _restore_npm_prefix
        log "nvm command not available after installation." "ERROR"
        return 1
    fi

    # Install specified Node version
    log "Installing Node.js v${node_version}..."
    nvm install "$node_version" || {
        _restore_npm_prefix
        log "Failed to install Node.js v${node_version}." "ERROR"
        return 1
    }

    # Set as default
    nvm alias default "$node_version"
    nvm use default

    _restore_npm_prefix

    # Verify installation
    log "Node.js $(node --version) installed successfully." "SUCCESS"
    log "npm $(npm --version) available."

    # Persist the user-local npm global bin dir so npm-installed language
    # servers and tools are available in future shells, not just this process.
    add_to_path "${HOME}/.npm-global/bin" "npm global binaries"

    # Update npm to latest outside CI (fresh nvm installs already bundle recent npm).
    if [[ "${CI:-false}" != "true" ]]; then
        npm install -g npm@latest || log "Failed to update npm." "WARNING"
    fi
}

install_git_credential() {
    build_git_credential_helper() {
        local source_dir="$1"
        local build_dir

        if [[ ! -d "$source_dir" ]]; then
            log "Git credential helper source directory not found: $source_dir" "WARNING"
            return 1
        fi

        if [[ ! -f "$source_dir/Makefile" ]]; then
            log "Git credential helper source directory exists but has no Makefile: $source_dir" "WARNING"
            return 1
        fi

        build_dir="$(mktemp -d)" || {
            log "Failed to create temporary build directory for git credential helper." "ERROR"
            return 1
        }

        cp -R "$source_dir"/. "$build_dir"/ || {
            log "Failed to copy git credential helper source from $source_dir" "ERROR"
            rm -rf "$build_dir"
            return 1
        }

        make -C "$build_dir" || {
            log "Failed to build git credential helper from copied source." "ERROR"
            rm -rf "$build_dir"
            return 1
        }

        cp "$build_dir/git-credential-libsecret" "$HOME/.local/bin" || {
            log "Failed to copy git credential helper to ~/.local/bin" "ERROR"
            rm -rf "$build_dir"
            return 1
        }
        chmod +x "$HOME/.local/bin/git-credential-libsecret"
        rm -rf "$build_dir"
        return 0
    }

    if [[ "$OS" == "Linux" ]]; then
        log "Installing Git credential helper for Linux..."
        mkdir -p "$HOME/.local/bin"
        add_to_path "$HOME/.local/bin" "Local user binaries"
        if [[ "$DISTRO" == "arch" ]]; then
            install_packages "libsecret" "gnome-keyring"
            # Arch has git-credential-libsecret in a different location
            if [[ -f /usr/lib/git-core/git-credential-libsecret ]]; then
                git config --global credential.helper /usr/lib/git-core/git-credential-libsecret
            else
                # Build from source if not available
                if [[ -d /usr/share/git/credential/libsecret ]]; then
                    build_git_credential_helper /usr/share/git/credential/libsecret &&
                        git config --global credential.helper "$HOME/.local/bin/git-credential-libsecret"
                fi
            fi
        else
            # Debian/Ubuntu: need libsecret headers to compile git-credential-libsecret.
            # Prefer brew-provided libsecret (no sudo), fall back to apt packages.
            local libsecret_ready=false

            if is_installed "brew"; then
                if brew install libsecret 2> /dev/null; then
                    libsecret_ready=true
                    # Expose brew's pkg-config path so the build finds libsecret-1.pc
                    local brew_prefix
                    brew_prefix="$(brew --prefix)"
                    export PKG_CONFIG_PATH="${brew_prefix}/lib/pkgconfig:${brew_prefix}/share/pkgconfig:${PKG_CONFIG_PATH:-}"
                fi
            fi

            if [[ "$libsecret_ready" != "true" ]]; then
                if no_admin_mode; then
                    log "NO_ADMIN=true: cannot install libsecret-1-dev headers needed to build git-credential-libsecret." "WARNING"
                    log "Either install libsecret via Linuxbrew (brew install libsecret) and rerun, or configure git credentials manually." "WARNING"
                    return 0
                fi
                install_packages "libsecret-1-0" "libsecret-1-dev" "gnome-keyring"
                libsecret_ready=true
            fi

            local helper_source_dir=""
            local candidate
            local git_prefix=""

            if is_installed "brew" && brew list --versions git &> /dev/null; then
                git_prefix="$(brew --prefix git 2> /dev/null || true)"
            fi

            for candidate in /usr/share/doc/git/contrib/credential/libsecret /usr/share/git/credential/libsecret "$git_prefix/share/git-core/contrib/credential/libsecret" "$git_prefix/share/doc/git/contrib/credential/libsecret"; do
                if [[ -n "$candidate" && -f "$candidate/Makefile" ]]; then
                    helper_source_dir="$candidate"
                    break
                fi
            done

            if [[ -n "$helper_source_dir" ]]; then
                build_git_credential_helper "$helper_source_dir" &&
                    git config --global credential.helper "$HOME/.local/bin/git-credential-libsecret"
            else
                log "Git credential helper source with Makefile was not found in the expected locations." "WARNING"
                log "Skipping git-credential-libsecret setup; configure git credentials manually or install a fuller git package if needed." "WARNING"
            fi
        fi
    else
        log "Skipping Git credential helper setup. macOS uses the built-in keychain."
    fi
}

install_askpass() {
    if [[ "$OS" == "Linux" ]]; then
        if no_admin_mode; then
            log "NO_ADMIN=true: skipping ksshaskpass. This is optional and mostly useful for graphical password prompts." "WARNING"
            return 0
        fi
        log "Installing ksshaskpass..."
        install_packages "ksshaskpass"
    else
        log "Skipping askpass. I don't think MacOS uses this."
    fi
}
