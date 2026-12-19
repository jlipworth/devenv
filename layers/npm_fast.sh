# shellcheck shell=bash
# Layer installer module: npm_fast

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

install_vimscript_lsp() {
    log "Installing Vimscript language server..."
    $NODE_CMD install -g vim-language-server || log "Error installing vim-language-server." "WARNING"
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
