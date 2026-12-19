#!/bin/bash

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=common_utils.sh
source "$SCRIPT_DIR/common_utils.sh"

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

    # Install nvm if not present
    if [[ ! -d "$NVM_DIR" ]]; then
        log "Installing nvm..."
        curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.1/install.sh | bash || {
            _restore_npm_prefix
            log "Failed to install nvm." "ERROR"
            return 1
        }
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

# Install prerequisites grouped by category
install_shell_prereqs() {
    log "Installing shell prerequisites..."
    if is_installed "brew"; then
        brew install shellcheck shfmt || log "Error installing shellcheck/shfmt via Homebrew." "WARNING"
    else
        install_packages "shellcheck" "shfmt"
    fi
    if ! is_installed "bash-language-server"; then
        $NODE_CMD install -g bash-language-server || log "Error installing bash-language-server." "WARNING"
    fi
}

install_git_prereqs() {
    log "Installing git prerequisites..."
    if is_installed "brew"; then
        log "Installing git tools via Homebrew..."
        brew bundle --file="$GNU_DIR/brewfiles/Brewfile.git" || log "Error with Brewfile.git" "WARNING"
    fi
}

install_yaml_support() {
    log "Installing YAML language server..."
    "$NODE_CMD" install -g yaml-language-server || {
        local status=$?
        log "Failed to install yaml-language-server." "ERROR"
        return "$status"
    }
    if ! command -v yaml-language-server > /dev/null; then
        log "yaml-language-server is missing from PATH after installation." "ERROR"
        return 1
    fi
}

install_markdown_support() {
    log "Installing markdown support..."

    if ! command -v npm &> /dev/null; then
        log "npm not found; bootstrapping Node.js via nvm for markdown tooling..." "WARNING"
        install_nodejs || log "Failed to bootstrap Node.js automatically for markdown tooling." "WARNING"
    else
        activate_default_node || true
    fi

    # Pandoc for live preview in Spacemacs markdown layer (optional but useful)
    if is_installed "brew"; then
        brew install pandoc || log "Error installing pandoc." "WARNING"
    else
        install_packages "pandoc"
    fi

    # Mermaid CLI for rendering mermaid diagrams in markdown
    log "Installing mermaid-cli for diagram rendering..."
    if [[ "${CI:-false}" == "true" ]]; then
        PUPPETEER_SKIP_DOWNLOAD=true npm_install_global @mermaid-js/mermaid-cli || log "Error installing mermaid-cli." "WARNING"
    else
        npm_install_global @mermaid-js/mermaid-cli || log "Error installing mermaid-cli." "WARNING"
    fi

    # grip for GitHub-flavored markdown preview (installed via requirements.txt)
}

create_snippet_symlink() {
    log "Creating symbolic link for Yasnippet directory..."
    EMACS_SNIPPETS_DIR="$HOME/.emacs.d/private/snippets"
    TARGET_DIR="$GNU_DIR/snippets/"

    # Spacemacs tracks a placeholder README in private/snippets. Replacing that
    # directory with one symlink makes an otherwise clean checkout permanently
    # dirty, so link each repo-managed mode directory when Spacemacs is present.
    if [[ -d "$HOME/.emacs.d/.git" ]]; then
        if [[ -L "$EMACS_SNIPPETS_DIR" ]]; then
            log "Replacing the legacy whole-directory snippets symlink."
            rm "$EMACS_SNIPPETS_DIR"
        fi
        mkdir -p "$EMACS_SNIPPETS_DIR"

        if [[ ! -e "$EMACS_SNIPPETS_DIR/README.md" ]] &&
            git -C "$HOME/.emacs.d" cat-file -e HEAD:private/snippets/README.md 2> /dev/null; then
            git -C "$HOME/.emacs.d" show HEAD:private/snippets/README.md > "$EMACS_SNIPPETS_DIR/README.md"
        fi

        for snippet_dir in "$TARGET_DIR"*/; do
            [[ -d "$snippet_dir" ]] || continue
            snippet_name="$(basename "$snippet_dir")"
            snippet_link="$EMACS_SNIPPETS_DIR/$snippet_name"
            if [[ -L "$snippet_link" && "$(readlink "$snippet_link")" == "$snippet_dir" ]]; then
                continue
            fi
            if [[ -e "$snippet_link" || -L "$snippet_link" ]]; then
                log "Existing snippet path requires manual review: $snippet_link" "WARNING"
                continue
            fi
            ln -s "$snippet_dir" "$snippet_link"
        done
        log "Repo-managed Yasnippet mode directories linked into $EMACS_SNIPPETS_DIR."
        return
    fi

    mkdir -p "$(dirname "$EMACS_SNIPPETS_DIR")"

    if [ -L "$EMACS_SNIPPETS_DIR" ]; then
        log "A symbolic link already exists at $EMACS_SNIPPETS_DIR. Replacing it."
        rm "$EMACS_SNIPPETS_DIR"
    elif [ -d "$EMACS_SNIPPETS_DIR" ]; then
        log "A directory exists at $EMACS_SNIPPETS_DIR. Backing it up."
        mv "$EMACS_SNIPPETS_DIR" "${EMACS_SNIPPETS_DIR}_backup_$(date +%Y%m%d%H%M%S)"
    else
        log "No existing directory or symlink at $EMACS_SNIPPETS_DIR."
    fi
    ln -s "$TARGET_DIR" "$EMACS_SNIPPETS_DIR"
    log "Symbolic link created successfully from $TARGET_DIR to $EMACS_SNIPPETS_DIR."
}

install_vimscript_lsp() {
    log "Installing Vimscript language server..."
    $NODE_CMD install -g vim-language-server || log "Error installing vim-language-server." "WARNING"
}

install_elisp_support() {
    log "Installing Emacs Lisp development tools..."

    if is_installed "eask"; then
        log "Eask is already installed. Skipping."
        return 0
    fi

    if is_installed "brew"; then
        log "Installing Eask via Homebrew..."
        brew bundle --file="$GNU_DIR/brewfiles/Brewfile.elisp" || log "Error with Brewfile.elisp" "WARNING"
    fi

    if ! is_installed "eask"; then
        log "Installing Eask via npm..."
        $NODE_CMD install -g @emacs-eask/cli || log "Error installing Eask via npm." "WARNING"
    fi

    if is_installed "eask"; then
        log "Emacs Lisp development tools installed successfully." "SUCCESS"
    else
        log "Eask was not found after installation attempts." "WARNING"
    fi
}

texlive_platform() {
    if [[ "$OS" == "Darwin" ]]; then
        echo "universal-darwin"
        return 0
    fi

    local arch
    arch="$(uname -m)"
    case "$arch" in
        x86_64 | amd64) echo "x86_64-linux" ;;
        aarch64 | arm64) echo "aarch64-linux" ;;
        *) echo "${arch}-linux" ;;
    esac
}

