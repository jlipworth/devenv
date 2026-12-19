# shellcheck shell=bash
# Layer installer module: brew_fast

install_git_prereqs() {
    log "Installing git prerequisites..."
    if is_installed "brew"; then
        log "Installing git tools via Homebrew..."
        brew bundle --file="$GNU_DIR/brewfiles/Brewfile.git" || log "Error with Brewfile.git" "WARNING"
    fi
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
