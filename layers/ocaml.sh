# shellcheck shell=bash
# Layer installer module: ocaml

install_ocaml_support() {
    log "Installing OCaml and opam..."
    # Ensure opam is present (install_ocaml_toolchain.sh builds the pinned compiler switch)
    if is_installed "brew"; then
        log "Installing opam via Homebrew..."
        brew bundle --file="$GNU_DIR/brewfiles/Brewfile.ocaml" || log "Error with Brewfile.ocaml" "WARNING"
    else
        # Fallback for systems without brew
        install_packages "opam"
    fi

    "$GNU_DIR/install_ocaml_toolchain.sh" || return 1

    eval "$(opam env)"
    add_to_shell_rc 'eval "$(opam env)"' "opam"

    log "OCaml support installed successfully." "SUCCESS"
}
