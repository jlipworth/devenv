#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/rust-install-spec.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/home"
cat > "$tmp/bin/uname" << 'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "-m" ]]; then
  printf 'arm64\n'
else
  printf 'Darwin\n'
fi
EOF
cat > "$tmp/bin/brew" << 'EOF'
#!/usr/bin/env bash
printf 'brew %s\n' "$*" >> "$RUST_TEST_LOG"
if [[ "${1:-}" == "install" && "${RUST_TEST_BREW_PROVIDES:-false}" == "true" ]]; then
  for bin in cargo-upgrade cargo-outdated; do
    cat > "$RUST_TEST_BREW_BIN/$bin" << 'BIN'
#!/usr/bin/env bash
exit 0
BIN
    chmod +x "$RUST_TEST_BREW_BIN/$bin"
  done
  exit 0
fi
exit "${RUST_TEST_BREW_EXIT:-1}"
EOF
cat > "$tmp/bin/curl" << 'EOF'
#!/usr/bin/env bash
# Fail GitHub release downloads in the cargo-fallback tests so the fallback runs.
exit 22
EOF
cat > "$tmp/bin/rustup" << 'EOF'
#!/usr/bin/env bash
printf 'rustup %s\n' "$*" >> "$RUST_TEST_LOG"
if [ "$*" = "${RUST_TEST_FAIL_RUSTUP:-}" ]; then exit 7; fi
EOF
cat > "$tmp/bin/cargo" << 'EOF'
#!/usr/bin/env bash
printf 'cargo %s\n' "$*" >> "$RUST_TEST_LOG"
case "$*" in
  'install --locked cargo-edit') exit "${RUST_TEST_FAIL_EDIT:-0}" ;;
  'install --locked cargo-outdated --features vendored-openssl') exit "${RUST_TEST_FAIL_OUTDATED:-0}" ;;
  'outdated --version') exit "${RUST_TEST_MISSING_OUTDATED:-0}" ;;
  'upgrade --help') exit "${RUST_TEST_MISSING_EDIT:-0}" ;;
esac
EOF
chmod +x "$tmp/bin/"*

run_install() {
    HOME="$tmp/home" GNU_DIR="$repo_root" PATH="$tmp/bin:/usr/bin:/bin" \
        "$repo_root/prereq_packages.sh" install_rust_support > "$tmp/output" 2>&1
}

# 1. Fallback path (brew unavailable / release download unavailable -> cargo install --locked)
export RUST_TEST_LOG="$tmp/success.log"
run_install
grep -Fxq 'rustup component add rust-analyzer rustfmt clippy' "$RUST_TEST_LOG"
grep -Fxq 'cargo install --locked cargo-edit' "$RUST_TEST_LOG"
grep -Fxq 'cargo install --locked cargo-outdated --features vendored-openssl' "$RUST_TEST_LOG"
grep -Fxq 'cargo upgrade --help' "$RUST_TEST_LOG"
grep -Fxq 'cargo outdated --version' "$RUST_TEST_LOG"
grep -Fq 'Rust development environment setup complete' "$tmp/output"

# 2. Fast path: Homebrew bottles satisfy cargo-edit and cargo-outdated without compiling.
brew_bin="$tmp/brew-provided"
mkdir -p "$brew_bin"
export RUST_TEST_LOG="$tmp/brew-fast.log"
RUST_TEST_BREW_PROVIDES=true RUST_TEST_BREW_BIN="$brew_bin" \
    HOME="$tmp/home" GNU_DIR="$repo_root" PATH="$brew_bin:$tmp/bin:/usr/bin:/bin" \
    "$repo_root/prereq_packages.sh" install_rust_support > "$tmp/output" 2>&1
grep -Fxq 'brew install cargo-edit cargo-outdated' "$RUST_TEST_LOG"
if grep -q '^cargo install ' "$RUST_TEST_LOG"; then
    printf 'Homebrew bottle path unexpectedly fell back to cargo install\n' >&2
    exit 1
fi

# 3. MACOS_CI read-only mode must not call brew install.
export RUST_TEST_LOG="$tmp/macos-ci.log"
MACOS_CI=true run_install
if grep -q '^brew install ' "$RUST_TEST_LOG"; then
    printf 'MACOS_CI unexpectedly invoked brew install\n' >&2
    exit 1
fi

# 3b. Keg-only Homebrew rustup (not in PATH) must not skip installing rustup.
keg_bin="$tmp/keg-only-bin"
mkdir -p "$keg_bin"
cp "$tmp/bin/uname" "$tmp/bin/brew" "$tmp/bin/curl" "$keg_bin/"
export RUST_TEST_LOG="$tmp/keg-only.log"
: > "$RUST_TEST_LOG"
if RUST_TEST_BREW_EXIT=0 HOME="$tmp/home-keg" GNU_DIR="$repo_root" PATH="$keg_bin:/usr/bin:/bin" \
    "$repo_root/prereq_packages.sh" install_rust_support > "$tmp/output-keg" 2>&1; then
    printf 'missing rustup in PATH should have attempted sh.rustup.rs download and failed\n' >&2
    exit 1
fi
grep -Fq 'Installing rustup (Rust toolchain manager)...' "$tmp/output-keg"