install_texlive_user_local() {
    local TEXLIVE_HOME="$HOME/texlive"
    local CURRENT_YEAR
    CURRENT_YEAR="$(date +%Y)"
    local PLATFORM
    PLATFORM="$(texlive_platform)"
    local TEXDIR="$TEXLIVE_HOME/$CURRENT_YEAR"
    local TEXLIVE_BIN="$TEXDIR/bin/$PLATFORM"
    local TLMGR="$TEXLIVE_BIN/tlmgr"
    local TEXLIVE_PACKAGES=(
        collection-latexrecommended
        latexmk
        amsfonts
        ec
        cm-super
    )

    # Remove old TeX Live years if present
    if [[ -d "$TEXLIVE_HOME" ]]; then
        for old_dir in "$TEXLIVE_HOME"/*/; do
            local dir_name
            dir_name="$(basename "$old_dir")"
            if [[ "$dir_name" =~ ^[0-9]+$ && "$dir_name" != "$CURRENT_YEAR" ]]; then
                log "Removing old TeX Live $dir_name..."
                rm -rf "$old_dir"
            fi
        done
    fi

    if [[ ! -x "$TLMGR" ]]; then
        log "Installing TeX Live $CURRENT_YEAR to $TEXDIR..."
        local INSTALL_TMP
        INSTALL_TMP="$(mktemp -d)"

        curl -L "https://mirror.ctan.org/systems/texlive/tlnet/install-tl-unx.tar.gz" \
            -o "$INSTALL_TMP/install-tl.tar.gz" || {
            log "Failed to download TeX Live installer." "ERROR"
            rm -rf "$INSTALL_TMP"
            return 1
        }
        tar -xzf "$INSTALL_TMP/install-tl.tar.gz" -C "$INSTALL_TMP" --strip-components=1

        cat > "$INSTALL_TMP/texlive.profile" << TEXPROFILE
selected_scheme scheme-basic
TEXDIR $TEXDIR
TEXMFLOCAL $TEXDIR/texmf-local
TEXMFSYSCONFIG $TEXDIR/texmf-config
TEXMFSYSVAR $TEXDIR/texmf-var
TEXMFHOME ~/texmf
TEXMFCONFIG ~/.texlive${CURRENT_YEAR}/texmf-config
TEXMFVAR ~/.texlive${CURRENT_YEAR}/texmf-var
instopt_adjustpath 0
instopt_adjustrepo 1
instopt_letter 0
tlpdbopt_autobackup 1
tlpdbopt_install_docfiles 0
tlpdbopt_install_srcfiles 0
TEXPROFILE
        echo "binary_${PLATFORM} 1" >> "$INSTALL_TMP/texlive.profile"

        "$INSTALL_TMP"/install-tl -profile "$INSTALL_TMP/texlive.profile" || {
            log "TeX Live installation failed." "ERROR"
            rm -rf "$INSTALL_TMP"
            return 1
        }
        rm -rf "$INSTALL_TMP"
        log "TeX Live $CURRENT_YEAR installed successfully." "SUCCESS"
    fi

    export PATH="$TEXLIVE_BIN:$PATH"
    add_to_path "$TEXLIVE_BIN" "TeX Live $CURRENT_YEAR"

    "$TLMGR" update --self || log "tlmgr update --self failed." "WARNING"
    log "Installing a slim default LaTeX package set via tlmgr..."
    "$TLMGR" install "${TEXLIVE_PACKAGES[@]}" || {
        log "Some optional LaTeX packages failed to install from the slim default set." "WARNING"
    }
}

install_latex_tooling() {
    if is_installed "brew"; then
        log "Installing LaTeX tools via Homebrew..."
        brew bundle --file="$GNU_DIR/brewfiles/Brewfile.latex" || log "Error with Brewfile.latex" "WARNING"
    elif [[ "$DISTRO" == "arch" ]]; then
        # Arch: texlab is in official repos
        log "Installing LaTeX tooling for Arch..."
        install_packages "okular" "aspell" "texlab"
    else
        # Debian/Ubuntu: user-space texlab, plus optional system viewers/spell tools
        if no_admin_mode; then
            log "NO_ADMIN=true: skipping okular and aspell (system packages). texlab will still be installed to user space." "WARNING"
        else
            install_packages "okular" "aspell"
        fi

        # Install texlab from pre-built binary (not available in apt)
        if ! is_installed "texlab"; then
            log "Installing texlab from GitHub releases..."
            local texlab_arch texlab_version texlab_url tmp_dir
            case "$(uname -m)" in
                x86_64 | amd64) texlab_arch="x86_64" ;;
                aarch64 | arm64) texlab_arch="aarch64" ;;
                *)
                    log "Unsupported architecture $(uname -m) for texlab binary download." "ERROR"
                    return 1
                    ;;
            esac

            texlab_version="$(github_latest_release_version latex-lsp/texlab)"
            if [[ -z "$texlab_version" ]]; then
                log "Failed to determine latest texlab release version." "ERROR"
                return 1
            fi
            texlab_url="https://github.com/latex-lsp/texlab/releases/download/v${texlab_version}/texlab-${texlab_arch}-linux.tar.gz"

            tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/texlab.XXXXXX")"
            if ! curl -fsSL "$texlab_url" -o "$tmp_dir/texlab.tar.gz" ||
                ! tar -xzf "$tmp_dir/texlab.tar.gz" -C "$tmp_dir"; then
                rm -rf "$tmp_dir"
                log "Failed to download or extract texlab." "ERROR"
                return 1
            fi
            mkdir -p "$HOME/.local/bin"
            if ! mv "$tmp_dir/texlab" "$HOME/.local/bin/texlab"; then
                rm -rf "$tmp_dir"
                log "Failed to install texlab to ~/.local/bin." "ERROR"
                return 1
            fi
            chmod +x "$HOME/.local/bin/texlab"
            rm -rf "$tmp_dir"
            log "texlab v${texlab_version} installed to ~/.local/bin successfully." "SUCCESS"
        else
            log "texlab is already installed."
        fi
    fi
}

install_latex_distribution() {
    if [[ "$OS" == "Darwin" ]]; then
        install_texlive_user_local
    elif [[ "$OS" == "Linux" ]] && no_admin_mode; then
        log "NO_ADMIN=true: installing user-local TeX Live instead of distro packages."
        install_texlive_user_local
    elif [[ "$DISTRO" == "arch" ]]; then
        install_packages "texlive-latexextra"
    else
        install_packages "texlive-latex-extra"
    fi
}

install_latex_tools() {
    log "Installing LaTeX tools..."
    install_latex_tooling
    install_latex_distribution

    if [[ "$OS" == "Linux" ]] && is_installed "brew"; then
        log "Note: Homebrew/Linuxbrew covers editor/tooling support; TeX distribution support is handled separately." "WARNING"
    fi
}

install_python_prereqs() {
    log "Installing Python tools..."

    # Prefer uv for isolated Python CLI tools (10-30x faster than pipx and works
    # identically on macOS, Linux, and NO_ADMIN machines). Fall back to pipx only
    # if uv cannot be bootstrapped.
    if ensure_uv_installed; then
        if [[ "$OS" == "Linux" ]] && no_admin_mode && ! command -v python3 > /dev/null 2>&1; then
            uv python install 3.12 || log "uv could not preinstall Python 3.12; continuing with automatic Python downloads." "WARNING"
        fi

        if ! install_python_requirements_tools "uv"; then
            log "One or more Python tools from requirements.txt failed to install via uv." "ERROR"
            return 1
        fi
        add_to_path "$HOME/.local/bin" "Python/uv tools"

        # ipykernel is a library without its own executable, so it cannot be
        # installed as a standalone uv tool. Inject it into the IPython tool
        # environment and register that interpreter as a user kernel.
        local uv_tool_root ipython_python
        uv_tool_root="$(uv tool dir)" || {
            log "Failed to determine uv tool directory." "ERROR"
            return 1
        }
        ipython_python="${uv_tool_root}/ipython/bin/python3"
        if [[ ! -x "$ipython_python" ]] || ! "$ipython_python" -c 'import ipykernel' > /dev/null 2>&1; then
            log "Adding ipykernel to the uv-managed IPython environment..." "INFO"
            if ! uv tool install --force ipython --with ipykernel; then
                log "Failed to install ipython with ipykernel." "ERROR"
                return 1
            fi
        fi
        if [[ -x "$ipython_python" ]]; then
            "$ipython_python" -m ipykernel install --user --name uv-ipython --display-name "Python (uv IPython)" ||
                log "Failed to register uv-ipython Jupyter kernel." "WARNING"
        fi

        log "Python tools installed successfully via uv." "SUCCESS"
        return 0
    fi

    if [[ "$OS" == "Linux" ]] && no_admin_mode; then
        log "NO_ADMIN=true and uv could not be installed; skipping Python tools." "ERROR"
        return 1
    fi

    if [[ "$OS" == "Darwin" ]]; then
        install_packages "python3" "pipx"
    elif [[ "$DISTRO" == "arch" ]]; then
        install_packages "python" "python-pip" "python-pipx"
    else
        install_packages "python3" "python3-pip" "pipx"
    fi

    if ! command -v pipx > /dev/null 2>&1; then
        log "Neither uv nor pipx is available to install Python tools." "ERROR"
        return 1
    fi

    if ! install_python_requirements_tools "pipx"; then
        log "One or more Python tools from requirements.txt failed to install via pipx." "ERROR"
        return 1
    fi

    local python_bin_dir
    python_bin_dir="$(python3 -m site --user-base)/bin"
    add_to_path "$python_bin_dir" "Python binaries (pipx)"
    log "Python packages installed successfully via pipx." "SUCCESS"
}

# Linuxbrew R is built with Homebrew GCC, but its Makeconf names plain gcc/g++,
# which resolve to the host compiler when packages are built. An older host GCC
# cannot compile R's headers (Debian bookworm's GCC 12 rejects R >= 4.6's C23
# `enum : int`), so point R package builds at Homebrew GCC via ~/.R/Makevars.
# A Makevars the user wrote by hand is left alone.
configure_r_brew_compiler() {
    local makevars="$HOME/.R/Makevars"
    local marker="# Managed by GNU_files install_r_support"
    local brew_gcc brew_gxx
    brew_gcc="$(find "$(brew --prefix gcc 2> /dev/null)/bin" -maxdepth 1 -name 'gcc-[0-9]*' 2> /dev/null | sort -V | tail -n 1)"
    if [[ -z "$brew_gcc" ]]; then
        log "Homebrew GCC not found; R packages will build with the host compiler." "WARNING"
        return 0
    fi
    brew_gxx="${brew_gcc%/gcc-*}/g++-${brew_gcc##*/gcc-}"
    if [[ -s "$makevars" ]] && [[ "$(head -n 1 "$makevars")" != "$marker" ]]; then
        log "Keeping existing $makevars; set CC=$brew_gcc there if R packages fail to compile." "WARNING"
        return 0
    fi
    mkdir -p "$HOME/.R"
    printf '%s\nCC=%s\nCXX=%s\nCXX11=%s\nCXX14=%s\nCXX17=%s\nCXX20=%s\n' \
        "$marker" "$brew_gcc" "$brew_gxx" "$brew_gxx" "$brew_gxx" "$brew_gxx" "$brew_gxx" > "$makevars"
    log "Using Homebrew compiler $brew_gcc for R package builds ($makevars)."
}

install_r_support() {
    log "Installing R tools for ESS..."
    local r_available=false
    local using_linuxbrew=false

    # On Linux with admin rights, prefer distro R so Debian/Ubuntu can install
    # prebuilt Posit P3M binaries instead of pouring Linuxbrew's full toolchain
    # and compiling languageserver from source. Use Linuxbrew R under NO_ADMIN
    # (or unsupported Linux distros).
    if [[ "$OS" == "Linux" ]] && { no_admin_mode || [[ "$DISTRO" != "debian" && "$DISTRO" != "arch" ]]; }; then
        if is_installed "brew"; then
            using_linuxbrew=true
            log "Installing R via Homebrew/Linuxbrew..."
            # languageserver's deps fs and xml2 link libuv and libxml2. Install R and
            # both native deps in a single Homebrew call.
            brew install r libuv libxml2 || log "Error installing R/libuv/libxml2 via Homebrew." "WARNING"
        elif no_admin_mode; then
            log "NO_ADMIN=true and Homebrew is not available: skipping system R installation." "WARNING"
            log "Install Linuxbrew R first, then rerun this target to configure languageserver in your user library." "WARNING"
        fi
    elif [[ "$OS" == "Darwin" ]]; then
        install_packages "r"
    elif [[ "$DISTRO" == "arch" ]]; then
        # Arch: r package includes development files
        install_packages "r" "curl" "openssl" "libxml2"
    else
        # Debian/Ubuntu
        install_packages "r-base" "r-base-dev" "libcurl4-openssl-dev" "libssl-dev" "libxml2-dev"
    fi

    if command -v Rscript > /dev/null 2>&1; then
        log "Ensuring the R languageserver package is installed..."
        if [[ "$using_linuxbrew" == "true" ]]; then
            configure_r_brew_compiler
            local brew_prefix
            brew_prefix="$(brew --prefix)"
            export PKG_CONFIG_PATH="$(brew --prefix libxml2)/lib/pkgconfig:$brew_prefix/lib/pkgconfig:$brew_prefix/share/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
        fi

        # Parallelize R package compilation across independent packages (Ncpus)
        # and within large C/C++ packages like stringi/fs/xml2 (MAKEFLAGS).
        local ncpus r_ncpus make_jobs
        ncpus="$(get_nproc)"
        r_ncpus="$ncpus"
        make_jobs=1
        if ((ncpus >= 4)); then
            r_ncpus=$((ncpus / 2))
            ((r_ncpus > 4)) && r_ncpus=4
            make_jobs=$((ncpus / r_ncpus))
            ((make_jobs > 4)) && make_jobs=4
        fi

        # On Debian/Ubuntu with distro R (non-Linuxbrew), try Posit Public Package
        # Manager prebuilt binaries first, falling back to CRAN source.
        local r_repos='c("https://cloud.r-project.org")'
        if [[ "$DISTRO" == "debian" && "$using_linuxbrew" != "true" && -r /etc/os-release ]]; then
            local codename
            codename="$(sed -n 's/^VERSION_CODENAME=//p' /etc/os-release | tr -d '"' | head -n 1)"
            if [[ -n "$codename" ]]; then
                r_repos="c(\"https://packagemanager.posit.co/cran/__linux__/${codename}/latest\", \"https://cloud.r-project.org\")"
            fi
        fi

        # Create user library, register it on .libPaths() for this session (R
        # omits R_LIBS_USER from .libPaths() when the dir did not exist at
        # startup), set HTTPUserAgent so Posit P3M serves binaries when
        # available, install languageserver in parallel if missing, and verify
        # it actually loads (install.packages() only warns on build errors).
        # For distro R on Linux, keep /usr/bin ahead of Linuxbrew so system gcc
        # uses matching system binutils rather than Linuxbrew's newer-glibc `as`.
        local r_path="$PATH"
        if [[ "$OS" == "Linux" && "$using_linuxbrew" != "true" ]]; then
            r_path="/usr/bin:/bin:$PATH"
        fi
        if PATH="$r_path" MAKEFLAGS="${MAKEFLAGS:-"-j${make_jobs}"}" Rscript -e "
            options(HTTPUserAgent = sprintf('R/%s R (%s)', getRversion(), paste(getRversion(), R.version['platform'], R.version['arch'], R.version['os'])))
            lib <- Sys.getenv('R_LIBS_USER')
            dir.create(lib, showWarnings = FALSE, recursive = TRUE)
            .libPaths(unique(c(lib, .libPaths())))
            if (!requireNamespace('languageserver', quietly = TRUE)) {
                install.packages('languageserver', repos = ${r_repos}, lib = lib, Ncpus = ${r_ncpus}L)
            }
            quit(status = if (requireNamespace('languageserver', quietly = TRUE)) 0L else 1L)
        "; then
            r_available=true
        else
            log "R is installed, but the languageserver package failed to install (see the compiler output above)." "ERROR"
            return 1
        fi
    else
        if [[ "$OS" == "Linux" ]] && no_admin_mode && ! is_installed "brew"; then
            log "R support partially configured: user-library setup was skipped because no usable R installation is available in user space yet." "WARNING"
            return 0
        fi
        log "Rscript not found on PATH after R installation." "ERROR"
        return 1
    fi

    if [[ "$r_available" == "true" ]]; then
        log "R support installed/configured successfully." "SUCCESS"
    fi
}

