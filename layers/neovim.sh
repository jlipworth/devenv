# shellcheck shell=bash
# Layer installer module: neovim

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
            # verify runnable version before replacing any existing installation.
            local nvim_url="https://github.com/neovim/neovim/releases/download/v${neovim_version}/nvim-macos-${arch}.tar.gz"
            local macos_tmp macos_tar macos_stage staged_version nvim_extract_dir nvim_backup
            macos_tmp="$(mktemp -d "${TMPDIR:-/tmp}/nvim-macos.XXXXXX")" || {
                log "Failed to create temporary directory for macOS Neovim download." "ERROR"
                return 1
            }
            macos_tar="$macos_tmp/nvim-macos-${arch}.tar.gz"
            macos_stage="$macos_tmp/stage"
            mkdir -p "$macos_stage"
            if ! curl -fsSL "$nvim_url" -o "$macos_tar" ||
                ! tar -xzf "$macos_tar" -C "$macos_stage" --strip-components=1; then
                rm -rf "$macos_tmp"
                log "Failed to download or extract Neovim for macOS." "ERROR"
                return 1
            fi
            staged_version="$(extract_neovim_version "$macos_stage/bin/nvim" || true)"
            if [[ -z "$staged_version" ]] || neovim_version_lt "$staged_version" "$minimum_neovim_version"; then
                rm -rf "$macos_tmp"
                log "Staged macOS Neovim failed version check (got '${staged_version:-none}', need >= $minimum_neovim_version)." "ERROR"
                return 1
            fi
            nvim_extract_dir="$HOME/.local/share/nvim-macos"
            nvim_backup="${nvim_extract_dir}.previous.$$"
            mkdir -p "$HOME/.local/share" "$(dirname "$nvim_dest")"
            rm -rf "$nvim_backup"
            if [[ -e "$nvim_extract_dir" ]]; then
                if ! mv "$nvim_extract_dir" "$nvim_backup"; then
                    rm -rf "$macos_tmp"
                    log "Failed to back up existing $nvim_extract_dir." "ERROR"
                    return 1
                fi
            fi
            if ! mv "$macos_stage" "$nvim_extract_dir" ||
                ! ln -sf "$nvim_extract_dir/bin/nvim" "$nvim_dest"; then
                rm -rf "$nvim_extract_dir"
                [[ ! -e "$nvim_backup" ]] || mv "$nvim_backup" "$nvim_extract_dir"
                rm -rf "$macos_tmp"
                log "Failed to publish $nvim_extract_dir or launcher $nvim_dest." "ERROR"
                return 1
            fi
            rm -rf "$nvim_backup" "$macos_tmp"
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
