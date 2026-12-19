# shellcheck shell=bash
# Layer installer module: kubernetes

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
