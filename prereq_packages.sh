#!/bin/bash
# Dispatcher for modular layer installer functions in layers/*.sh.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=common_utils.sh
source "$SCRIPT_DIR/common_utils.sh"

# Load layer installer modules.
_PREREQ_LAYERS_DIR="$SCRIPT_DIR/layers"
if [[ ! -d "$_PREREQ_LAYERS_DIR" && -d "${GNU_DIR:-}/layers" ]]; then
    _PREREQ_LAYERS_DIR="$GNU_DIR/layers"
fi
for _layer_file in "$_PREREQ_LAYERS_DIR"/*.sh; do
    [[ -f "$_layer_file" ]] || continue
    # shellcheck source=/dev/null
    source "$_layer_file"
done
unset _layer_file _PREREQ_LAYERS_DIR

install_all() {
    log "Installing all dependencies..."
    local fn
    for fn in \
        install_editor_prereqs \
        setup_wsl_config \
        install_homebrew \
        install_nodejs \
        install_git_credential \
        install_askpass \
        install_cli_tools \
        install_git_prereqs \
        install_shell_prereqs \
        install_markdown_support \
        install_yaml_support \
        install_vimscript_lsp \
        install_elisp_support \
        install_latex_tools \
        install_python_prereqs \
        install_r_support \
        install_c_cpp_prereqs \
        install_sql_tools \
        install_js_tools \
        install_html_css_support \
        install_docker_support \
        install_kubernetes_support \
        install_ocaml_support \
        install_terraform_support \
        install_rust_support \
        install_swift_support \
        install_ai_tools; do
        "$fn" || return $?
    done
}

# Main function to call specific layer(s) based on input.
main() {
    local valid_functions=(
        "setup_wsl_config"
        "install_wsl_utils"
        "install_homebrew"
        "install_nodejs"
        "install_git_credential"
        "install_askpass"
        "install_shell_prereqs"
        "install_git_prereqs"
        "install_markdown_support"
        "install_yaml_support"
        "create_snippet_symlink"
        "install_vimscript_lsp"
        "install_elisp_support"
        "install_latex_tooling"
        "install_latex_distribution"
        "install_latex_tools"
        "install_python_prereqs"
        "install_python_env"
        "install_r_support"
        "install_c_cpp_prereqs"
        "install_sql_tools"
        "install_js_tools"
        "install_html_css_support"
        "install_docker_support"
        "install_kubernetes_support"
        "install_ocaml_support"
        "install_terraform_support"
        "install_rust_support"
        "install_swift_support"
        "install_editor_prereqs"
        "install_spacemacs_dotfile"
        "install_editor_symlinks"
        "install_codex_cli_native"
        "install_codex_config"
        "install_claude_code"
        "install_claude_safari_mcp"
        "install_opencode"
        "install_antigravity_cli"
        "install_ai_tools"
        "install_starship"
        "install_syntax_highlighting"
        "install_step_cli"
        "install_cli_tools_core"
        "install_cli_tools_system"
        "install_cli_tools"
        "install_neovim_source"
        "install_neovim_package"
        "install_neovim"
        "install_all"
    )

    # Only call exact allowlist entries; a pattern match would let any
    # substring (e.g. "ls") through and run it as a command. Accepts one or
    # more function names so multi-step make targets share one shell session.
    if [[ $# -eq 0 ]]; then
        echo "Unknown function: "
        exit 1
    fi

    local target fn matched t_start t_elapsed
    for target in "$@"; do
        matched=false
        for fn in "${valid_functions[@]}"; do
            if [[ "$target" == "$fn" ]]; then
                matched=true
                t_start="$SECONDS"
                "$target" || return $?
                t_elapsed=$((SECONDS - t_start))
                if [[ -n "${PREREQ_TIMING_LOG:-}" ]]; then
                    printf '%d\t%s\n' "$t_elapsed" "$target" >> "$PREREQ_TIMING_LOG"
                fi
                if [[ "${TIME_TARGETS:-false}" == "true" ]]; then
                    log "Timing: ${target} completed in ${t_elapsed}s" "INFO"
                fi
                break
            fi
        done
        if [[ "$matched" != "true" ]]; then
            echo "Unknown function: $target"
            exit 1
        fi
    done
}

# Run main with the provided argument(s) when executed directly (not sourced)
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
