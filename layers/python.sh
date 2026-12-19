# shellcheck shell=bash
# Layer installer module: python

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
    if ! command -v ipython > /dev/null 2>&1; then
        if ! uv tool install ipython --with ipykernel; then
            log "Failed to install ipython." "ERROR"
            return 1
        fi
    fi
    if ! command -v jupyter-lab > /dev/null 2>&1; then
        if ! uv tool install jupyterlab; then
            log "Failed to install jupyterlab." "ERROR"
            return 1
        fi
    fi

    log "Python environment setup complete." "SUCCESS"
}
