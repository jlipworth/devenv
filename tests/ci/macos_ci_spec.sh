#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/macos-ci-spec.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/brew" << 'EOF'
#!/usr/bin/env bash
case "$1" in
    bundle) [[ "$2" == check && "$3" == --no-upgrade ]] ;;
    list) [[ "$*" == *missing* ]] && exit 1 || printf 'present 1.0\n' ;;
    tap) printf 'hashicorp/tap\n' ;;
    --prefix) printf '/opt/homebrew\n' ;;
    *) exit 0 ;;
esac
EOF
chmod +x "$tmp/brew"
: > "$tmp/guard.log"

export MACOS_CI_REAL_BREW="$tmp/brew"
export MACOS_CI_GUARD_LOG="$tmp/guard.log"
guard="$repo_root/ci/macos-brew-readonly"

"$guard" bundle --file=fake
"$guard" install present
"$guard" tap hashicorp/tap
[[ "$($guard --prefix)" == /opt/homebrew ]]
[[ ! -s "$tmp/guard.log" ]]

cat > "$tmp/uname" << 'EOF'
#!/usr/bin/env bash
printf 'Darwin\n'
EOF
cat > "$tmp/present" << 'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$tmp/uname" "$tmp/present"
PATH="$tmp:$PATH" MACOS_CI=true CI=true GNU_DIR="$repo_root" \
    bash -c 'source "$GNU_DIR/common_utils.sh"; install_packages present' \
    > "$tmp/install-packages.log"
grep -q 'using runner-provisioned Homebrew metadata' "$tmp/install-packages.log"
grep -q 'skipping host upgrades in macOS CI' "$tmp/install-packages.log"

if "$guard" install missing; then
    echo "missing package should fail" >&2
    exit 1
fi
grep -q 'missing preinstalled Homebrew package: missing' "$tmp/guard.log"

: > "$tmp/guard.log"
if "$guard" upgrade present; then
    echo "upgrade should be blocked" >&2
    exit 1
fi
grep -q 'blocked mutating Homebrew command' "$tmp/guard.log"

macos_help="$("$repo_root/ci/macos-full-setup.sh" --help)"
grep -q -- '--preflight' <<< "$macos_help"
grep -q -- '--provision' <<< "$macos_help"
grep -q 'platform: darwin/arm64' "$repo_root/.woodpecker/macos.yml"
grep -q 'backend: local' "$repo_root/.woodpecker/macos.yml"
python3 "$repo_root/ci/validate-macos-pipeline.py" \
    "$repo_root/.woodpecker/macos.yml" --default-branch master
grep -q 'MACOS_CI_WORKSPACE' "$repo_root/ci/macos-full-setup.sh"
grep -q 'EMACS_PREFIX=' "$repo_root/ci/macos-full-setup.sh"
grep -q 'EMACS_APP_DIR="$HOME/Applications"' "$repo_root/ci/macos-full-setup.sh"
grep -q 'ci/spacemacs-smoke.sh" "$emacs_bin" "$spacemacs_dir"' "$repo_root/ci/macos-full-setup.sh"
grep -q 'early_init_load=(--load "$spacemacs_dir/early-init.el")' "$repo_root/ci/spacemacs-smoke.sh"
grep -q 'vterm-always-compile-module t' "$repo_root/ci/spacemacs-smoke.sh"
grep -q "advice-add 'pdf-tools-install" "$repo_root/ci/spacemacs-smoke.sh"
grep -q 'configuration-layer-error-count' "$repo_root/ci/spacemacs-smoke.sh"
grep -q 'chmod -R u+w "$workspace"' "$repo_root/ci/macos-full-setup.sh"
# Cancelled runs are SIGKILLed past the trap; the agent's job-dir cleanup must
# cover the workspace, and the Go module cache must stay deletable.
grep -q 'woodpecker_job_dir="$(dirname "$CI_WORKSPACE")"' "$repo_root/ci/macos-full-setup.sh"
grep -q -- '-modcacherw' "$repo_root/ci/macos-full-setup.sh"
grep -q '^brew "libgccjit"$' "$repo_root/brewfiles/Brewfile.emacs-30"
grep -q 'ts_language_version=ts_language_abi_version' "$repo_root/build_emacs30.sh"
grep -q 'managed snippets-only ~/.emacs.d skeleton' "$repo_root/build_emacs30.sh"
grep -q 'Existing non-Spacemacs ~/.emacs.d requires interactive review' "$repo_root/build_emacs30.sh"
grep -q 'EMACS_REDOWNLOAD:-false' "$repo_root/build_emacs30.sh"
if grep -q 'Redownload & replace?' "$repo_root/build_emacs30.sh"; then
    echo "existing Emacs sources must be reused without prompting during a resume" >&2
    exit 1
