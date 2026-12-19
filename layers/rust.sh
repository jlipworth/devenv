# shellcheck shell=bash
# Layer installer module: rust

install_cargo_outdated_release() {
    local dest_dir="$1"
    local target_arch target_triple version expected_sha256 actual_sha256 url tmp_dir

    # Load pinned version and per-platform SHA-256 digests from versions.conf.
    if [[ -f "$GNU_DIR/versions.conf" ]]; then
        # shellcheck source=versions.conf
        source "$GNU_DIR/versions.conf"
    fi
    version="${CARGO_OUTDATED_VERSION:-}"
    [[ -n "$version" ]] || return 1

    case "$(uname -m)" in
        x86_64 | amd64) target_arch="x86_64" ;;
        aarch64 | arm64) target_arch="aarch64" ;;
        *) return 1 ;;
    esac

    if [[ "$OS" == "Darwin" ]]; then
        target_triple="${target_arch}-apple-darwin"
        if [[ "$target_arch" == "aarch64" ]]; then
            expected_sha256="${CARGO_OUTDATED_SHA256_MACOS_ARM64:-}"
        else
            expected_sha256="${CARGO_OUTDATED_SHA256_MACOS_X86_64:-}"
        fi
    else
        target_triple="${target_arch}-unknown-linux-musl"
        if [[ "$target_arch" == "aarch64" ]]; then
            expected_sha256="${CARGO_OUTDATED_SHA256_LINUX_AARCH64:-}"
        else
            expected_sha256="${CARGO_OUTDATED_SHA256_LINUX_X86_64:-}"
        fi
    fi

    if [[ -z "$expected_sha256" ]]; then
        log "No pinned SHA-256 digest for cargo-outdated (${target_triple}); falling back to cargo install." "WARNING"
        return 1
    fi

    url="https://github.com/kbknapp/cargo-outdated/releases/download/v${version}/cargo-outdated-${version}-${target_triple}.tar.gz"
    tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/cargo-outdated.XXXXXX")"
    if ! curl -fsSL --retry 2 --retry-delay 3 "$url" -o "$tmp_dir/cargo-outdated.tar.gz"; then
        rm -rf "$tmp_dir"
        return 1
    fi

    if command -v sha256sum > /dev/null 2>&1; then
        actual_sha256="$(sha256sum "$tmp_dir/cargo-outdated.tar.gz" | awk '{print $1}')"
    else
        actual_sha256="$(shasum -a 256 "$tmp_dir/cargo-outdated.tar.gz" | awk '{print $1}')"
    fi
    if [[ "$actual_sha256" != "$expected_sha256" ]]; then
        log "SHA-256 mismatch for cargo-outdated v${version} (${target_triple}): got ${actual_sha256}, expected ${expected_sha256}" "WARNING"
        rm -rf "$tmp_dir"
        return 1
    fi

    if ! tar -xzf "$tmp_dir/cargo-outdated.tar.gz" -C "$tmp_dir" cargo-outdated; then
        rm -rf "$tmp_dir"
        return 1
    fi

    mkdir -p "$dest_dir"
    mv "$tmp_dir/cargo-outdated" "$dest_dir/cargo-outdated"
    chmod +x "$dest_dir/cargo-outdated"
    rm -rf "$tmp_dir"

    if ! "$dest_dir/cargo-outdated" --version > /dev/null 2>&1; then
        rm -f "$dest_dir/cargo-outdated"
        return 1
    fi
    log "cargo-outdated v${version} installed from SHA-256 verified prebuilt release." "SUCCESS"
}