install_c_cpp_prereqs() {
    log "Installing C/C++ prerequisites..."
    if is_installed "brew"; then
        log "Installing C/C++ tools via Homebrew..."
        brew bundle --file="$GNU_DIR/brewfiles/Brewfile.c_cpp" || log "Error with Brewfile.c_cpp" "WARNING"

        # Add LLVM to PATH for clangd, clang-format, etc.
        local LLVM_BIN_DIR
        LLVM_BIN_DIR="$(brew --prefix llvm)/bin"
        if [[ -d "$LLVM_BIN_DIR" ]]; then
            export PATH="$LLVM_BIN_DIR:$PATH"
            add_to_path "$LLVM_BIN_DIR" "LLVM/Clang (C++ toolchain)"
        fi
    else
        # Fallback for systems without brew
        install_packages "llvm"
    fi
    log "C/C++ prerequisites installed successfully." "SUCCESS"
}

install_sql_tools() {
    log "Installing SQL tools..."

    local GO_BIN_DIR="$HOME/go/bin"

    # Install Go (required for sqls)
    if is_installed "brew"; then
        log "Installing Go via Homebrew..."
        brew bundle --file="$GNU_DIR/brewfiles/Brewfile.sql" || log "Error with Brewfile.sql" "WARNING"
    else
        # Fallback if brew is not available
        install_packages "golang-go"
    fi

    # Ensure Go bin is in PATH for current session
    export PATH="$GO_BIN_DIR:$PATH"

    # Install sqls language server
    if ! is_installed "sqls"; then
        log "Installing sqls language server via go install..."
        go install github.com/sqls-server/sqls@latest || log "Error installing sqls via go." "WARNING"
    else
        log "sqls is already installed. Skipping."
    fi

    # Configure PATH for Go binaries
    add_to_path "$GO_BIN_DIR" "Go binaries (sqls)"

    log "SQL tools setup complete!" "SUCCESS"
}

install_js_tools() {
    log "Installing JavaScript tools..."

    # Install nvm, bun, pnpm via Homebrew
    if is_installed "brew"; then
        log "Installing JavaScript tools via Homebrew..."
        if brew help trust &> /dev/null; then
            log "Trusting the reviewed Bun formula..."
            brew trust --formula oven-sh/bun/bun || {
                log "Error trusting oven-sh/bun/bun." "ERROR"
                return 1
            }
        fi
        brew bundle --file="$GNU_DIR/brewfiles/Brewfile.javascript" || log "Error with Brewfile.javascript" "WARNING"
    else
        log "Homebrew not found. Please install Homebrew first." "WARNING"
    fi

    # JavaScript language servers and tools (batched into one npm call)
    local js_packages=(
        "import-js"
        "typescript"
        "typescript-language-server"
        "prettier"
        "eslint"
        "vscode-langservers-extracted"
    )

    log "Installing JavaScript npm packages: ${js_packages[*]}..."
    npm_install_global "${js_packages[@]}"

    # JS DAP setup (vscode-js-debug)
    log "Setting up JavaScript DAP (vscode-js-debug)..."
    if ! [ -d "$HOME/.emacs.d/.extension/vscode-js-debug" ]; then
        log "JavaScript DAP will be automatically installed via dap-node-setup in Spacemacs."
        log "You can also manually run 'M-x dap-node-setup' within Emacs."
    fi

    log "JavaScript tools installed successfully." "SUCCESS"
}

install_html_css_support() {
    log "HTML and CSS language servers are handled by vscode-langservers-extracted in the JS layer."
}

install_docker_support() {
    log "Installing Docker and tools..."
    if is_installed "brew"; then
        log "Installing Docker tools via Homebrew..."
        brew bundle --file="$GNU_DIR/brewfiles/Brewfile.docker" || log "Error with Brewfile.docker" "WARNING"
    else
        # Fallback for systems without brew
        install_packages "docker"
    fi
    $NODE_CMD install -g dockerfile-language-server-nodejs || log "Error installing dockerfile-language-server." "WARNING"
}

install_kubernetes_support() {
    log "Installing Kubernetes tools..."
    if is_installed "brew"; then
        log "Installing Kubernetes tools via Homebrew..."
        brew bundle --file="$GNU_DIR/brewfiles/Brewfile.kubernetes" || log "Error with Brewfile.kubernetes" "WARNING"
    else
        # Fallback for systems without brew
        install_packages "kubectl"
        log "ArgoCD CLI requires Homebrew or manual install on non-brew systems." "WARNING"
    fi
    log "Kubernetes tools installed successfully." "SUCCESS"
}

install_ocaml_support() {
    log "Installing OCaml and opam..."
    # Ensure opam is present (install_ocaml_toolchain.sh builds the pinned compiler switch)
    if is_installed "brew"; then
        log "Installing opam via Homebrew..."
        brew bundle --file="$GNU_DIR/brewfiles/Brewfile.ocaml" || log "Error with Brewfile.ocaml" "WARNING"
    else
        # Fallback for systems without brew
        install_packages "opam"
    fi

    "$GNU_DIR/install_ocaml_toolchain.sh" || return 1

    eval "$(opam env)"
    add_to_shell_rc 'eval "$(opam env)"' "opam"

    log "OCaml support installed successfully." "SUCCESS"
}

install_terraform_support() {
    log "Installing Terraform..."

    if [[ "$DISTRO" == "arch" ]]; then
        # Arch: terraform is in official repos, terraform-ls is in AUR
        log "Installing Terraform for Arch..."
        install_packages "terraform" "ansible" "jq"
        install_aur_packages "terraform-ls"

        # Cloud provider CLIs via Brewfile (Linuxbrew)
        if is_installed "brew" && [[ -f "$GNU_DIR/brewfiles/Brewfile.terraform" ]]; then
            log "Installing cloud provider CLIs via Linuxbrew..."
            brew bundle --file="$GNU_DIR/brewfiles/Brewfile.terraform" || log "Error with Brewfile.terraform" "WARNING"
        fi

    elif [[ $OS == "Linux" ]]; then
        # Debian/Ubuntu: prefer Homebrew (no sudo needed) over HashiCorp apt repo
        if is_installed "brew"; then
            log "Installing Terraform tools via Linuxbrew (no sudo required)..."
            brew tap hashicorp/tap || log "Error adding hashicorp/tap." "WARNING"
            if brew help trust &> /dev/null; then
                log "Trusting the reviewed HashiCorp Terraform formula..."
                brew trust --formula hashicorp/tap/terraform || {
                    log "Error trusting hashicorp/tap/terraform." "ERROR"
                    return 1
                }
            fi
            brew install hashicorp/tap/terraform hashicorp/tap/terraform-ls ansible jq ||
                log "Error installing terraform/terraform-ls/ansible/jq via Linuxbrew." "WARNING"

            # Cloud provider CLIs via Brewfile
            if [[ -f "$GNU_DIR/brewfiles/Brewfile.terraform" ]]; then
                log "Installing cloud provider CLIs via Linuxbrew..."
                brew bundle --file="$GNU_DIR/brewfiles/Brewfile.terraform" || log "Error with Brewfile.terraform" "WARNING"
            fi
        else
            # Fallback: HashiCorp apt repo (requires sudo)
            if [[ "$NO_ADMIN" == "true" ]]; then
                log "NO_ADMIN=true: skipping Terraform apt-repo fallback because it requires system changes." "WARNING"
                return 0
            fi
            log "Homebrew not found, falling back to HashiCorp apt repo (requires sudo)..." "WARNING"
            if [[ ! -f /usr/share/keyrings/hashicorp-archive-keyring.gpg ]]; then
                log "Adding HashiCorp GPG key..."
                wget -qO- https://apt.releases.hashicorp.com/gpg | gpg --dearmor | sudo tee /usr/share/keyrings/hashicorp-archive-keyring.gpg > /dev/null
            fi
            DISTRO_CODENAME=$(grep -oP '(?<=VERSION_CODENAME=).+' /etc/os-release || echo "bookworm")
            if ! grep -q "https://apt.releases.hashicorp.com" /etc/apt/sources.list.d/hashicorp.list 2> /dev/null; then
                log "Adding HashiCorp apt repository for $DISTRO_CODENAME..."
                echo "deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $DISTRO_CODENAME main" |
                    sudo tee /etc/apt/sources.list.d/hashicorp.list > /dev/null
            fi

            sudo apt-get update -qq
            _PACKAGES_UPDATED=true
            install_packages "terraform" "terraform-ls" "ansible" "jq"
        fi

    elif [[ $OS == "Darwin" ]]; then
        log "Adding HashiCorp tap to Homebrew..."
        brew tap hashicorp/tap || log "Error adding hashicorp/tap." "WARNING"

        # Homebrew 5 requires third-party tap content to be trusted. Scope the
        # trust grant to the one reviewed formula instead of trusting every
        # current and future formula in the tap or disabling trust checks.
        if brew help trust &> /dev/null; then
            log "Trusting the reviewed HashiCorp Terraform formula..."
            brew trust --formula hashicorp/tap/terraform || {
                log "Error trusting hashicorp/tap/terraform." "ERROR"
                return 1
            }
        fi

        install_packages "terraform" "terraform-ls" "ansible" "jq"

        # Cloud provider CLIs via Brewfile
        if [[ -f "$GNU_DIR/brewfiles/Brewfile.terraform" ]]; then
            log "Installing cloud provider CLIs..."
            brew bundle --file="$GNU_DIR/brewfiles/Brewfile.terraform" || log "Error with Brewfile.terraform" "WARNING"
        fi
    fi
}

