# shellcheck shell=bash
# Layer installer module: markdown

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