install_rust_support() {
    log "Installing Rust development tools..."

    local CARGO_BIN_DIR="$HOME/.cargo/bin"

    # Ensure cargo/rustup bin dir is in PATH before checking availability.
    export PATH="$CARGO_BIN_DIR:$PATH"

    # Install rustup (Rust toolchain manager).
    # Check PATH directly rather than `is_installed`, because Homebrew's
    # keg-only `rustup` formula satisfies `brew list --versions rustup` without
    # putting `rustup` on PATH.
    if ! command -v rustup > /dev/null 2>&1; then
        log "Installing rustup (Rust toolchain manager)..."
        # Download first instead of piping into sh: a failed curl in a pipe
        # still lets sh exit 0 on empty input, which reported success and
        # only failed later with "rustup not found".
        local rustup_init
        rustup_init="$(mktemp "${TMPDIR:-/tmp}/rustup-init.XXXXXX")"
        if ! curl --proto '=https' --tlsv1.2 -fsSL --retry 3 --retry-delay 5 \
            -o "$rustup_init" https://sh.rustup.rs ||
            ! sh "$rustup_init" -y --default-toolchain stable --component rust-analyzer,rustfmt,clippy; then
            rm -f "$rustup_init"
            log "rustup installation failed." "ERROR"
            return 1
        fi
        rm -f "$rustup_init"

        # Source cargo environment for current session
        # shellcheck disable=SC1091
        [ -f "$HOME/.cargo/env" ] && source "$HOME/.cargo/env"

        log "rustup installed successfully." "SUCCESS"
    else
        log "rustup is already installed."
    fi

    # Install stable Rust toolchain and essential components in one component call
    if command -v rustup > /dev/null 2>&1; then
        log "Ensuring Rust stable toolchain and components..."
        rustup install stable || return 1
        rustup default stable || return 1
        rustup component add rust-analyzer rustfmt clippy || return 1
        log "Rust toolchain and components installed successfully." "SUCCESS"
    else
        log "rustup not found. Cannot install Rust components." "ERROR"
        return 1
    fi

    # Ensure cargo is available
    if ! command -v cargo > /dev/null 2>&1; then
        log "Cargo not found after rustup installation. Please restart your shell." "WARNING"
        return 1
    fi

    # Install cargo extensions: prefer prebuilt Homebrew bottles (seconds vs
    # 8+ minutes compiling cargo + OpenSSL from source), then prebuilt GitHub
    # release for cargo-outdated, falling back to `cargo install --locked`.
    local need_edit=false
    local need_outdated=false
    command -v cargo-upgrade > /dev/null 2>&1 || need_edit=true
    command -v cargo-outdated > /dev/null 2>&1 || need_outdated=true

    if [[ ("$need_edit" == "true" || "$need_outdated" == "true") && "${MACOS_CI:-false}" != "true" ]] && command -v brew > /dev/null 2>&1; then
        local brew_cargo_tools=()
        [[ "$need_edit" == "true" ]] && brew_cargo_tools+=(cargo-edit)
        [[ "$need_outdated" == "true" ]] && brew_cargo_tools+=(cargo-outdated)
        log "Installing prebuilt Cargo extensions via Homebrew (${brew_cargo_tools[*]})..."
        brew install "${brew_cargo_tools[@]}" || log "Homebrew install of ${brew_cargo_tools[*]} failed; falling back." "WARNING"
        hash -r 2> /dev/null || true
        command -v cargo-upgrade > /dev/null 2>&1 && need_edit=false
        command -v cargo-outdated > /dev/null 2>&1 && need_outdated=false
    fi

    if [[ "$need_edit" == "true" ]]; then
        log "Installing cargo-edit (add/remove dependencies)..."
        cargo install --locked cargo-edit || {
            log "Failed to install required cargo-edit tools." "ERROR"
            return 1
        }
    fi

    if [[ "$need_outdated" == "true" ]]; then
        log "Installing cargo-outdated (check for outdated dependencies)..."
        if ! install_cargo_outdated_release "$CARGO_BIN_DIR"; then
            # Its current openssl-sys dependency does not support Homebrew's default
            # OpenSSL 4. Use the upstream-supported vendored feature for this tool only;
            # do not downgrade system SSL or change global native-library settings.
            cargo install --locked cargo-outdated --features vendored-openssl || {
                log "Failed to install required cargo-outdated." "ERROR"
                return 1
            }
        fi
    fi

    if ! cargo upgrade --help > /dev/null 2>&1 || ! cargo outdated --version > /dev/null 2>&1; then
        log "Rust Cargo extensions did not pass their installed-command checks." "ERROR"
        return 1
    fi

    # Install debugger support
    if [[ "$OS" == "Darwin" ]]; then
        log "LLDB debugger is available via Xcode Command Line Tools (already installed)."
    else
        log "Installing LLDB debugger for DAP support..."
        install_packages "lldb"
    fi

    # Configure PATH for cargo binaries
    add_to_path "$CARGO_BIN_DIR" "Rust cargo binaries"

    log "Rust development environment setup complete!" "SUCCESS"
}