# 3c. Prebuilt cargo-outdated release path: verifies SHA-256 and extracts cleanly,
# and falls back to cargo install on SHA-256 mismatch.
rel_tmp="$tmp/release-test"
mkdir -p "$rel_tmp/src" "$rel_tmp/bin" "$rel_tmp/home-ok" "$rel_tmp/home-bad"
cat > "$rel_tmp/src/cargo-outdated" << 'EOF'
#!/usr/bin/env bash
printf 'cargo-outdated 0.20.0\n'
EOF
chmod +x "$rel_tmp/src/cargo-outdated"
tar -czf "$rel_tmp/cargo-outdated.tar.gz" -C "$rel_tmp/src" cargo-outdated
if command -v sha256sum > /dev/null 2>&1; then
    rel_sha="$(sha256sum "$rel_tmp/cargo-outdated.tar.gz" | awk '{print $1}')"
else
    rel_sha="$(shasum -a 256 "$rel_tmp/cargo-outdated.tar.gz" | awk '{print $1}')"
fi
cp "$tmp/bin/uname" "$tmp/bin/brew" "$tmp/bin/rustup" "$tmp/bin/cargo" "$rel_tmp/bin/"
cat > "$rel_tmp/bin/curl" << EOF
#!/usr/bin/env bash
out=""
while [[ \$# -gt 0 ]]; do
    if [[ "\$1" == "-o" ]]; then
        out="\$2"
        shift 2
    else
        shift
    fi
done
cp "$rel_tmp/cargo-outdated.tar.gz" "\$out"
EOF
chmod +x "$rel_tmp/bin/curl"

# Matching SHA-256 must install prebuilt binary without compiling cargo-outdated.
cat > "$rel_tmp/versions.conf" << EOF
CARGO_OUTDATED_VERSION="0.20.0"
CARGO_OUTDATED_SHA256_MACOS_ARM64="$rel_sha"
EOF
export RUST_TEST_LOG="$tmp/release-ok.log"
: > "$RUST_TEST_LOG"
MACOS_CI=true HOME="$rel_tmp/home-ok" GNU_DIR="$repo_root" PATH="$rel_tmp/bin:/usr/bin:/bin" \
    bash -c '
        source "$GNU_DIR/common_utils.sh"
        source "$GNU_DIR/prereq_packages.sh"
        GNU_DIR="'"$rel_tmp"'"
        install_cargo_outdated_release "'"$rel_tmp/home-ok/.cargo/bin"'"
    ' > "$tmp/release-ok.out" 2>&1
[[ -x "$rel_tmp/home-ok/.cargo/bin/cargo-outdated" ]]
grep -Fq 'SHA-256 verified prebuilt release' "$tmp/release-ok.out"

# Mismatched SHA-256 must reject the archive cleanly.
cat > "$rel_tmp/versions.conf" << 'EOF'
CARGO_OUTDATED_VERSION="0.20.0"
CARGO_OUTDATED_SHA256_MACOS_ARM64="0000000000000000000000000000000000000000000000000000000000000000"
EOF
if MACOS_CI=true HOME="$rel_tmp/home-bad" GNU_DIR="$repo_root" PATH="$rel_tmp/bin:/usr/bin:/bin" \
    bash -c '
        source "$GNU_DIR/common_utils.sh"
        source "$GNU_DIR/prereq_packages.sh"
        GNU_DIR="'"$rel_tmp"'"
        install_cargo_outdated_release "'"$rel_tmp/home-bad/.cargo/bin"'"
    ' > "$tmp/release-bad.out" 2>&1; then
    printf 'SHA-256 mismatch should have failed install_cargo_outdated_release\n' >&2
    exit 1
fi
[[ ! -e "$rel_tmp/home-bad/.cargo/bin/cargo-outdated" ]]
grep -Fq 'SHA-256 mismatch' "$tmp/release-bad.out"

# 4. A failed compiler/component install must not continue into extensions.
for step in 'install stable' 'default stable' 'component add rust-analyzer rustfmt clippy'; do
    export RUST_TEST_LOG="$tmp/rustup-failure.log"
    : > "$RUST_TEST_LOG"
    if RUST_TEST_FAIL_RUSTUP="$step" run_install; then
        printf 'failed rustup step reported success: %s\n' "$step" >&2
        exit 1
    fi
    if grep -q '^cargo ' "$RUST_TEST_LOG"; then
        printf 'failed rustup step continued to Cargo extensions\n' >&2
        exit 1
    fi
done

for fault in RUST_TEST_FAIL_EDIT RUST_TEST_FAIL_OUTDATED RUST_TEST_MISSING_OUTDATED RUST_TEST_MISSING_EDIT; do
    export RUST_TEST_LOG="$tmp/$fault.log"
    if env "$fault=9" HOME="$tmp/home" GNU_DIR="$repo_root" PATH="$tmp/bin:/usr/bin:/bin" \
        "$repo_root/prereq_packages.sh" install_rust_support > "$tmp/output" 2>&1; then
        printf '%s was swallowed as successful Rust setup\n' "$fault" >&2
        exit 1
    fi
    if grep -Fq 'Rust development environment setup complete' "$tmp/output"; then
        printf '%s printed a false success\n' "$fault" >&2
        exit 1
    fi
done
printf 'Rust prebuilt fast-path, native dependency compatibility and failure checks passed\n'
