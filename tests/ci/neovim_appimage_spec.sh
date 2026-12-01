#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/neovim-appimage.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
export APPIMAGE_SPEC_MV
APPIMAGE_SPEC_MV="$(command -v gmv || command -v mv)"
test_home="$tmp/home"
launcher="$test_home/.local/bin/nvim"
legacy="$test_home/.local/share/nvim-appimage/AppRun"
mkdir -p "${launcher%/*}" "${legacy%/*}"
cat > "$legacy" << 'SH'
#!/bin/sh
echo 'NVIM v0.12.4'
SH
chmod +x "$legacy"
ln -s "$legacy" "$launcher"

# Exercise the public installer on Linux and on macOS with GNU coreutils.
# Every package manager, download and optional tool stays inside the fixture.
cat > "$tmp/mocks" << 'SH'
uname() {
    case "$1" in
        -s) echo Linux ;;
        -m) echo x86_64 ;;
        *) command uname "$@" ;;
    esac
}
grep() {
    if [[ "${*: -1}" == /etc/os-release ]]; then [[ "$*" == *debian* ]]; else command grep "$@"; fi
}
mv() { "$APPIMAGE_SPEC_MV" "$@"; }
brew() { :; }
lazygit() { :; }
tree-sitter() { echo 'tree-sitter 0.26.1'; }
curl() {
    [[ "$1" == -fsSL && "$2" == */nvim-linux-x86_64.appimage && "$3" == -o ]] || return 1
    printf 'partial download' > "$4"
    [[ "$APPIMAGE_SPEC_MODE" != download-failure ]] || return 1
    local version="$APPIMAGE_SPEC_VERSION"
    [[ "$APPIMAGE_SPEC_MODE" != wrong-version ]] || version="0.12.1"
    if [[ "$APPIMAGE_SPEC_MODE" == direct ]]; then
        printf '#!/bin/sh\necho "NVIM v%s"\n' "$version" > "$4"
    else
        cat > "$4" <<IMAGE
#!/bin/sh
case "\$1" in
    --version) exit 1 ;;
    --appimage-extract)
        mkdir squashfs-root || exit 1
        [ "$APPIMAGE_SPEC_MODE" != extract-failure ] || exit 1
        printf '#!/bin/sh\necho "NVIM v%s"\n' '$version' > squashfs-root/AppRun
        chmod +x squashfs-root/AppRun ;;
    *) exit 1 ;;
esac
IMAGE
    fi
}
SH

run_install() {
    env HOME="$test_home" GNU_DIR="$repo_root" PATH="/usr/bin:/bin" BASH_ENV="$tmp/mocks" \
        NO_ADMIN=true NEOVIM_MIN_VERSION=0.12.4 NEOVIM_VERSION="$1" APPIMAGE_SPEC_VERSION="$1" APPIMAGE_SPEC_MODE="$2" \
        "$repo_root/prereq_packages.sh" install_neovim_package > "$tmp/output" 2>&1
}

for mode in download-failure extract-failure wrong-version; do
    if run_install 0.12.5 "$mode"; then
        echo "upgrade unexpectedly succeeded with $mode" >&2
        exit 1
    fi
    [[ "$(readlink "$launcher")" == "$legacy" && "$("$launcher" --version)" == "NVIM v0.12.4" ]]
    [[ -z "$(find "$test_home/.local" \( -name '.extract.*' -o -name '.nvim-install.*' \) -print)" ]]
done

run_install 0.12.5 extract || {
    cat "$tmp/output"
    exit 1
}
[[ -L "$launcher" && "$("$launcher" --version)" == 'NVIM v0.12.5' ]]
[[ "$("$legacy" --version)" == 'NVIM v0.12.4' ]]
run_install 0.12.6 extract || {
    cat "$tmp/output"
    exit 1
}
[[ -L "$launcher" && "$("$launcher" --version)" == 'NVIM v0.12.6' ]]
run_install 0.12.7 direct || {
    cat "$tmp/output"
    exit 1
}
[[ ! -L "$launcher" && "$("$launcher" --version)" == 'NVIM v0.12.7' ]]
printf 'Linux Neovim extracted and direct AppImage upgrades and failure recovery passed\n'
