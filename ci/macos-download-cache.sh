#!/usr/bin/env bash
# Reuse downloaded archives, never installed packages or compiler outputs.
macos_ci_download_cache() {
    local cache_root="$1"
    mkdir -p "$cache_root"
    cache_root="$(cd "$cache_root" && pwd -P)"
    export npm_config_cache="$cache_root/npm"
    export NPM_CONFIG_CACHE="$npm_config_cache"
    export UV_CACHE_DIR="$cache_root/uv"
    export EMACS_DOWNLOAD_CACHE="$cache_root/emacs"
    export CARGO_HOME="$HOME/.cargo"
    export OPAMROOT="$HOME/.opam"
    export GOMODCACHE="$HOME/go/pkg/mod"
    mkdir -p "$npm_config_cache" "$UV_CACHE_DIR" "$EMACS_DOWNLOAD_CACHE" \
        "$cache_root/cargo-archives" "$cache_root/cargo-git" \
        "$cache_root/opam" "$cache_root/go-download" \
        "$HOME/.cargo/registry" "$HOME/.cargo/git" "$HOME/.opam" \
        "$GOMODCACHE/cache"
    macos_ci_cache_link "$cache_root/cargo-archives" "$CARGO_HOME/registry/cache"
    macos_ci_cache_link "$cache_root/cargo-git" "$CARGO_HOME/git/db"
    macos_ci_cache_link "$cache_root/opam" "$OPAMROOT/download-cache"
    macos_ci_cache_link "$cache_root/go-download" "$GOMODCACHE/cache/download"
}

macos_ci_cache_link() {
    if [[ -L "$2" && "$(readlink "$2")" == "$1" ]]; then
        return 0
    fi
    # Fail if an unexpected cache already exists; never overwrite user data.
    if [[ -e "$2" || -L "$2" ]]; then
        printf 'Unexpected existing download cache: %s\n' "$2" >&2
        return 1
    fi
    ln -s "$1" "$2"
}
