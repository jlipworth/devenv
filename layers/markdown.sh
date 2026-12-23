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

    # Mermaid CLI for rendering mermaid diagrams in markdown.
    # Always skip Puppeteer's postinstall download during npm install: npm 11.20+/12+
    # blocks lifecycle scripts by default anyway, and on older npm this avoids
    # downloading full Chrome when mermaid-cli only needs chrome-headless-shell.
    log "Installing mermaid-cli for diagram rendering..."
    if PUPPETEER_SKIP_DOWNLOAD=true npm_install_global @mermaid-js/mermaid-cli; then
        if [[ "${CI:-false}" != "true" ]]; then
            local npm_root puppeteer_install="" candidate
            npm_root="$("$NODE_CMD" root -g 2> /dev/null || true)"
            for candidate in \
                "$npm_root/@mermaid-js/mermaid-cli/node_modules/puppeteer/install.mjs" \
                "$npm_root/puppeteer/install.mjs"; do
                if [[ -n "$npm_root" && -f "$candidate" ]]; then
                    puppeteer_install="$candidate"
                    break
                fi
            done
            if [[ -n "$puppeteer_install" ]]; then
                log "Ensuring Puppeteer chrome-headless-shell is installed for mermaid-cli..."
                PUPPETEER_CHROME_SKIP_DOWNLOAD=true node "$puppeteer_install" \
                    || log "Error installing Puppeteer chrome-headless-shell for mermaid-cli." "WARNING"
            else
                log "Puppeteer installer not found under global npm root; mmdc may need chrome-headless-shell installed manually." "WARNING"
            fi
        fi
    else
        log "Error installing mermaid-cli." "WARNING"
    fi

    # grip for GitHub-flavored markdown preview (installed via requirements.txt)
}
