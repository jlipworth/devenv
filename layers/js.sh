# shellcheck shell=bash
# Layer installer module: js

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