install_cargo_outdated_release() {
    local dest_dir="$1"
    local target_arch target_triple version expected_sha256 actual_sha256 url tmp_dir

    # Load pinned version and per-platform SHA-256 digests from versions.conf.
    if [[ -f "$GNU_DIR/versions.conf" ]]; then
        # shellcheck source=versions.conf
        source "$GNU_DIR/versions.conf"
    fi
    version="${CARGO_OUTDATED_VERSION:-}"
    [[ -n "$version" ]] || return 1

    case "$(uname -m)" in
        x86_64 | amd64) target_arch="x86_64" ;;
        aarch64 | arm64) target_arch="aarch64" ;;
        *) return 1 ;;
    esac

    if [[ "$OS" == "Darwin" ]]; then
        target_triple="${target_arch}-apple-darwin"
        if [[ "$target_arch" == "aarch64" ]]; then
            expected_sha256="${CARGO_OUTDATED_SHA256_MACOS_ARM64:-}"
        else
            expected_sha256="${CARGO_OUTDATED_SHA256_MACOS_X86_64:-}"
        fi
    else
        target_triple="${target_arch}-unknown-linux-musl"
        if [[ "$target_arch" == "aarch64" ]]; then
            expected_sha256="${CARGO_OUTDATED_SHA256_LINUX_AARCH64:-}"
        else
            expected_sha256="${CARGO_OUTDATED_SHA256_LINUX_X86_64:-}"
        fi
    fi

    if [[ -z "$expected_sha256" ]]; then
        log "No pinned SHA-256 digest for cargo-outdated (${target_triple}); falling back to cargo install." "WARNING"
        return 1
    fi

    url="https://github.com/kbknapp/cargo-outdated/releases/download/v${version}/cargo-outdated-${version}-${target_triple}.tar.gz"
    tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/cargo-outdated.XXXXXX")"
    if ! curl -fsSL --retry 2 --retry-delay 3 "$url" -o "$tmp_dir/cargo-outdated.tar.gz"; then
        rm -rf "$tmp_dir"
        return 1
    fi

    if command -v sha256sum > /dev/null 2>&1; then
        actual_sha256="$(sha256sum "$tmp_dir/cargo-outdated.tar.gz" | awk '{print $1}')"
    else
        actual_sha256="$(shasum -a 256 "$tmp_dir/cargo-outdated.tar.gz" | awk '{print $1}')"
    fi
    if [[ "$actual_sha256" != "$expected_sha256" ]]; then
        log "SHA-256 mismatch for cargo-outdated v${version} (${target_triple}): got ${actual_sha256}, expected ${expected_sha256}" "WARNING"
        rm -rf "$tmp_dir"
        return 1
    fi

    if ! tar -xzf "$tmp_dir/cargo-outdated.tar.gz" -C "$tmp_dir" cargo-outdated; then
        rm -rf "$tmp_dir"
        return 1
    fi

    mkdir -p "$dest_dir"
    mv "$tmp_dir/cargo-outdated" "$dest_dir/cargo-outdated"
    chmod +x "$dest_dir/cargo-outdated"
    rm -rf "$tmp_dir"

    if ! "$dest_dir/cargo-outdated" --version > /dev/null 2>&1; then
        rm -f "$dest_dir/cargo-outdated"
        return 1
    fi
    log "cargo-outdated v${version} installed from SHA-256 verified prebuilt release." "SUCCESS"
}

install_rust_support() {
    log "Installing Rust development tools..."

    local CARGO_BIN_DIR="$HOME/.cargo/bin"

    # Ensure cargo/rustup bin dir is in PATH before checking availability.
    export PATH="$CARGO_BIN_DIR:$PATH"

    # Install rustup (Rust toolchain manager).
    # Check PATH directly rather than `is_installed`, because Homebrew's
    # keg-only `rustup` formula satisfies `brew list --versions rustup` without
    # putting `rustup` on PATH.
    if ! command -v rustup > /dev/null 2>&1; then
        log "Installing rustup (Rust toolchain manager)..."
        # Download first instead of piping into sh: a failed curl in a pipe
        # still lets sh exit 0 on empty input, which reported success and
        # only failed later with "rustup not found".
        local rustup_init
        rustup_init="$(mktemp "${TMPDIR:-/tmp}/rustup-init.XXXXXX")"
        if ! curl --proto '=https' --tlsv1.2 -fsSL --retry 3 --retry-delay 5 \
            -o "$rustup_init" https://sh.rustup.rs ||
            ! sh "$rustup_init" -y --default-toolchain stable --component rust-analyzer,rustfmt,clippy; then
            rm -f "$rustup_init"
            log "rustup installation failed." "ERROR"
            return 1
        fi
        rm -f "$rustup_init"

        # Source cargo environment for current session
        # shellcheck disable=SC1091
        [ -f "$HOME/.cargo/env" ] && source "$HOME/.cargo/env"

        log "rustup installed successfully." "SUCCESS"
    else
        log "rustup is already installed."
    fi

    # Install stable Rust toolchain and essential components in one component call
    if command -v rustup > /dev/null 2>&1; then
        log "Ensuring Rust stable toolchain and components..."
        rustup install stable || return 1
        rustup default stable || return 1
        rustup component add rust-analyzer rustfmt clippy || return 1
        log "Rust toolchain and components installed successfully." "SUCCESS"
    else
        log "rustup not found. Cannot install Rust components." "ERROR"
        return 1
    fi

    # Ensure cargo is available
    if ! command -v cargo > /dev/null 2>&1; then
        log "Cargo not found after rustup installation. Please restart your shell." "WARNING"
        return 1
    fi

    # Install cargo extensions: prefer prebuilt Homebrew bottles (seconds vs
    # 8+ minutes compiling cargo + OpenSSL from source), then prebuilt GitHub
    # release for cargo-outdated, falling back to `cargo install --locked`.
    local need_edit=false
    local need_outdated=false
    command -v cargo-upgrade > /dev/null 2>&1 || need_edit=true
    command -v cargo-outdated > /dev/null 2>&1 || need_outdated=true

    if [[ ("$need_edit" == "true" || "$need_outdated" == "true") && "${MACOS_CI:-false}" != "true" ]] && command -v brew > /dev/null 2>&1; then
        local brew_cargo_tools=()
        [[ "$need_edit" == "true" ]] && brew_cargo_tools+=(cargo-edit)
        [[ "$need_outdated" == "true" ]] && brew_cargo_tools+=(cargo-outdated)
        log "Installing prebuilt Cargo extensions via Homebrew (${brew_cargo_tools[*]})..."
        brew install "${brew_cargo_tools[@]}" || log "Homebrew install of ${brew_cargo_tools[*]} failed; falling back." "WARNING"
        hash -r 2> /dev/null || true
        command -v cargo-upgrade > /dev/null 2>&1 && need_edit=false
        command -v cargo-outdated > /dev/null 2>&1 && need_outdated=false
    fi

    if [[ "$need_edit" == "true" ]]; then
        log "Installing cargo-edit (add/remove dependencies)..."
        cargo install --locked cargo-edit || {
            log "Failed to install required cargo-edit tools." "ERROR"
            return 1
        }
    fi

    if [[ "$need_outdated" == "true" ]]; then
        log "Installing cargo-outdated (check for outdated dependencies)..."
        if ! install_cargo_outdated_release "$CARGO_BIN_DIR"; then
            # Its current openssl-sys dependency does not support Homebrew's default
            # OpenSSL 4. Use the upstream-supported vendored feature for this tool only;
            # do not downgrade system SSL or change global native-library settings.
            cargo install --locked cargo-outdated --features vendored-openssl || {
                log "Failed to install required cargo-outdated." "ERROR"
                return 1
            }
        fi
    fi

    if ! cargo upgrade --help > /dev/null 2>&1 || ! cargo outdated --version > /dev/null 2>&1; then
        log "Rust Cargo extensions did not pass their installed-command checks." "ERROR"
        return 1
    fi

    # Install debugger support
    if [[ "$OS" == "Darwin" ]]; then
        log "LLDB debugger is available via Xcode Command Line Tools (already installed)."
    else
        log "Installing LLDB debugger for DAP support..."
        install_packages "lldb"
    fi

    # Configure PATH for cargo binaries
    add_to_path "$CARGO_BIN_DIR" "Rust cargo binaries"

    log "Rust development environment setup complete!" "SUCCESS"
}

find_sourcekit_lsp() {
    if command -v sourcekit-lsp > /dev/null 2>&1; then
        command -v sourcekit-lsp
        return 0
    fi

    if [[ "$OS" == "Darwin" ]]; then
        local xcode_sourcekit="/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/sourcekit-lsp"
        if [[ -x "$xcode_sourcekit" ]]; then
            echo "$xcode_sourcekit"
            return 0
        fi
    fi

    if is_installed "brew"; then
        local swift_prefix
        swift_prefix="$(brew --prefix swift 2> /dev/null || true)"
        if [[ -n "$swift_prefix" ]]; then
            for candidate in \
                "$swift_prefix/usr/bin/sourcekit-lsp" \
                "$swift_prefix/bin/sourcekit-lsp" \
                "$swift_prefix"/Swift-*.xctoolchain/usr/bin/sourcekit-lsp; do
                if [[ -x "$candidate" ]]; then
                    echo "$candidate"
                    return 0
                fi
            done
        fi
    fi

    for candidate in \
        "$HOME/.swiftly/bin/sourcekit-lsp" \
        "$HOME/.swiftly/toolchains"/*/usr/bin/sourcekit-lsp \
        "$HOME/.local/share/swiftly/bin/sourcekit-lsp" \
        "$HOME/.local/share/swiftly/toolchains"/*/usr/bin/sourcekit-lsp; do
        if [[ -x "$candidate" ]]; then
            echo "$candidate"
            return 0
        fi
    done

    return 1
}

install_swiftly_linux() {
    if is_installed "swiftly"; then
        log "swiftly is already installed."
        return 0
    fi

    log "Installing Swift via Swiftly (user-local Linux toolchain installer)..."
    local tmp_dir
    tmp_dir=$(mktemp -d)
    (
        cd "$tmp_dir" || exit 1
        curl -fL -O "https://download.swift.org/swiftly/linux/swiftly-$(uname -m).tar.gz" &&
            tar zxf "swiftly-$(uname -m).tar.gz" &&
            ./swiftly init --quiet-shell-followup
    ) || {
        rm -rf "$tmp_dir"
        log "Failed to install Swiftly." "ERROR"
        return 1
    }
    rm -rf "$tmp_dir"

    if [[ -f "${SWIFTLY_HOME_DIR:-$HOME/.local/share/swiftly}/env.sh" ]]; then
        # shellcheck disable=SC1090,SC1091
        . "${SWIFTLY_HOME_DIR:-$HOME/.local/share/swiftly}/env.sh"
    fi
    add_to_shell_rc '. "${SWIFTLY_HOME_DIR:-$HOME/.local/share/swiftly}/env.sh"' "Swiftly"
    log "Swiftly installed successfully." "SUCCESS"
}

