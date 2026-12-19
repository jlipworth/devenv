#!/usr/bin/env bash
# Run the full GNU_files setup in an isolated native-macOS workspace.
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
mode="${1:-run}"

# Even read-only `brew bundle check` can trigger Homebrew's implicit update
# unless this is set before the first preflight query.
export HOMEBREW_NO_AUTO_UPDATE=1
export HOMEBREW_NO_INSTALL_CLEANUP=1

usage() {
    cat << 'EOF'
Usage: ci/macos-full-setup.sh [--preflight | --provision]

The normal mode runs `make full-setup` with a disposable HOME, a user-local
Emacs prefix, a read-only Homebrew facade, and sudo disabled. It then clones
the configured Spacemacs fork and performs a batch startup smoke test.

--preflight checks the host-provided tools and Brewfiles without installing.
--provision installs whatever the Brewfiles list that is missing (no upgrades),
then runs the preflight. Run it as the Homebrew owner, not as the ci user.
EOF
}

case "$mode" in
    run) ;;
    --preflight | --provision) ;;
    -h | --help)
        usage
        exit 0
        ;;
    *)
        usage >&2
        exit 64
        ;;
esac

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "macOS CI requires a Darwin runner" >&2
    exit 69
fi

for command_name in brew git curl python3 xcode-select; do
    command -v "$command_name" > /dev/null || {
        echo "missing runner prerequisite: $command_name" >&2
        exit 69
    }
done
xcode-select -p > /dev/null

real_brew="$(command -v brew)"
brewfiles=("$repo_root"/brewfiles/Brewfile.*)

if [[ "$mode" == "--provision" ]]; then
    if [[ "$(id -un)" == "ci" ]]; then
        echo "run --provision as the Homebrew owner, not the ci account" >&2
        exit 77
    fi
    for brewfile in "${brewfiles[@]}"; do
        "$real_brew" bundle install --no-upgrade --file="$brewfile"
    done
fi

# --no-upgrade: only presence matters here. Plain `bundle check` also fails on
# any formula with a newer release, or one whose tap the ci user never trusted.
# When the ci user's API cache is cold and /opt/homebrew/var/homebrew/locks is
# owned by the Homebrew admin, fall back to pure read-only Cellar/Caskroom checks.
for brewfile in "${brewfiles[@]}"; do
    check_err="$(mktemp "${TMPDIR:-/tmp}/brew-check.XXXXXX")"
    if ! "$real_brew" bundle check --no-upgrade --file="$brewfile" > /dev/null 2> "$check_err"; then
        if grep -q 'Permission denied.*/locks/' "$check_err"; then
            rm -f "$check_err"
            if python3 "$repo_root/ci/macos-brewfile-check.py" "$real_brew" "${brewfiles[@]}"; then
                break
            fi
            echo "runner provisioning is incomplete (read-only Brewfile check failed)" >&2
            exit 69
        fi
        cat "$check_err" >&2
        rm -f "$check_err"
        echo "runner provisioning is incomplete for $brewfile" >&2
        exit 69
    fi
    rm -f "$check_err"
done

if [[ "$mode" != "run" ]]; then
    echo "macOS CI preflight passed: Xcode tools and all Brewfiles are present"
    exit 0
fi

# Under the Woodpecker local backend, build inside the job's base directory
# (the parent of CI_WORKSPACE). The agent removes that directory when the job
# ends, including on cancel, when the step is SIGKILLed and the trap below
# never runs. Elsewhere (make macos-ci-setup), use TMPDIR.
workspace_parent="${MACOS_CI_WORKSPACE:-${TMPDIR:-/tmp}}"
if [[ -z "${MACOS_CI_WORKSPACE:-}" && -n "${CI_WORKSPACE:-}" ]]; then
    woodpecker_job_dir="$(dirname "$CI_WORKSPACE")"
    if [[ "$(basename "$woodpecker_job_dir")" == woodpecker-local-* ]]; then
        workspace_parent="$woodpecker_job_dir"
    fi
fi
mkdir -p -- "$workspace_parent"
workspace_parent="$(cd -- "$workspace_parent" && pwd -P)"
workspace="$(mktemp -d "$workspace_parent/gnu-files-macos-ci.XXXXXX")"
keep_workspace="${MACOS_CI_KEEP_WORKSPACE:-false}"
guard_bin="$workspace/guard-bin"
guard_log="$workspace/host-mutation-attempts.log"
ci_home="$workspace/home"

cleanup() {
    status=$?
    if [[ "$keep_workspace" == "true" ]]; then
        echo "Keeping macOS CI workspace: $workspace" >&2
    else
        # Go module caches are intentionally read-only. Restore owner write
        # permission inside this disposable tree so cleanup cannot leak it.
        chmod -R u+w "$workspace" 2> /dev/null || true
        rm -rf "$workspace"
    fi
    exit "$status"
}
trap cleanup EXIT INT TERM

mkdir -p "$guard_bin" "$ci_home" "$ci_home/Library/Fonts"
: > "$guard_log"
ln -s "$repo_root/ci/macos-brew-readonly" "$guard_bin/brew"
ln -s "$repo_root/ci/macos-sudo-deny" "$guard_bin/sudo"

