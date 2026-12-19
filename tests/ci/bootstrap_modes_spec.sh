#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/bootstrap-modes.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
mkdir -p "$scratch/bin" "$scratch/home"
cd "$scratch"

# The fixture replaces common_utils entirely. No Homebrew discovery or shell
# configuration runs. The child PATH contains only explicit test commands.
cp "$repo_root"/{build_emacs30.sh,build_neovim.sh,versions.conf} .
ln -s "$(command -v dirname)" bin/dirname
ln -s /bin/echo bin/echo
cat > bin/uname << 'EOF'
#!/bin/bash
printf 'x86_64\n'
EOF
cat > common_utils.sh << 'EOF'
OS=Linux
DISTRO=arch
NODE_CMD=npm
no_admin_mode() { [[ "$NO_ADMIN" == true ]]; }
find_brew_bin() { return 1; }
detect_linux_gcc_version() { echo 12; }
get_nproc() { echo 2; }
configure_no_admin_linux_gcc_env() {
    log "Attempting to continue with preinstalled system dependencies already available on this machine." "WARNING"
}
log() {
    printf '%s\n' "$1"
    # Stop Emacs after dependency selection, before the download/build phase.
    if [[ "$1" == "Checking for existing Emacs source directory..." ]]; then exit 0; fi
}
EOF
cat > bin/pacman << 'EOF'
#!/bin/bash
printf '%s %s\n' "${0##*/}" "$*" >> "$PACKAGE_CALLS"
exit 73
EOF
cp bin/pacman bin/sudo
cat > bin/npm << 'EOF'
#!/bin/bash
[[ "$*" == 'install -g yaml-language-server' ]] || exit 99
exit "${NPM_STATUS:-0}"
EOF
chmod +x bin/{pacman,sudo,npm,uname}

fixture() {
    env -i HOME="$scratch/home" PATH="$scratch/bin" GNU_DIR="$scratch" \
        PACKAGE_CALLS="$scratch/package-calls" CI=true "$@"
}
for builder in build_emacs30.sh build_neovim.sh; do
    : > package-calls
    status=0
    fixture NO_ADMIN=true /bin/bash "$builder" > output 2>&1 || status=$?
    grep -Fq 'Attempting to continue with preinstalled system dependencies' output
    [[ ! -s package-calls ]]
    if [[ "$builder" == build_emacs30.sh ]]; then
        [[ "$status" == 0 ]]
        grep -Fq 'Checking for existing Emacs source directory' output
    else
        [[ "$status" == 1 ]]
        grep -Fq 'Missing required command: cmake' output
    fi
    # In admin mode on CI the same fixture must reach the mocked Arch manager.
    if fixture NO_ADMIN=false /bin/bash "$builder" > output 2>&1; then exit 1; fi
    grep -Fq 'pacman -S --needed --noconfirm' package-calls
done

# Exercise the actual Make routes and dispatcher without executing either
# installation backend. The full-setup fixture includes only its Neovim step.
cp "$repo_root/makefile" .
ln -s "$repo_root/layers" layers
cp "$repo_root/prereq_packages.sh" prereq_packages_real.sh
printf '\nfull-setup:\n\t@$(MAKE) neovim\n' >> makefile
cat > prereq_packages.sh << 'EOF'
#!/bin/bash
source "$GNU_DIR/prereq_packages_real.sh"
install_neovim_source() { printf '%s\n' source; }
install_neovim_package() { printf '%s\n' package; }
main "$@"
EOF
chmod +x prereq_packages.sh
make_bin="$(command -v make)"
fixture "$make_bin" neovim > output 2>&1
grep -Fxq source output
fixture "$make_bin" noadmin-setup > output 2>&1
grep -Fxq package output
fixture NEOVIM_INSTALL_MODE=source "$make_bin" noadmin-setup > output 2>&1
grep -Fxq source output
fixture NEOVIM_INSTALL_MODE=package "$make_bin" neovim > output 2>&1
grep -Fxq package output
if fixture NEOVIM_INSTALL_MODE=other "$make_bin" neovim > output 2>&1; then exit 1; fi

status=0
fixture NPM_STATUS=7 ./prereq_packages.sh install_yaml_support > output 2>&1 || status=$?
[[ "$status" == 7 ]]
grep -Fq 'Failed to install yaml-language-server' output
if fixture "$make_bin" yaml > output 2>&1; then exit 1; fi
grep -Fq 'yaml-language-server is missing from PATH' output
cp bin/npm bin/yaml-language-server
fixture "$make_bin" yaml > output 2>&1
printf 'Arch dependency selection, Neovim modes and required YAML installer checks passed\n'