install_swift_support() {
    log "Installing Swift development tools..."

    if [[ "$OS" == "Darwin" ]]; then
        if xcrun --find swift > /dev/null 2>&1; then
            log "Swift is available through Xcode/Xcode Command Line Tools."
        elif is_installed "brew"; then
            log "Swift was not found via xcrun; installing Swift via Homebrew..."
            brew bundle --file="$GNU_DIR/brewfiles/Brewfile.swift" || log "Error with Brewfile.swift" "WARNING"
        else
            log "Swift not found. Install Xcode/Xcode Command Line Tools or Homebrew Swift." "WARNING"
        fi
    elif [[ "$OS" == "Linux" ]]; then
        if is_installed "brew"; then
            log "Installing Swift via Homebrew/Linuxbrew..."
            brew bundle --file="$GNU_DIR/brewfiles/Brewfile.swift" || log "Error with Brewfile.swift" "WARNING"
        else
            install_swiftly_linux || return 1
        fi
    fi

    if is_installed "brew"; then
        local swift_prefix
        swift_prefix="$(brew --prefix swift 2> /dev/null || true)"
        if [[ -n "$swift_prefix" ]]; then
            for bin_dir in \
                "$swift_prefix/usr/bin" \
                "$swift_prefix/bin" \
                "$swift_prefix"/Swift-*.xctoolchain/usr/bin; do
                if [[ -d "$bin_dir" ]]; then
                    export PATH="$bin_dir:$PATH"
                    add_to_path "$bin_dir" "Swift toolchain"
                fi
            done
        fi
    fi

    if [[ -f "${SWIFTLY_HOME_DIR:-$HOME/.local/share/swiftly}/env.sh" ]]; then
        # shellcheck disable=SC1090,SC1091
        . "${SWIFTLY_HOME_DIR:-$HOME/.local/share/swiftly}/env.sh"
    elif [[ -f "${SWIFTLY_HOME_DIR:-$HOME/.swiftly}/env.sh" ]]; then
        # shellcheck disable=SC1090,SC1091
        . "${SWIFTLY_HOME_DIR:-$HOME/.swiftly}/env.sh"
    fi

    if command -v swift > /dev/null 2>&1 || xcrun --find swift > /dev/null 2>&1; then
        log "Swift executable is available." "SUCCESS"
    else
        log "Swift executable was not found after installation attempt." "WARNING"
    fi

    local sourcekit_path
    sourcekit_path="$(find_sourcekit_lsp || true)"
    if [[ -n "$sourcekit_path" ]]; then
        log "sourcekit-lsp found at $sourcekit_path" "SUCCESS"
    else
        log "sourcekit-lsp was not found; Spacemacs LSP features need SourceKit-LSP from Xcode, Swiftly, or Homebrew Swift." "WARNING"
    fi

    log "Swift development tools setup complete." "SUCCESS"
}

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
    if [ -f "$HOME/.config/starship.toml" ] && [ ! -L "$HOME/.config/starship.toml" ]; then
        log "Existing starship.toml found. Backing up..."
        mv "$HOME/.config/starship.toml" "$HOME/.config/starship.toml.bak.$(date +%Y%m%d%H%M%S)"
    fi
    ln -sf "$GNU_DIR/starship.toml" "$HOME/.config/starship.toml"
    log "Symlinked Starship config."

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
            ln -sf "$GNU_DIR/.blerc" "$HOME/.blerc"
            log "Symlinked blesh config (.blerc)."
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

install_spacemacs_dotfile() {
    install_dotfile_link "$GNU_DIR/.spacemacs" "$HOME/.spacemacs"
}

install_editor_symlinks() {
    install_dotfile_link "$GNU_DIR/.vimrc" "$HOME/.vimrc" || return 1
    install_spacemacs_dotfile
}

install_python_env() {
    log "Installing Python environment manager (uv)..."

    if is_installed "uv"; then
        if command -v brew > /dev/null 2>&1 && brew list --formula uv > /dev/null 2>&1; then
            log "uv already installed; updates are managed by Homebrew."
        elif [[ "${CI:-false}" != "true" ]]; then
            log "uv already installed, updating..."
            uv self update || log "Failed to update uv." "WARNING"
        fi
    else
        ensure_uv_installed || return 1
        log "uv installed successfully." "SUCCESS"
    fi

    # Install global tools via uv
    log "Installing global Python tools via uv..."
    command -v ipython > /dev/null 2>&1 ||
        uv tool install ipython --with ipykernel || log "Failed to install ipython." "WARNING"
    command -v jupyter-lab > /dev/null 2>&1 ||
        uv tool install jupyterlab || log "Failed to install jupyterlab." "WARNING"

    log "Python environment setup complete." "SUCCESS"
}