# Capture the runner's cache locations before switching to the disposable HOME.
# Only download stores survive; installed tools and build trees remain fresh.
download_cache="${MACOS_CI_DOWNLOAD_CACHE:-$HOME/Library/Caches/gnu-files-ci/downloads-v1}"
export HOMEBREW_CACHE="${HOMEBREW_CACHE:-$HOME/Library/Caches/Homebrew}"

export HOME="$ci_home"
export XDG_CONFIG_HOME="$HOME/.config"
export XDG_DATA_HOME="$HOME/.local/share"
export XDG_CACHE_HOME="$HOME/.cache"
export XDG_STATE_HOME="$HOME/.local/state"
unset HOMEBREW_XDG_CONFIG_HOME
mkdir -p "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_CACHE_HOME" "$XDG_STATE_HOME"
export GNU_DIR="$repo_root"
export EMACS_PREFIX="$HOME/.local/emacs"
export EMACS_APP_DIR="$HOME/Applications"
export MACOS_CI=true
export NO_ADMIN=true
# This job verifies the native source build using the runner's preinstalled toolchain.
export NEOVIM_INSTALL_MODE=source
export CI=true
export CI_INSTALL=true
export MACOS_CI_REAL_BREW="$real_brew"
export MACOS_CI_GUARD_LOG="$guard_log"
export MACOS_CI_GUARD_BIN="$guard_bin"
# Capture one immutable read-only Homebrew inventory for fallback queries.
brew_inventory="$workspace/brew-inventory.json"
python3 "$repo_root/ci/macos-brewfile-check.py" --dump-inventory "$real_brew" "$brew_inventory"
export MACOS_CI_BREW_INVENTORY="$brew_inventory"
# Keep temporary files inside the workspace, and keep the Go module cache
# writable so a plain recursive delete (the agent's, on cancel) can remove it.
mkdir -p "$workspace/tmp"
export TMPDIR="$workspace/tmp"
export GOFLAGS="${GOFLAGS:+$GOFLAGS }-modcacherw"
export npm_config_prefix="$HOME/.npm-global"
export NPM_CONFIG_PREFIX="$npm_config_prefix"
export PATH="$guard_bin:$EMACS_PREFIX/bin:$HOME/.local/bin:$npm_config_prefix/bin:$PATH"

# Keep the implementation shared with the portable isolation tests.
# shellcheck source=ci/macos-download-cache.sh
source "$repo_root/ci/macos-download-cache.sh"
macos_ci_download_cache "$download_cache"

export PREREQ_TIMING_LOG="$workspace/target-timings.tsv"
: > "$PREREQ_TIMING_LOG"
setup_start="$(date +%s)"
make -C "$repo_root" full-setup
echo "macOS CI timing: full-setup took $(($(date +%s) - setup_start))s"
if [[ -s "$PREREQ_TIMING_LOG" ]]; then
    echo "=== macOS CI per-target timings (slowest first) ==="
    sort -rn -k1,1 "$PREREQ_TIMING_LOG" | awk -F '\t' '{ printf "  %4ds  %s\n", $1, $2 }'
fi

emacs_bin="$EMACS_PREFIX/bin/emacs"
[[ -x "$emacs_bin" ]] || {
    echo "isolated Emacs binary was not installed at $emacs_bin" >&2
    exit 1
}

# `full-setup` installs the tracked snippets link before the Emacs build. In a
# disposable CI home this is the only valid pre-existing Spacemacs content;
# remove that managed skeleton so `git clone` receives an empty destination.
spacemacs_dir="$HOME/.emacs.d"
if [[ -d "$spacemacs_dir" ]]; then
    unexpected_entry="$(find "$spacemacs_dir" -mindepth 1 \
        ! -path "$spacemacs_dir/private" \
        ! -path "$spacemacs_dir/private/snippets" -print -quit)"
    if [[ -z "$unexpected_entry" && -L "$spacemacs_dir/private/snippets" &&
        "$(readlink "$spacemacs_dir/private/snippets")" == "$repo_root/snippets/" ]]; then
        rm "$spacemacs_dir/private/snippets"
        rmdir "$spacemacs_dir/private" "$spacemacs_dir"
    else
        echo "unexpected content in isolated Spacemacs destination: $spacemacs_dir" >&2
        exit 1
    fi
fi

git clone --depth 100 --branch working \
    https://github.com/jlipworth/spacemacs "$spacemacs_dir"
git -C "$spacemacs_dir" config --add remote.origin.fetch \
    '+refs/heads/develop:refs/remotes/origin/develop'
git -C "$spacemacs_dir" fetch --depth 100 origin \
    'refs/heads/develop:refs/remotes/origin/develop'

# Exercises the actual tracked .spacemacs symlink created by `full-setup`.
smoke_start="$(date +%s)"
"$repo_root/ci/spacemacs-smoke.sh" "$emacs_bin" "$spacemacs_dir"
echo "macOS CI timing: spacemacs-smoke took $(($(date +%s) - smoke_start))s"

if [[ -s "$guard_log" ]]; then
    echo "macOS CI detected an unsafe or missing host prerequisite:" >&2
    cat "$guard_log" >&2
    exit 1
fi

echo "macOS isolated full setup and Spacemacs smoke passed"
