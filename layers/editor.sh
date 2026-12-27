# shellcheck shell=bash
# Layer installer module: editor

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

install_spacemacs_dotfile() {
    install_dotfile_link "$GNU_DIR/.spacemacs" "$HOME/.spacemacs"
}

install_editor_symlinks() {
    install_dotfile_link "$GNU_DIR/.vimrc" "$HOME/.vimrc" || return 1
    install_dotfile_link "$GNU_DIR/.rustfmt.toml" "$HOME/.rustfmt.toml" || return 1
    install_spacemacs_dotfile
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