install_editor_prereqs() {
    log "Installing editor fonts, all-the-icons fonts, and vim-plug..."

    local need_fc_cache=false

    # 1. Create the OS font destination before copying and fail on any missing
    # source, copy error, or byte mismatch; warnings must not hide absent fonts.
    python3 "$GNU_DIR/bundled_fonts.py" install || return 1
    if [[ "$OS" != "Darwin" ]]; then
        need_fc_cache=true
    fi

    # 2. Install all-the-icons fonts for Spacemacs/Emacs (best-effort).
    # This complements the vendored terminal/editor fonts above.
    install_all_the_icons_fonts

    # 3. Install vim-plug
    local vim_plug_file="$HOME/.vim/autoload/plug.vim"
    if [[ ! -f "$vim_plug_file" ]]; then
        log "Installing vim-plug..."
        curl -fLo "$vim_plug_file" --create-dirs \
            https://raw.githubusercontent.com/junegunn/vim-plug/master/plug.vim
    else
        log "vim-plug is already installed."
    fi

    # 4. Install Vim plugins
    if command -v vim &> /dev/null; then
        log "Installing Vim plugins..."
        # Silent Ex mode with stdin closed: a vimrc error otherwise leaves Vim
        # waiting at a prompt with no terminal (a hung CI job).
        vim -Es -u "$HOME/.vimrc" -i NONE +PlugInstall +qall < /dev/null ||
            log "Vim plugin installation failed." "WARNING"
    else
        log "Vim is not installed. Skipping plugin installation." "WARNING"
    fi

    # 5. Install DejaVu Sans Mono for Powerline fonts (from vim-plug)
    local dejavu_dir="$HOME/.vim/plugged/fonts/DejaVuSansMono"
    if [[ -d "$dejavu_dir" ]]; then
        log "Installing DejaVu Sans Mono for Powerline fonts..."
        for font in "$dejavu_dir"/*.ttf "$dejavu_dir"/*.otf; do
            [[ -e "$font" ]] || continue
            if [[ "$OS" == "Darwin" ]]; then
                cp "$font" ~/Library/Fonts/
            else
                mkdir -p "$HOME/.fonts"
                cp "$font" "$HOME/.fonts/"
                need_fc_cache=true
            fi
        done
        log "DejaVu Sans Mono for Powerline fonts installed."
    else
        log "DejaVu Powerline font directory not found. Skipping."
    fi

    # 6. Rebuild font cache once (Linux only)
    if [[ "$need_fc_cache" == true ]]; then
        if command -v fc-cache &> /dev/null; then
            fc-cache -fv
        else
            log "fc-cache not found; skipping font cache refresh." "WARNING"
        fi
    fi
}

remove_codex_npm_shim() {
    if ! command -v npm &> /dev/null; then
        return 0
    fi

    # common_utils.sh exports npm_config_prefix on Linux to a script-local dir
    # ($HOME/.npm-global), but an npm-installed codex shim usually lives in
    # npm's *default* global prefix (the active nvm node, where an interactive
    # `npm install -g` lands). Query/uninstall against both prefixes so the
    # native binary always wins PATH resolution regardless of where the shim
    # was installed, then restore the script's override for later npm calls.
    local saved_npm_config_prefix="${npm_config_prefix-}"
    local saved_NPM_CONFIG_PREFIX="${NPM_CONFIG_PREFIX-}"
    local prefix
    for prefix in default "$saved_npm_config_prefix"; do
        case "$prefix" in
            default) unset npm_config_prefix NPM_CONFIG_PREFIX ;;
            "") continue ;;
            *) export npm_config_prefix="$prefix" ;;
        esac

        if npm list -g --depth=0 @openai/codex &> /dev/null; then
            log "Removing npm-installed @openai/codex so the native binary wins PATH resolution..."
            npm uninstall -g @openai/codex || log "Failed to remove npm-installed @openai/codex." "WARNING"
        fi
    done

    if [[ -n "$saved_npm_config_prefix" ]]; then
        export npm_config_prefix="$saved_npm_config_prefix"
    else
        unset npm_config_prefix
    fi
    [[ -n "$saved_NPM_CONFIG_PREFIX" ]] && export NPM_CONFIG_PREFIX="$saved_NPM_CONFIG_PREFIX"
}

codex_remote_control_enabled() {
    local settings="$HOME/.codex/app-server-daemon/settings.json"

    [[ -f "$settings" ]] || return 1
    grep -q '"remoteControlEnabled"[[:space:]]*:[[:space:]]*true' "$settings"
}

restart_codex_app_server_daemon() {
    command -v codex &> /dev/null || return 0
    codex_remote_control_enabled || return 0

    # The installer swaps ~/.codex/packages/standalone/current out from under any
    # running app-server, leaving a daemon on the old binary still holding the
    # control socket. Worse, an IDE/SSH `codex app-server proxy` spawns its own
    # app-server *without* --remote-control whenever it reaches a free socket
    # first, and that squatter makes `codex remote-control start` fail for good.
    # Clear both (plus the updater loop, which outlives `remote-control stop`),
    # then reclaim the socket with a remote-control-enabled daemon.
    log "Restarting the Codex app-server daemon on the freshly installed binary..."
    codex remote-control stop &> /dev/null || true
    pkill -f 'codex .*app-server --listen' 2> /dev/null || true
    pkill -f 'app-server daemon pid-update-loop' 2> /dev/null || true
    sleep 1
    rm -f "$HOME/.codex/app-server-control/app-server-control.sock"
    rm -f "$HOME"/.codex/app-server-daemon/*.pid

    # A daemon restarted this abruptly can come up before its backend connection
    # re-registers, so the first start reports "the connection is errored". That
    # settles on its own; give it one retry before warning.
    local attempt
    for attempt in 1 2; do
        if codex remote-control start; then
            log "Codex remote-control daemon restarted." "SUCCESS"
            return 0
        fi
        [[ "$attempt" == 1 ]] && sleep 15
    done

    log "Failed to restart Codex remote control; run 'codex remote-control start' by hand." "WARNING"
}

install_codex_cli_native() {
    log "Installing Codex CLI via the official standalone installer..."

    local installer
    installer="$(mktemp "${TMPDIR:-/tmp}/codex-install.XXXXXX")"

    if ! curl -fsSL https://chatgpt.com/codex/install.sh -o "$installer"; then
        rm -f "$installer"
        log "Failed to download the official Codex standalone installer." "WARNING"
        return 1
    fi

    if ! CODEX_NON_INTERACTIVE=1 sh "$installer"; then
        rm -f "$installer"
        log "Codex CLI standalone installation failed." "WARNING"
        return 1
    fi
    rm -f "$installer"

    add_to_path "$HOME/.local/bin" "Local user binaries"
    remove_codex_npm_shim

    # Migrate older setups to one user-facing Codex installation. The copy
    # embedded in ChatGPT.app is app-owned and intentionally left untouched.
    # Never mutate host Homebrew in read-only macOS CI.
    if [[ "$OS" == "Darwin" && "${MACOS_CI:-false}" != "true" ]] && command -v brew &> /dev/null && brew list --cask codex &> /dev/null; then
        log "Removing the redundant Homebrew Codex cask; standalone Codex owns ~/.local/bin/codex..."
        brew uninstall --cask codex || log "Failed to remove the redundant Codex cask." "WARNING"
    fi

    if [[ -x "$HOME/.local/bin/codex" ]]; then
        log "Codex CLI $("$HOME/.local/bin/codex" --version) standalone install complete." "SUCCESS"
    else
        log "Codex CLI installer completed but ~/.local/bin/codex is unavailable." "WARNING"
        return 1
    fi

    restart_codex_app_server_daemon
}

install_codex_config() {
    # Merge the repo's base config into ~/.codex/config.toml (copy, not
    # symlink): repo-defined keys win, local-only keys and tables survive.
    log "Setting up Codex config..."
    mkdir -p "$HOME/.codex"
    if [[ -f "$GNU_DIR/.codex_config.toml" ]]; then
        local codex_target="$HOME/.codex/config.toml"
        local codex_config_os="${CODEX_CONFIG_OS:-$OS}"
        local codex_base codex_tmp
        codex_base="$(mktemp "$HOME/.codex/config.base.XXXXXX")"
        codex_tmp="$(mktemp "$HOME/.codex/config.toml.XXXXXX")"

        # Build the shared base config. Safari's MCP transport exists only on
        # macOS, so omit its table elsewhere rather than leaving Codex to spawn
        # a missing /usr/bin/safaridriver executable at startup.
        sed '/^\[projects\./,$d' "$GNU_DIR/.codex_config.toml" |
            awk -v install_safari="$([[ "$codex_config_os" == "Darwin" ]] && printf 1 || printf 0)" '
                $0 == "[mcp_servers.safari-mcp]" && !install_safari {
                    skip_safari = 1
                    next
                }
                skip_safari && /^\[/ { skip_safari = 0 }
                !skip_safari { print }
            ' > "$codex_base"

        local merge_args=()
        [[ "$codex_config_os" != "Darwin" ]] && merge_args+=(--drop mcp_servers.safari-mcp)
        local local_config="/dev/null"
        if [[ -s "$codex_target" ]]; then
            local_config="$codex_target"
        fi

        # Repo-defined keys (including the Safari MCP allowlist) replace stale
        # local values; local-only settings such as [projects.*] trust, Codex
        # app plugins, and model/approval overrides are preserved.
        if python3 "$GNU_DIR/bin/codex-config-merge" ${merge_args[@]+"${merge_args[@]}"} \
            "$codex_base" "$local_config" > "$codex_tmp"; then
            mv "$codex_tmp" "$codex_target"
            log "Merged Codex config (repo settings synced, local settings preserved)."
        else
            rm -f "$codex_tmp"
            log "Could not merge $codex_target; left it unchanged." "WARNING"
        fi
        rm -f "$codex_base"
    else
        log "Codex config not found at $GNU_DIR/.codex_config.toml" "WARNING"
    fi
    # Codex reads global instructions from ~/.codex/AGENTS.md; share the same
    # file Claude Code gets as ~/.claude/CLAUDE.md.
    local global_instructions="$GNU_DIR/.claude_global.md"
    local codex_agents="$HOME/.codex/AGENTS.md"
    # Retire the old ~/.codex/instructions.md link. It fed model_instructions_file,
    # which replaced Codex's built-in instructions instead of adding to them.
    # (.codex_instructions.md stays as a symlink to .claude_global.md so machines
    # whose config.toml still names that file keep working until they re-run this.)
    # Keep it while config.toml still names it (e.g. the merge was refused).
    if [[ -L "$HOME/.codex/instructions.md" ]] &&
        [[ "$(readlink "$HOME/.codex/instructions.md")" == "$GNU_DIR/"* ]] &&
        ! grep -Eq '^[[:space:]]*model_instructions_file[[:space:]]*=.*instructions\.md' \
            "$HOME/.codex/config.toml" 2> /dev/null; then
        rm -f "$HOME/.codex/instructions.md"
    fi
    if [[ ! -f "$global_instructions" ]]; then
        log "Global agent instructions not found at $global_instructions" "WARNING"
    elif [[ -s "$codex_agents" && ! -L "$codex_agents" ]]; then
        # Never clobber hand-written instructions.
        log "Keeping existing non-empty $codex_agents; not linking repo global instructions." "WARNING"
    else
        ln -sf "$global_instructions" "$codex_agents"
        log "Symlinked Codex global instructions (AGENTS.md)."
    fi
}

install_claude_safari_mcp() {
    # Register Apple's Safari MCP server (safaridriver --mcp) with Claude Code
    # and the Claude desktop app (Cowork), mirroring [mcp_servers.safari-mcp]
    # in .codex_config.toml. Both configs are JSON files that the apps rewrite
    # themselves, so merge one key in place rather than copying or symlinking.
    # macOS-only: /usr/bin/safaridriver does not exist elsewhere.
    local config_os="${CODEX_CONFIG_OS:-$OS}"
    if [[ "$config_os" != "Darwin" ]]; then
        log "Skipping Safari MCP registration for Claude (macOS only)."
        return 0
    fi
    if ! command -v python3 > /dev/null 2>&1; then
        log "python3 not found; cannot register Safari MCP for Claude." "WARNING"
        return 0
    fi
    log "Registering Safari MCP server with Claude Code and Claude Desktop..."
    local claude_code_config="${CLAUDE_CODE_USER_CONFIG:-$HOME/.claude.json}"
    local claude_desktop_config="${CLAUDE_DESKTOP_CONFIG:-$HOME/Library/Application Support/Claude/claude_desktop_config.json}"
    local claude_settings="${CLAUDE_SETTINGS:-$HOME/.claude/settings.json}"
    local safaridriver="${SAFARIDRIVER_BIN:-/usr/bin/safaridriver}"
    python3 - "$claude_code_config" "$claude_desktop_config" "$claude_settings" "$safaridriver" << 'PY'
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

claude_code_config, claude_desktop_config, claude_settings, safaridriver = map(Path, sys.argv[1:5])
SERVER = "safari-mcp"
COMMAND = "/usr/bin/safaridriver"
ARGS = ["--mcp"]
# Keep in sync with enabled_tools in .codex_config.toml (check_codex_config.sh).
ALLOWED = [
    "create_tab", "list_tabs", "switch_tab", "page_info", "get_page_content",
    "screenshot", "wait_for_navigation", "page_interactions", "close_tab",
]


def load(path):
    if not path.exists() or path.stat().st_size == 0:
        return {}
    return json.loads(path.read_text(encoding="utf-8"))


def save(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=path.name + ".")
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        json.dump(data, handle, indent=2)
        handle.write("\n")
    os.replace(tmp, path)


def register(path, entry, label):
    data = load(path)
    servers = data.setdefault("mcpServers", {})
    if servers.get(SERVER) == entry:
        print(f"{label}: {SERVER} already registered")
        return
    servers[SERVER] = entry
    save(path, data)
    print(f"{label}: registered {SERVER} in {path}")


# Claude Code stores user-scope MCP servers in ~/.claude.json (same as
# `claude mcp add --scope user`); Claude Desktop uses claude_desktop_config.json.
register(claude_code_config, {"type": "stdio", "command": COMMAND, "args": ARGS, "env": {}}, "Claude Code")
register(claude_desktop_config, {"command": COMMAND, "args": ARGS}, "Claude Desktop")


def list_tools():
    """Ask safaridriver --mcp for its tool names over stdio JSON-RPC."""
    if not safaridriver.exists():
        return None
    msgs = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
            "protocolVersion": "2025-06-18", "capabilities": {},
            "clientInfo": {"name": "devenv-install", "version": "0"}}},
        {"jsonrpc": "2.0", "method": "notifications/initialized"},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}},
    ]
    payload = "".join(json.dumps(m) + "\n" for m in msgs)
    try:
        proc = subprocess.run([str(safaridriver), *ARGS], input=payload, capture_output=True,
                              text=True, timeout=20)
    except (OSError, subprocess.TimeoutExpired):
        return None
    for line in proc.stdout.splitlines():
        try:
            msg = json.loads(line)
        except ValueError:
            continue
        if msg.get("id") == 2 and "result" in msg:
            return sorted(t["name"] for t in msg["result"].get("tools", []))
    return None


# Claude Code has no per-server enabled_tools; enforce the Codex allowlist by
# denying every other tool the server advertises (permissions.deny wins over
# allow). Tool names are discovered live so new safaridriver tools stay denied.
tools = list_tools()
if tools is None:
    print("WARNING: could not enumerate safaridriver --mcp tools; Claude Code deny-list not updated", file=sys.stderr)
    sys.exit(0)
prefix = f"mcp__{SERVER}__"
wanted_deny = sorted(prefix + t for t in tools if t not in ALLOWED)
wanted_allow = sorted(prefix + t for t in ALLOWED if t in tools)
settings = load(claude_settings)
perms = settings.setdefault("permissions", {})
deny = [d for d in perms.get("deny", []) if not d.startswith(prefix)] + wanted_deny
allow = [a for a in perms.get("allow", []) if not a.startswith(prefix)] + wanted_allow
changed = deny != perms.get("deny", []) or allow != perms.get("allow", [])
perms["deny"], perms["allow"] = deny, allow
if changed:
    save(claude_settings, settings)
    print(f"Claude Code: allow {len(wanted_allow)} / deny {len(wanted_deny)} {SERVER} tools in {claude_settings}")
else:
    print("Claude Code: safari-mcp tool permissions already current")
PY
}

# Remove a globally installed npm package from every prefix it may have landed
# in (Homebrew node, /usr/local, ~/.npm-global, each nvm version). Usage:
#   remove_legacy_npm_global_package <npm-package> <label> [override-prefix]
remove_legacy_npm_global_package() {
    local package="$1"
    local label="$2"
    local override_prefix="${3:-}"
    local prefix
    local prefixes=()

    if [[ -n "$override_prefix" ]]; then
        prefixes+=("$override_prefix")
    else
        prefixes=(
            "/opt/homebrew"
            "/usr/local"
            "$HOME/.npm-global"
        )

        if [[ -d "$HOME/.nvm/versions/node" ]]; then
            for prefix in "$HOME"/.nvm/versions/node/*; do
                [[ -d "$prefix" ]] && prefixes+=("$prefix")
            done
        fi
    fi

    for prefix in "${prefixes[@]}"; do
        if [[ ! -d "$prefix/lib/node_modules/$package" ]]; then
            continue
        fi

        log "Removing legacy npm-managed $label from $prefix..."
        if ! "$NODE_CMD" uninstall -g --prefix "$prefix" "$package"; then
            log "Failed to remove legacy $label from $prefix." "ERROR"
            return 1
        fi
    done
}

remove_legacy_opencode_npm_installations() {
    remove_legacy_npm_global_package opencode-ai OpenCode "${OPENCODE_LEGACY_NPM_PREFIX:-}"
}

# Gemini CLI is deprecated upstream in favour of the Antigravity CLI (`agy`).
remove_legacy_gemini_cli_installations() {
    remove_legacy_npm_global_package @google/gemini-cli "Gemini CLI" "${GEMINI_LEGACY_NPM_PREFIX:-}"
}

install_antigravity_cli() {
    log "Installing Antigravity CLI (agy)..."

    remove_legacy_gemini_cli_installations || return 1

    if [[ "$OS" == "Darwin" ]]; then
        if ! command -v brew &> /dev/null; then
            log "Homebrew is required to install Antigravity CLI on macOS." "ERROR"
            return 1
        fi
        # The cask wraps agy with auto-update disabled; `brew upgrade` owns it.
        # Installed via Brewfile.ai_tools from install_opencode's brew bundle.
        if brew list --cask antigravity-cli &> /dev/null; then
            log "Antigravity CLI already installed via Homebrew."
        else
            brew install --cask antigravity-cli || {
                log "Error installing antigravity-cli cask." "ERROR"
                return 1
            }
        fi
    else
        # The official installer drops a self-updating binary in ~/.local/bin
        # and exits early when one already exists.
        curl -fsSL https://antigravity.google/cli/install.sh | bash || {
            log "Error installing Antigravity CLI via its native installer." "ERROR"
            return 1
        }
        add_to_path "$HOME/.local/bin" "Antigravity CLI"
    fi

    log "Antigravity CLI installation complete." "SUCCESS"
}

install_opencode() {
    log "Installing OpenCode with a self-updater-compatible package manager..."

    remove_legacy_opencode_npm_installations || return 1

    if [[ "$OS" == "Darwin" ]]; then
        if ! command -v brew &> /dev/null; then
            log "Homebrew is required to install OpenCode on macOS." "ERROR"
            return 1
        fi

        log "Adding the OpenCode Homebrew tap..."
        brew tap anomalyco/tap || {
            log "Error adding anomalyco/tap." "ERROR"
            return 1
        }

        # Homebrew 5+ requires explicit trust for third-party formulae. Keep the
        # grant scoped to the reviewed OpenCode formula rather than the full tap.
        if brew help trust &> /dev/null; then
            log "Trusting the reviewed OpenCode formula..."
            brew trust --formula anomalyco/tap/opencode || {
                log "Error trusting anomalyco/tap/opencode." "ERROR"
                return 1
            }
        fi

        brew bundle --file="$GNU_DIR/brewfiles/Brewfile.ai_tools" || {
            log "Error with Brewfile.ai_tools." "ERROR"
            return 1
        }
    else
        # The native installer keeps OpenCode independent of nvm versions and
        # user-local npm prefix overrides, both of which can defeat detection by
        # `opencode upgrade`.
        # Pin the version so the installer skips its own rate-limited GitHub
        # API lookup (empty VERSION falls back to that lookup).
        local opencode_version
        opencode_version="$(github_latest_release_version anomalyco/opencode)"
        curl -fsSL https://opencode.ai/install | VERSION="$opencode_version" bash || {
            log "Error installing OpenCode via its native installer." "ERROR"
            return 1
        }
        add_to_path "$HOME/.opencode/bin" "OpenCode"
    fi

    log "OpenCode installation complete." "SUCCESS"
}

install_claude_code() {
    # An existing native install updates itself in place; the installer only
    # runs when there is none (or the update fails).
    local claude_bin="$HOME/.local/bin/claude"
    if [[ -x "$claude_bin" && "$(readlink "$claude_bin")" == "$HOME/.local/share/claude/"* ]]; then
        log "Updating Claude Code ($("$claude_bin" --version 2> /dev/null))..."
        if "$claude_bin" update; then
            return 0
        fi
        log "claude update failed; re-running the native installer." "WARNING"
    else
        log "Installing Claude Code via native installer..."
    fi
    curl -fsSL https://claude.ai/install.sh | bash || log "Error installing Claude Code." "WARNING"
}

install_ai_tools() {
    log "Installing AI coding assistant tools..."

    install_claude_code

    # Codex CLI - official standalone installer
    install_codex_cli_native

    # OpenCode and Antigravity are installed by their own functions so each
    # self-updater can identify the owning package manager reliably.
    install_opencode || return 1

    install_antigravity_cli || return 1

    # Create Claude Code config links/defaults. Keep mutable settings local:
    # Claude Code rewrites settings.json, so symlinking it into the repo causes
    # normal UI/model preference changes to dirty the checkout.
    log "Setting up Claude Code config..."
    mkdir -p "$HOME/.claude"
    if [[ -f "$GNU_DIR/.claude_global.md" ]]; then
        ln -sf "$GNU_DIR/.claude_global.md" "$HOME/.claude/CLAUDE.md"
        log "Symlinked Claude Code global instructions (CLAUDE.md)."
    else
        log "Claude global config not found at $GNU_DIR/.claude_global.md" "WARNING"
    fi
    if [[ -f "$GNU_DIR/.claude_settings.json" ]]; then
        local claude_settings_target="$HOME/.claude/settings.json"
        if [[ -L "$claude_settings_target" ]]; then
            local claude_settings_tmp
            claude_settings_tmp="$(mktemp "$HOME/.claude/settings.json.XXXXXX")"
            if cp "$claude_settings_target" "$claude_settings_tmp" 2> /dev/null; then
                rm -f "$claude_settings_target"
                mv "$claude_settings_tmp" "$claude_settings_target"
                log "Converted Claude Code settings symlink to local file."
            else
                rm -f "$claude_settings_tmp"
                rm -f "$claude_settings_target"
                cp "$GNU_DIR/.claude_settings.json" "$claude_settings_target"
                log "Recreated Claude Code settings as local file from repo defaults." "WARNING"
            fi
        elif [[ -f "$claude_settings_target" ]]; then
            log "Claude Code settings already exist locally; leaving them unchanged."
        else
            cp "$GNU_DIR/.claude_settings.json" "$claude_settings_target"
            log "Copied Claude Code settings defaults to local settings.json."
        fi
    else
        log "Claude settings not found at $GNU_DIR/.claude_settings.json" "WARNING"
    fi
    # Defaults above only seed new machines; managed keys (commit/PR
    # attribution) are merged into existing settings on every run.
    if command -v python3 > /dev/null 2>&1; then
        python3 "$GNU_DIR/bin/claude-settings-defaults" || log "Could not apply managed Claude Code settings." "WARNING"
    fi
    if [[ -f "$GNU_DIR/.claude_statusline.sh" ]]; then
        ln -sf "$GNU_DIR/.claude_statusline.sh" "$HOME/.claude/statusline-command.sh"
        log "Symlinked Claude Code statusline script."
    else
        log "Claude statusline script not found at $GNU_DIR/.claude_statusline.sh" "WARNING"
    fi

    install_codex_config
    install_claude_safari_mcp

    # Remove the legacy Codex stop hook that was copied from Claude Code settings.
    # Keeping this hook makes Codex completion also emit a misleading "Claude Code task finished"
    # macOS notification. Only delete the exact legacy hook, leaving any user
    # customized Codex hooks intact.
    local codex_hooks_target="$HOME/.codex/hooks.json"
    if [[ -f "$codex_hooks_target" ]] && command -v python3 > /dev/null 2>&1; then
        if python3 - "$codex_hooks_target" << 'PY'; then
import json
import sys
from pathlib import Path

path = Path(sys.argv[1])
try:
    data = json.loads(path.read_text())
except Exception:
    sys.exit(1)

legacy = {
    "hooks": {
        "Stop": [
            {
                "hooks": [
                    {
                        "type": "command",
                        "command": 'ai-notify-if-unfocused "Claude Code task finished"',
                    }
                ]
            }
        ]
    }
}

sys.exit(0 if data == legacy else 1)
PY
            rm -f "$codex_hooks_target"
            log "Removed legacy Codex stop hook that duplicated Claude Code notifications."
        else
            log "Codex hooks.json contains custom hooks; leaving it unchanged."
        fi
    fi

    # Existing Claude settings are mutable and may still contain the old Stop
    # hook. Retire only repo-managed notification entries, preserving local
    # preferences and Codex app integrations.
    if command -v python3 > /dev/null 2>&1; then
        python3 "$GNU_DIR/bin/use-native-ai-notifications" || log "Could not migrate AI notification settings." "WARNING"
    fi

    # Install tmux helper scripts
    log "Setting up tmux helper scripts..."
    for helper in "$GNU_DIR"/bin/tmux-*; do
        [[ -f "$helper" ]] || continue
        chmod +x "$helper"
        ln -sf "$helper" "$HOME/.local/bin/$(basename "$helper")"
    done
    log "Symlinked tmux helpers to ~/.local/bin."

    # Create symlink for OpenCode config
    log "Setting up OpenCode config..."
    mkdir -p "$HOME/.config/opencode"
    if [[ -f "$GNU_DIR/.opencode.json" ]]; then
        ln -sf "$GNU_DIR/.opencode.json" "$HOME/.config/opencode/opencode.json"
        log "Symlinked OpenCode config (vim mode enabled)."
    else
        log "OpenCode config not found at $GNU_DIR/.opencode.json" "WARNING"
    fi
}

install_neovim_source() {
    log "Delegating to build_neovim.sh..."
    "$GNU_DIR/build_neovim.sh"
}

install_neovim() {
    local install_mode="${NEOVIM_INSTALL_MODE:-}"
    if [[ -z "$install_mode" ]] && no_admin_mode; then
        install_mode="package"
    fi

    case "${install_mode:-source}" in
        source) install_neovim_source ;;
        package) install_neovim_package ;;
        *)
            log "Unknown NEOVIM_INSTALL_MODE '$install_mode'. Use source or package." "ERROR"
            return 1
            ;;
    esac
}

install_neovim_package() {
    log "Installing Neovim and configuring LazyVim..."

    # Capture caller-supplied overrides before versions.conf clobbers them.
    local neovim_version_env="${NEOVIM_VERSION:-}"
    local minimum_neovim_version_env="${NEOVIM_MIN_VERSION:-}"

    # Source versions.conf for NEOVIM_VERSION / NEOVIM_MIN_VERSION
    source "$GNU_DIR/versions.conf"

    local neovim_version="${neovim_version_env:-${NEOVIM_VERSION:-}}"
    local minimum_neovim_version="${minimum_neovim_version_env:-${NEOVIM_MIN_VERSION:-}}"

    if [[ -z "$neovim_version" || -z "$minimum_neovim_version" ]]; then
        log "NEOVIM_VERSION/NEOVIM_MIN_VERSION are missing from $GNU_DIR/versions.conf and the environment." "ERROR"
        return 1
    fi

    log "Neovim target version: $neovim_version (minimum accepted: $minimum_neovim_version)"

    # neovim_version_lt() and extract_neovim_version() live in common_utils.sh.
    get_installed_neovim_version() {
        extract_neovim_version nvim
    }

    log_neovim_version_failure() {
        log "nvim is on PATH at: $(command -v nvim 2> /dev/null || echo '<not found>')" "WARNING"
        log "nvim --version failed; first lines follow for diagnosis:" "WARNING"
        nvim --version 2>&1 | head -5 || true
    }

    install_neovim_appimage() (
        local url="$1" dest="$2" arch="$3"
        local bin_stage extract_stage="" version_output releases release
        bin_stage="$(mktemp -d "${dest%/*}/.nvim-install.XXXXXX")" || return 1
        trap 'rm -rf "$bin_stage"; if [[ -n "$extract_stage" ]]; then rm -rf "$extract_stage"; fi' EXIT
        curl -fsSL "$url" -o "$bin_stage/nvim" || {
            log "Failed to download Neovim AppImage." "ERROR"
            return 1
        }
        chmod +x "$bin_stage/nvim" || return 1

        if ! version_output="$("$bin_stage/nvim" --version 2> /dev/null)"; then
            log "Cannot run the AppImage directly, extracting it..."
            releases="$HOME/.local/share/nvim-appimages"
            release="$releases/v${neovim_version}-$arch"
            mkdir -p "$releases" || return 1
            if [[ ! -d "$release" ]]; then
                extract_stage="$(mktemp -d "$releases/.extract.XXXXXX")" || return 1
                (cd "$extract_stage" && "$bin_stage/nvim" --appimage-extract > /dev/null) || {
                    log "Failed to extract Neovim AppImage." "ERROR"
                    return 1
                }
                version_output="$("$extract_stage/squashfs-root/AppRun" --version)" || return 1
                if [[ "${version_output%%$'\n'*}" != "NVIM v$neovim_version" ]]; then
                    log "Extracted Neovim does not match v$neovim_version." "ERROR"
                    return 1
                fi
                # GNU mv -T never nests an extraction inside an existing release.
                # A simultaneous installer can publish the same version first.
                mv -T "$extract_stage/squashfs-root" "$release" || [[ -d "$release" ]] || return 1
            fi
            version_output="$("$release/AppRun" --version)" || return 1
            rm "$bin_stage/nvim" || return 1
            ln -s "$release/AppRun" "$bin_stage/nvim" || return 1
        fi
        if [[ "${version_output%%$'\n'*}" != "NVIM v$neovim_version" ]]; then
            log "Downloaded Neovim does not match v$neovim_version." "ERROR"
            return 1
        fi
        # Both entries live in ~/.local/bin. Rename replaces the launcher
        # atomically, including legacy symlinks into the prior extracted app.
        mv -fT "$bin_stage/nvim" "$dest"
    )

    install_neovim_release() {
        # Fallback: download from GitHub releases (no admin needed)
        log "Installing Neovim v${neovim_version} from GitHub releases..."
        mkdir -p "$HOME/.local/bin"

        local arch
        arch="$(uname -m)"
        case "$arch" in
            x86_64 | amd64) arch="x86_64" ;;
            aarch64 | arm64) arch="arm64" ;;
            *)
                log "Unsupported architecture $arch for Neovim download." "ERROR"
                return 1
                ;;
        esac

        local nvim_dest="$HOME/.local/bin/nvim"

        if [[ "$OS" == "Darwin" ]]; then
            # macOS: download tarball into a unique temp directory, extract and
            # verify before replacing any existing installation.
            local nvim_url="https://github.com/neovim/neovim/releases/download/v${neovim_version}/nvim-macos-${arch}.tar.gz"
            local macos_tmp macos_tar macos_stage nvim_extract_dir nvim_backup
            macos_tmp="$(mktemp -d "${TMPDIR:-/tmp}/nvim-macos.XXXXXX")" || {
                log "Failed to create temporary directory for macOS Neovim download." "ERROR"
                return 1
            }
            macos_tar="$macos_tmp/nvim-macos-${arch}.tar.gz"
            macos_stage="$macos_tmp/stage"
            mkdir -p "$macos_stage"
            if ! curl -fsSL "$nvim_url" -o "$macos_tar" ||
                ! tar -xzf "$macos_tar" -C "$macos_stage" --strip-components=1 ||
                ! "$macos_stage/bin/nvim" --version > /dev/null 2>&1; then
                rm -rf "$macos_tmp"
                log "Failed to download or verify Neovim for macOS." "ERROR"
                return 1
            fi
            nvim_extract_dir="$HOME/.local/share/nvim-macos"
            nvim_backup="${nvim_extract_dir}.previous.$$"
            mkdir -p "$HOME/.local/share"
            rm -rf "$nvim_backup"
            if [[ -e "$nvim_extract_dir" ]]; then
                mv "$nvim_extract_dir" "$nvim_backup"
            fi
            if ! mv "$macos_stage" "$nvim_extract_dir"; then
                [[ ! -e "$nvim_backup" ]] || mv "$nvim_backup" "$nvim_extract_dir"
                rm -rf "$macos_tmp"
                log "Failed to replace $nvim_extract_dir." "ERROR"
                return 1
            fi
            rm -rf "$nvim_backup" "$macos_tmp"
            ln -sf "$nvim_extract_dir/bin/nvim" "$nvim_dest"
        else
            local nvim_url="https://github.com/neovim/neovim/releases/download/v${neovim_version}/nvim-linux-${arch}.appimage"
            install_neovim_appimage "$nvim_url" "$nvim_dest" "$arch" || return 1
        fi

        export PATH="$HOME/.local/bin:$PATH"
        add_to_path "$HOME/.local/bin" "Neovim"
        # A package-managed nvim (for example under Linuxbrew) may already be
        # hashed from an earlier lookup, which would hide the release binary.
        hash -r 2> /dev/null || true
        log "Neovim installed to $nvim_dest" "SUCCESS"
    }

    # Package managers can lag the pinned target (a CI image with a stale
    # Homebrew formula index, HOMEBREW_NO_AUTO_UPDATE=1, and so on). Fall back
    # to the pinned GitHub release instead of failing the run.
    ensure_neovim_target() {
        local current
        current="$(get_installed_neovim_version || true)"

        if [[ -n "$current" ]] && ! neovim_version_lt "$current" "$neovim_version"; then
            return 0
        fi

        if [[ -z "$current" ]]; then
            log "Package-managed Neovim is missing or not runnable; installing pinned release v${neovim_version} into $HOME/.local/bin." "WARNING"
            if command -v nvim &> /dev/null; then
                log_neovim_version_failure
            fi
        else
            log "Package-managed Neovim $current is older than the pinned target $neovim_version; installing pinned release into $HOME/.local/bin." "WARNING"
        fi

        install_neovim_release
    }

    # LazyVim bootstraps itself via git on first launch, so fail fast if git is
    # not available instead of leaving the user with a broken nvim startup.
    if ! is_installed "git"; then
        log "git is required for Neovim/LazyVim bootstrap, but it is not installed." "ERROR"
        log "Install git first (for example: 'make system-prereq'), then re-run 'make neovim'." "ERROR"
        return 1
    fi

    # Many Mason-managed Neovim tools in this config are distributed via npm
    # (bash-language-server, prettier, html/css/emmet LSPs, markdown tooling).
    # Neovim itself can still run without node/npm, so warn instead of aborting.
    if ! command -v node &> /dev/null || ! command -v npm &> /dev/null; then
        log "node/npm are not installed. Neovim will work, but some Mason-managed LSPs/formatters will not auto-install." "WARNING"
        log "Install Node.js first (for example: 'make system-prereq' or './prereq_packages.sh install_nodejs') for full Neovim language support." "WARNING"
    fi

    # --- Install Neovim binary ---
    local installed_neovim_version=""
    installed_neovim_version="$(get_installed_neovim_version || true)"

    if [[ -n "$installed_neovim_version" ]] && ! neovim_version_lt "$installed_neovim_version" "$neovim_version"; then
        log "Neovim is already installed: $(nvim --version | head -1)"
    else
        local upgrading=false
        if is_installed "nvim"; then
            upgrading=true
            if [[ -n "$installed_neovim_version" ]]; then
                log "Existing Neovim $installed_neovim_version is older than target $neovim_version; upgrading..." "WARNING"
            else
                log "Neovim is installed, but its version could not be detected reliably. Reinstalling target $neovim_version..." "WARNING"
            fi
        fi

        if is_installed "brew"; then
            if [[ "$upgrading" == "true" ]]; then
                brew upgrade neovim || brew install neovim || log "Error upgrading Neovim via Homebrew." "WARNING"
            else
                log "Installing Neovim via Homebrew..."
                brew install neovim || log "Error installing Neovim via Homebrew." "WARNING"
            fi
            ensure_neovim_target || return 1
        elif [[ "$DISTRO" == "arch" ]] && ! no_admin_mode; then
            install_packages "neovim"
            ensure_neovim_target || return 1
        else
            [[ "$upgrading" == "true" ]] &&
                log "Package-managed Neovim cannot be trusted to meet target $neovim_version here; installing pinned user-local build instead." "WARNING"
            install_neovim_release || return 1
        fi
    fi

    installed_neovim_version="$(get_installed_neovim_version || true)"
    if [[ -z "$installed_neovim_version" ]]; then
        log_neovim_version_failure
        log "Neovim install completed, but the version could not be determined from 'nvim --version'." "ERROR"
        return 1
    fi
    if neovim_version_lt "$installed_neovim_version" "$minimum_neovim_version"; then
        log "Neovim $installed_neovim_version is too old for LazyVim. Require >= $minimum_neovim_version." "ERROR"
        return 1
    fi
    if neovim_version_lt "$installed_neovim_version" "$neovim_version"; then
        log "Neovim $installed_neovim_version is older than the repo target $neovim_version." "ERROR"
        return 1
    fi
    log "Neovim version verified: $installed_neovim_version"

    # --- Install lazygit (LazyVim git integration: <leader>gG) ---
    install_lazygit
    ensure_tree_sitter_cli

    # --- Create Neovim config symlink ---
    link_nvim_config

    # --- Optional notebook tooling (warn only; Neovim works without it) ---
    local missing_notebook_tools=()
    local notebook_tool
    for notebook_tool in jupytext ipython; do
        if ! command -v "$notebook_tool" &> /dev/null; then
            missing_notebook_tools+=("$notebook_tool")
        fi
    done

    if ((${#missing_notebook_tools[@]} > 0)); then
        log "Missing notebook tooling: ${missing_notebook_tools[*]}. Neovim's Jupyter/notebook workflow will be degraded." "WARNING"
        log "Install it with 'make python-env' (or './prereq_packages.sh install_python_env')." "WARNING"
    fi

    log "Neovim setup complete! Run 'nvim' to auto-install plugins and LSP servers on first launch." "SUCCESS"
}

install_all() {
    log "Installing all dependencies..."
    install_editor_prereqs
    setup_wsl_config
    install_homebrew
    install_nodejs
    install_git_credential
    install_askpass
    install_cli_tools
    install_git_prereqs
    install_shell_prereqs
    install_markdown_support
    install_yaml_support
    install_vimscript_lsp
    install_elisp_support
    install_latex_tools
    install_python_prereqs
    install_r_support
    install_c_cpp_prereqs
    install_sql_tools
    install_js_tools
    install_html_css_support
    install_docker_support
    install_kubernetes_support
    install_ocaml_support
    install_terraform_support
    install_rust_support
    install_swift_support
    install_ai_tools
}

# Main function to call specific layer based on input
main() {
    valid_functions=(
        "setup_wsl_config"
        "install_wsl_utils"
        "install_homebrew"
        "install_nodejs"
        "install_git_credential"
        "install_askpass"
        "install_shell_prereqs"
        "install_git_prereqs"
        "install_markdown_support"
        "install_yaml_support"
        "create_snippet_symlink"
        "install_vimscript_lsp"
        "install_elisp_support"
        "install_latex_tooling"
        "install_latex_distribution"
        "install_latex_tools"
        "install_python_prereqs"
        "install_python_env"
        "install_r_support"
        "install_c_cpp_prereqs"
        "install_sql_tools"
        "install_js_tools"
        "install_html_css_support"
        "install_docker_support"
        "install_kubernetes_support"
        "install_ocaml_support"
        "install_terraform_support"
        "install_rust_support"
        "install_swift_support"
        "install_editor_prereqs"
        "install_spacemacs_dotfile"
        "install_editor_symlinks"
        "install_codex_cli_native"
        "install_codex_config"
        "install_claude_code"
        "install_claude_safari_mcp"
        "install_opencode"
        "install_antigravity_cli"
        "install_ai_tools"
        "install_starship"
        "install_syntax_highlighting"
        "install_step_cli"
        "install_cli_tools_core"
        "install_cli_tools_system"
        "install_cli_tools"
        "install_neovim_source"
        "install_neovim_package"
        "install_neovim"
        "install_all"
    )

    # Only call exact allowlist entries; a pattern match would let any
    # substring (e.g. "ls") through and run it as a command. Accepts one or
    # more function names so multi-step make targets share one shell session.
    if [[ $# -eq 0 ]]; then
        echo "Unknown function: "
        exit 1
    fi

    local target fn matched
    for target in "$@"; do
        matched=false
        for fn in "${valid_functions[@]}"; do
            if [[ "$target" == "$fn" ]]; then
                matched=true
                "$target" || return $?
                break
            fi
        done
        if [[ "$matched" != "true" ]]; then
            echo "Unknown function: $target"
            exit 1
        fi
    done
}

# Run main with the provided argument(s) when executed directly (not sourced)
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