fi
grep -q 'EMACS_APP_DIR:-/Applications' "$repo_root/build_emacs30.sh"
grep -q 'ditto "$EMACS_APP_SOURCE" "$app_stage"' "$repo_root/build_emacs30.sh"
grep -q '.Emacs.app.previous' "$repo_root/build_emacs30.sh"
if grep -q 'ditto "$EMACS_APP_SOURCE" "$EMACS_APP_DESTINATION"' "$repo_root/build_emacs30.sh"; then
    echo "the installed app bundle must replace rather than merge into an old bundle" >&2
    exit 1
fi
if grep -q -- '--disable-ns-self-contained' "$repo_root/build_emacs30.sh"; then
    echo "the installed macOS app must be self-contained" >&2
    exit 1
fi
grep -q 'bin/emacs-macos-wrapper' "$repo_root/build_emacs30.sh"
grep -q 'emacs-app-path' "$repo_root/bin/emacs-macos-wrapper"
grep -q 'install -m 644.*emacs-app-path' "$repo_root/build_emacs30.sh"
wrapper_root="$tmp/wrapper"
mock_app="$tmp/Custom Emacs.app"
mkdir -p "$wrapper_root" "$mock_app/Contents/MacOS"
cp "$repo_root/bin/emacs-macos-wrapper" "$wrapper_root/emacs"
printf '%s\n' "$mock_app" > "$wrapper_root/emacs-app-path"
cat > "$mock_app/Contents/MacOS/Emacs" << 'EOF'
#!/bin/sh
printf 'mock-emacs:%s\n' "$*"
EOF
chmod +x "$wrapper_root/emacs" "$mock_app/Contents/MacOS/Emacs"
[[ "$("$wrapper_root"/emacs --batch smoke)" == 'mock-emacs:--batch smoke' ]]
grep -q 'brew trust --formula hashicorp/tap/terraform' "$repo_root/layers/terraform.sh"
grep -q 'brew trust --formula oven-sh/bun/bun' "$repo_root/layers/js.sh"
grep -q 'uv already installed; updates are managed by Homebrew' "$repo_root/layers/python.sh"
grep -q 'MACOS_CI:-false.*brew list --cask codex' "$repo_root/layers/ai_tools.sh"
grep -q '^NODE_VERSION="26"$' "$repo_root/versions.conf"
grep -q 'normalized_remote#git@github.com:' "$repo_root/build_emacs30.sh"
grep -q '^SPACEMACS_BRANCH="working"$' "$repo_root/build_emacs30.sh"
grep -q '^SPACEMACS_FETCH_BRANCHES=(develop working)$' "$repo_root/build_emacs30.sh"
grep -q -- '--branch "$SPACEMACS_BRANCH" "$SPACEMACS_REPO"' "$repo_root/build_emacs30.sh"
grep -q 'remote\.\$remote_name\.fetch' "$repo_root/build_emacs30.sh"
grep -q -- '--branch working' "$repo_root/ci/macos-full-setup.sh"
grep -q 'refs/heads/develop:refs/remotes/origin/develop' "$repo_root/ci/macos-full-setup.sh"
[[ "$(grep -c 'prereq_packages.sh.*create_snippet_symlink' "$repo_root/build_emacs30.sh")" -ge 2 ]]
grep -q 'uv tool install --force ipython --with ipykernel' "$repo_root/layers/python.sh"
if grep -q 'uv tool install ipykernel' "$repo_root/prereq_packages.sh" "$repo_root"/layers/*.sh; then
    echo "ipykernel must be injected into a tool environment, not installed as a standalone uv tool" >&2
    exit 1
fi
if grep -q 'sh.rustup.rs | sh' "$repo_root/prereq_packages.sh" "$repo_root"/layers/*.sh; then
    echo "rustup must not be installed via curl | sh: a failed download exits 0 in sh" >&2
    exit 1
fi
grep -q -- '-o "$rustup_init" https://sh.rustup.rs' "$repo_root/layers/rust.sh"
if grep -Eq '(^|[[:space:]])tac([[:space:]]|$)' "$repo_root/prereq_packages.sh" "$repo_root"/layers/*.sh; then
    echo "prereq_packages.sh and layers/*.sh must not require GNU tac on macOS" >&2
    exit 1
fi

# The native runner must never take pull-request (fork) code.
bad_pipeline="$tmp/macos-pr.yml"
sed 's/event: \[push, manual, cron\]/event: [push, pull_request]/' \
    "$repo_root/.woodpecker/macos.yml" > "$bad_pipeline"
if python3 "$repo_root/ci/validate-macos-pipeline.py" "$bad_pipeline" \
    --default-branch master 2> /dev/null; then
    echo "pull_request events must be rejected for the macOS pipeline" >&2
    exit 1
fi

# Read-only fallback when Homebrew 5+ cannot write /opt/homebrew/var/homebrew/locks.
mock_prefix="$tmp/mock-homebrew"
mkdir -p "$mock_prefix/Cellar/pkgconf/2.5.1" "$mock_prefix/Cellar/bun/1.4.0" \
    "$mock_prefix/Cellar/tree-sitter/0.25.0" "$mock_prefix/Cellar/libgccjit/16.2.0/include" \
    "$mock_prefix/Caskroom/skim/1.7" "$mock_prefix/opt"
: > "$mock_prefix/Cellar/libgccjit/16.2.0/include/libgccjit.h"
ln -s "../Cellar/pkgconf/2.5.1" "$mock_prefix/opt/pkg-config"
cat > "$mock_prefix/Cellar/bun/1.4.0/INSTALL_RECEIPT.json" << 'EOF'
{"source": {"tap": "oven-sh/bun"}}
EOF

cat > "$tmp/brew-locked" << EOF
#!/usr/bin/env bash
case "\$1" in
    --prefix) printf '%s\n' "$mock_prefix" ;;
    tap) printf 'oven-sh/bun\n' ;;
    list | ls)
        if [[ "\$#" -eq 2 && "\$2" == "--formula" ]]; then
            printf 'bun\nlibgccjit\npkgconf\ntree-sitter\n'
        elif [[ "\$#" -eq 2 && "\$2" == "--cask" ]]; then
            printf 'skim\n'
        else
            printf 'Error: Permission denied @ rb_sysopen - /opt/homebrew/var/homebrew/locks/packages.jws.json.download.lock\n' >&2
            exit 1
        fi
        ;;
    bundle | trust)
        printf 'Error: Permission denied @ rb_sysopen - /opt/homebrew/var/homebrew/locks/packages.jws.json.download.lock\n' >&2
        exit 1
        ;;
    *) exit 0 ;;
esac
EOF
chmod +x "$tmp/brew-locked"

cat > "$tmp/Brewfile.ok" << 'EOF'
tap "oven-sh/bun"
brew "oven-sh/bun/bun"
brew "pkg-config"
brew "tree-sitter"
brew "gtk+3" if OS.linux?
cask "skim" if OS.mac?
EOF
cat > "$tmp/Brewfile.missing" << 'EOF'
brew "not-installed-formula"
EOF

# Exercise the guard through a symlink (matching ci/macos-full-setup.sh's guard-bin/brew).
mkdir -p "$tmp/guard-bin"
ln -s "$guard" "$tmp/guard-bin/brew"
guard_link="$tmp/guard-bin/brew"

: > "$tmp/locked.log"
MACOS_CI_REAL_BREW="$tmp/brew-locked" MACOS_CI_GUARD_LOG="$tmp/locked.log" \
    "$guard_link" bundle --file="$tmp/Brewfile.ok"
[[ ! -s "$tmp/locked.log" ]]

if MACOS_CI_REAL_BREW="$tmp/brew-locked" MACOS_CI_GUARD_LOG="$tmp/locked.log" \
    "$guard_link" bundle --file="$tmp/Brewfile.missing" 2> /dev/null; then
    echo "locked fallback must still fail on missing Brewfile dependency" >&2
    exit 1
fi
grep -q 'missing dependency from: brew bundle' "$tmp/locked.log"

: > "$tmp/locked.log"
MACOS_CI_REAL_BREW="$tmp/brew-locked" MACOS_CI_GUARD_LOG="$tmp/locked.log" \
    "$guard_link" install pkg-config oven-sh/bun/bun > /dev/null
MACOS_CI_REAL_BREW="$tmp/brew-locked" MACOS_CI_GUARD_LOG="$tmp/locked.log" \
    "$guard_link" install --cask skim > /dev/null
MACOS_CI_REAL_BREW="$tmp/brew-locked" MACOS_CI_GUARD_LOG="$tmp/locked.log" \
    "$guard_link" trust --formula oven-sh/bun/bun
ts_ver="$(MACOS_CI_REAL_BREW="$tmp/brew-locked" MACOS_CI_GUARD_LOG="$tmp/locked.log" \
    "$guard_link" list --versions tree-sitter)"
[[ "$ts_ver" == "tree-sitter 0.25.0" ]]
# Emacs ./configure invokes `brew ls -v libgccjit` to locate headers and dylibs.
jit_files="$(MACOS_CI_REAL_BREW="$tmp/brew-locked" MACOS_CI_GUARD_LOG="$tmp/locked.log" \
    "$guard_link" ls -v libgccjit)"
grep -Fq 'Cellar/libgccjit/16.2.0/include/libgccjit.h' <<< "$jit_files"
MACOS_CI_REAL_BREW="$tmp/brew-locked" MACOS_CI_GUARD_LOG="$tmp/locked.log" \
    "$guard_link" list --cask skim > /dev/null
if MACOS_CI_REAL_BREW="$tmp/brew-locked" MACOS_CI_GUARD_LOG="$tmp/locked.log" \
    "$guard_link" list --cask nonexistent > /dev/null; then
    echo "locked fallback must fail for missing cask" >&2
    exit 1
fi
[[ ! -s "$tmp/locked.log" ]]

# Non-lock errors on `list` and `trust` must propagate non-zero exit status,
# and unknown subcommands must be blocked (fail-closed allowlist).
: > "$tmp/fail.log"
if MACOS_CI_REAL_BREW=/usr/bin/false MACOS_CI_GUARD_LOG="$tmp/fail.log" \
    "$guard_link" list --versions anything 2> /dev/null; then
    echo "list must propagate non-zero status on non-lock brew failure" >&2
    exit 1
fi
if MACOS_CI_REAL_BREW=/usr/bin/false MACOS_CI_GUARD_LOG="$tmp/fail.log" \
    "$guard_link" trust --formula oven-sh/bun/bun 2> /dev/null; then
    echo "trust must propagate non-zero status on non-lock brew failure" >&2
    exit 1
fi
if MACOS_CI_REAL_BREW="$tmp/brew" MACOS_CI_GUARD_LOG="$tmp/fail.log" \
    "$guard_link" fetch git 2> /dev/null; then
    echo "unknown/non-allowlisted brew subcommand must be blocked" >&2
    exit 1
fi
grep -q 'blocked mutating Homebrew command: brew fetch git' "$tmp/fail.log"

# configure_brew_toolchain_env must keep MACOS_CI_GUARD_BIN ahead of real Homebrew.
guard_first="$(MACOS_CI=true MACOS_CI_GUARD_BIN="$tmp/guard-bin" \
    MACOS_CI_REAL_BREW="$tmp/brew-locked" MACOS_CI_GUARD_LOG="$tmp/locked.log" \
    GNU_DIR="$repo_root" PATH="$tmp/guard-bin:$tmp:/usr/bin:/bin" \
    bash -c 'source "$GNU_DIR/common_utils.sh"; configure_brew_toolchain_env false > /dev/null; command -v brew')"
[[ "$guard_first" == "$tmp/guard-bin/brew" ]]

# macos-brewfile-check.py must fail closed on unsupported syntax/conditions,
# support --dump-inventory, and parse every tracked Brewfile cleanly.
cat > "$tmp/Brewfile.bad-directive" << 'EOF'
mas "Xcode", id: 497799835
EOF
if python3 "$repo_root/ci/macos-brewfile-check.py" "$tmp/brew-locked" "$tmp/Brewfile.bad-directive" 2> /dev/null; then
    echo "unsupported Brewfile directive must fail closed" >&2
    exit 1
fi
cat > "$tmp/Brewfile.bad-cond" << 'EOF'
brew "tree-sitter" if ENV["UNKNOWN_FLAG"]
EOF
if python3 "$repo_root/ci/macos-brewfile-check.py" "$tmp/brew-locked" "$tmp/Brewfile.bad-cond" 2> /dev/null; then
    echo "unsupported Brewfile condition must fail closed" >&2
    exit 1
fi

python3 "$repo_root/ci/macos-brewfile-check.py" --dump-inventory "$tmp/brew-locked" "$tmp/inv.json"
MACOS_CI_BREW_INVENTORY="$tmp/inv.json" \
    python3 "$repo_root/ci/macos-brewfile-check.py" "$tmp/brew-locked" "$tmp/Brewfile.ok"

# Verify every tracked Brewfile has only supported directives/conditions.
python3 - "$repo_root" "$tmp/brew-locked" << 'PY'
import subprocess, sys
from pathlib import Path

root = Path(sys.argv[1])
brew = sys.argv[2]
brewfiles = sorted((root / "brewfiles").glob("Brewfile.*"))
assert brewfiles, "no tracked Brewfiles found"
proc = subprocess.run(
    [sys.executable, str(root / "ci/macos-brewfile-check.py"), brew, *[str(p) for p in brewfiles]],
    capture_output=True,
    text=True,
)
for line in proc.stderr.splitlines():
    assert "unsupported Brewfile" not in line, f"Brewfile parser rejected tracked file: {line}"
PY

echo "macOS CI guard tests passed"
