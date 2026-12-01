#!/usr/bin/env bash
# Exercise the real workspace setup and EXIT traps. Stop at the first install.
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/smoke-workspace-spec.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd -- "$tmp" && pwd -P)"
parent="$tmp/caller workspace"
mkdir -p "$parent" "$tmp/home"
printf 'caller file\n' > "$parent/sentinel"

cat > "$tmp/mocks" << 'EOF'
uname() { printf 'Darwin\n'; }
brew() { return 0; }
xcode-select() { return 0; }
make() {
    if [[ "$1" == "-C" ]]; then
        [[ "$3" == "full-setup" && "$NEOVIM_INSTALL_MODE" == "source" ]] || exit 91
    else
        [[ "$1" == "neovim-source" ]] || exit 92
    fi
    printf '%s\n' "$HOME" > "$fixture_home_log"
    exit "$fixture_status"
}
EOF

export BASH_ENV="$tmp/mocks" HOME="$tmp/home" TMPDIR="$tmp"
export TEST_HOME="$parent" MACOS_CI_WORKSPACE="$parent" NVIM_INSTALL_MODE=source
export MACOS_CI_DOWNLOAD_CACHE="$tmp/cache" fixture_home_log="$tmp/active-home"
for smoke in neovim-smoke macos-full-setup; do
    for mode in success failure retain; do
        export KEEP_TEST_HOME=0 MACOS_CI_KEEP_WORKSPACE=false fixture_status=0
        case "$mode" in
            failure) fixture_status=23 ;;
            retain)
                KEEP_TEST_HOME=1
                MACOS_CI_KEEP_WORKSPACE=true
                ;;
        esac
        status=0
        bash "$repo_root/ci/$smoke.sh" > "$tmp/output" 2>&1 || status=$?
        [[ "$status" == "$fixture_status" ]] || {
            cat "$tmp/output" >&2
            exit 1
        }
        workdir="$(cat "$fixture_home_log")"
        [[ "$smoke" != macos-full-setup ]] || workdir="$(dirname "$workdir")"
        [[ "$(dirname "$workdir")" == "$parent" && "$(cat "$parent/sentinel")" == 'caller file' ]]
        if [[ "$mode" == retain ]]; then
            [[ -d "$workdir" ]]
            rm -rf "$workdir"
        else
            [[ ! -e "$workdir" ]]
        fi
    done
done
echo "Smoke workspace isolation passed"
