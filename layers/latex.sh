# shellcheck shell=bash
# Layer installer module: latex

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
        mylatex   # preamble caching for LaTeX preview in Emacs
        latexdiff # SPC m P d in Emacs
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
