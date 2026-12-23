#!/usr/bin/env bash
# Verify installer batching, shared uv/npm helpers, and Woodpecker pipeline invariants.
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd -P)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/layer-optimizations-spec.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/bin" "$tmp/home"

# 1. install_packages must batch missing packages into one invocation and refresh
# package metadata at most once per process.
cat > "$tmp/bin/uname" << 'EOF'
#!/usr/bin/env bash
printf 'Darwin\n'
EOF
cat > "$tmp/bin/brew" << 'EOF'
#!/usr/bin/env bash
printf 'brew %s\n' "$*" >> "$OPT_TEST_LOG"
case "${1:-}" in
    list) exit 1 ;;
    *) exit 0 ;;
esac
EOF
chmod +x "$tmp/bin/"*

export OPT_TEST_LOG="$tmp/brew.log"
HOME="$tmp/home" GNU_DIR="$repo_root" PATH="$tmp/bin:/usr/bin:/bin" CI=true \
    bash -c '
        source "$GNU_DIR/common_utils.sh"
        install_packages pkg-alpha pkg-beta pkg-gamma
        install_packages pkg-delta
    ' > "$tmp/install-pkgs.out" 2>&1

[[ "$(grep -c '^brew update$' "$OPT_TEST_LOG")" == 1 ]]
grep -Fxq 'brew install pkg-alpha pkg-beta pkg-gamma' "$OPT_TEST_LOG"
grep -Fxq 'brew install pkg-delta' "$OPT_TEST_LOG"

# 1b. A skipped CI refresh (when all packages were already installed) or a failed
# refresh must NOT be memoized as updated.
cat > "$tmp/bin/already-present" << 'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$tmp/bin/already-present"
export OPT_TEST_LOG="$tmp/brew-memo.log"
HOME="$tmp/home" GNU_DIR="$repo_root" PATH="$tmp/bin:/usr/bin:/bin" CI=true \
    bash -c '
        source "$GNU_DIR/common_utils.sh"
        install_packages already-present
        install_packages pkg-missing-later
    ' > /dev/null 2>&1
[[ "$(grep -c '^brew update$' "$OPT_TEST_LOG")" == 1 ]]
grep -Fxq 'brew install pkg-missing-later' "$OPT_TEST_LOG"

# 2. npm_install_global must batch packages into one npm call and export
# npm_config_fund/audit=false without mutating CLI flags.
cat > "$tmp/bin/npm" << 'EOF'
#!/usr/bin/env bash
printf 'fund=%s audit=%s npm %s\n' "${npm_config_fund:-unset}" "${npm_config_audit:-unset}" "$*" >> "$OPT_TEST_LOG"
exit "${NPM_BATCH_EXIT:-0}"
EOF
chmod +x "$tmp/bin/npm"

export OPT_TEST_LOG="$tmp/npm.log"
HOME="$tmp/home" GNU_DIR="$repo_root" PATH="$tmp/bin:/usr/bin:/bin" \
    bash -c '
        source "$GNU_DIR/common_utils.sh"
        npm_install_global typescript prettier eslint
    ' > /dev/null 2>&1
grep -Fxq 'fund=false audit=false npm install -g typescript prettier eslint' "$OPT_TEST_LOG"

# 3. install_python_requirements_tools must install every non-comment spec from
# requirements.txt via uv when available.
cat > "$tmp/bin/uv" << 'EOF'
#!/usr/bin/env bash
printf 'uv %s\n' "$*" >> "$OPT_TEST_LOG"
EOF
chmod +x "$tmp/bin/uv"

export OPT_TEST_LOG="$tmp/uv.log"
HOME="$tmp/home" GNU_DIR="$repo_root" PATH="$tmp/bin:/usr/bin:/bin" \
    bash -c '
        source "$GNU_DIR/common_utils.sh"
        install_python_requirements_tools uv false
    ' > /dev/null 2>&1
grep -Fq 'uv tool install --force pyright>=' "$OPT_TEST_LOG"
grep -Fq 'uv tool install --force ruff>=' "$OPT_TEST_LOG"
grep -Fq 'uv tool install --force jupytext>=' "$OPT_TEST_LOG"

# 3b. Empty/comments-only requirements.txt must work under set -u (Bash 3.2),
# and uv failures must propagate non-zero status.
empty_req_dir="$tmp/empty-req"
mkdir -p "$empty_req_dir"
printf '# only comments\n\n' > "$empty_req_dir/requirements.txt"
HOME="$tmp/home" GNU_DIR="$repo_root" PATH="$tmp/bin:/usr/bin:/bin" \
    bash -euo pipefail -c '
        source "$GNU_DIR/common_utils.sh"
        GNU_DIR="'"$empty_req_dir"'"
        install_python_requirements_tools uv false
    ' > /dev/null 2>&1

cat > "$tmp/bin/uv-fail-dir-uv" << 'EOF'
#!/usr/bin/env bash
exit 1
EOF
mkdir -p "$tmp/uv-fail-bin"
cp "$tmp/bin/uname" "$tmp/bin/brew" "$tmp/uv-fail-bin/"
mv "$tmp/bin/uv-fail-dir-uv" "$tmp/uv-fail-bin/uv"
chmod +x "$tmp/uv-fail-bin/uv"
if HOME="$tmp/home" GNU_DIR="$repo_root" PATH="$tmp/uv-fail-bin:/usr/bin:/bin" \
    bash -c '
        source "$GNU_DIR/common_utils.sh"
        install_python_requirements_tools uv false
    ' > /dev/null 2>&1; then
    echo "install_python_requirements_tools must fail when uv tool install fails" >&2
    exit 1
fi

# 3c. ensure_uv_installed must fail when download fails (no silent curl | sh):
# under Linux NO_ADMIN it fails immediately; on Darwin it falls back to pipx
# and propagates pipx install failure.
mkdir -p "$tmp/no-uv-linux" "$tmp/no-uv-darwin"
printf '#!/usr/bin/env bash\nprintf "Linux\\n"\n' > "$tmp/no-uv-linux/uname"
printf '#!/usr/bin/env bash\nexit 1\n' > "$tmp/no-uv-linux/brew"
printf '#!/usr/bin/env bash\nexit 22\n' > "$tmp/no-uv-linux/curl"
chmod +x "$tmp/no-uv-linux/"*
if HOME="$tmp/home-no-uv-linux" GNU_DIR="$repo_root" PATH="$tmp/no-uv-linux:/usr/bin:/bin" \
    NO_ADMIN=true "$repo_root/prereq_packages.sh" install_python_prereqs > /dev/null 2>&1; then
    echo "install_python_prereqs must fail when uv bootstrap fails under Linux NO_ADMIN" >&2
    exit 1
fi

cp "$tmp/bin/uname" "$tmp/no-uv-darwin/"
printf '#!/usr/bin/env bash\nexit 1\n' > "$tmp/no-uv-darwin/brew"
printf '#!/usr/bin/env bash\nexit 22\n' > "$tmp/no-uv-darwin/curl"
printf '#!/usr/bin/env bash\nexit 1\n' > "$tmp/no-uv-darwin/pipx"
chmod +x "$tmp/no-uv-darwin/"*
if HOME="$tmp/home-no-uv-darwin" GNU_DIR="$repo_root" PATH="$tmp/no-uv-darwin:/usr/bin:/bin" \
    "$repo_root/prereq_packages.sh" install_python_prereqs > /dev/null 2>&1; then
    echo "install_python_prereqs must fail when uv fails and pipx fallback fails" >&2
    exit 1
fi

# 4. Every .woodpecker/*.yml must parse cleanly (if PyYAML is present), keep
# every makefile prereq-layers-all target covered by .woodpecker/layers.yml
# (exact target match, not substring), and avoid top-level excludes that shadow
# step-level includes.
python3 - "$repo_root" << 'PY'
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
makefile = (root / "makefile").read_text(encoding="utf-8")
match = re.search(r"^prereq-layers-all:\s*(.+)$", makefile, re.MULTILINE)
assert match, "prereq-layers-all target not found in makefile"
targets = match.group(1).split()

layers_yml = (root / ".woodpecker/layers.yml").read_text(encoding="utf-8")
missing = [
    t for t in targets
    if not re.search(rf"(^|\s)make\s+{re.escape(t)}(\s|$)", layers_yml, re.MULTILINE)
]
assert not missing, f"layers.yml is missing prereq-layers-all targets: {missing}"

try:
    import yaml  # type: ignore
except ModuleNotFoundError:
    yaml = None

if yaml is not None:
    for path in sorted((root / ".woodpecker").glob("*.yml")):
        data = yaml.safe_load(path.read_text(encoding="utf-8"))
        assert isinstance(data, dict) and "steps" in data, f"invalid workflow: {path}"
    layers_data = yaml.safe_load(layers_yml)
    top_excludes = []
    for cond in layers_data.get("when", []):
        if isinstance(cond, dict) and isinstance(cond.get("path"), dict):
            top_excludes.extend(cond["path"].get("exclude", []))
    def glob_matches(path_str: str, pattern: str) -> bool:
        # Path-segment-aware glob: `*` does not cross `/`, `**` crosses `/`.
        parts = []
        i = 0
        while i < len(pattern):
            if pattern[i : i + 2] == "**":
                parts.append(".*")
                i += 2
            elif pattern[i] == "*":
                parts.append("[^/]*")
                i += 1
            elif pattern[i] == "?":
                parts.append("[^/]")
                i += 1
            else:
                parts.append(re.escape(pattern[i]))
                i += 1
        return re.fullmatch("".join(parts), path_str) is not None

    for must_reach in (".claude_global.md", ".codex_instructions.md", "tests/nvim/run_nvim_tests.sh"):
        blocked = [pat for pat in top_excludes if glob_matches(must_reach, pat)]
        assert not blocked, f"layers.yml top-level exclude {blocked} shadows {must_reach}"

    # Every layers/*.sh file must be referenced by at least one step in layers.yml.
    layer_files = sorted(f"layers/{p.name}" for p in (root / "layers").glob("*.sh"))
    assert layer_files, "no layers/*.sh files found"
    referenced = set()
    for step in layers_data["steps"]:
        for cond in step.get("when", []):
            if isinstance(cond, dict) and isinstance(cond.get("path"), dict):
                referenced.update(cond["path"].get("include", []))
    uncovered = [lf for lf in layer_files if lf not in referenced]
    assert not uncovered, f"layers/*.sh files not wired into .woodpecker/layers.yml: {uncovered}"
PY

# 5. Fast-path activate_default_node resolves ~/.nvm/alias/default directly
# without sourcing nvm.sh (the mock nvm.sh fails if sourced).
nvm_home="$tmp/nvm-fast-home"
nvm_ver_bin="$nvm_home/.nvm/versions/node/v26.4.0/bin"
mkdir -p "$nvm_home/.nvm/alias" "$nvm_ver_bin"
printf '26\n' > "$nvm_home/.nvm/alias/default"
printf 'echo "nvm.sh should not be sourced on direct alias hit" >&2; exit 99\n' > "$nvm_home/.nvm/nvm.sh"
for tool in node npm; do
    printf '#!/usr/bin/env bash\necho fast-%s\n' "$tool" > "$nvm_ver_bin/$tool"
    chmod +x "$nvm_ver_bin/$tool"
done
env -u NVM_BIN -u NVM_DIR HOME="$nvm_home" GNU_DIR="$repo_root" PATH="$tmp/bin:/usr/bin:/bin" \
    bash -c '
        source "$GNU_DIR/common_utils.sh"
        [[ "$NVM_BIN" == "'"$nvm_ver_bin"'" ]]
        [[ "$(node)" == fast-node && "$(npm)" == fast-npm ]]
    '

# 6. prereq_packages.sh supports multi-target dispatch, records per-target
# timings when PREREQ_TIMING_LOG is set, and rejects unknown targets.
timing_log="$tmp/timings.tsv"
multi_out="$(PREREQ_TIMING_LOG="$timing_log" HOME="$tmp/home" GNU_DIR="$repo_root" PATH="$tmp/bin:/usr/bin:/bin" \
    "$repo_root/prereq_packages.sh" install_html_css_support install_html_css_support)"
[[ "$(printf '%s\n' "$multi_out" | grep -c 'vscode-langservers-extracted')" == 2 ]]
[[ "$(grep -c $'\tinstall_html_css_support$' "$timing_log")" == 2 ]]
if HOME="$tmp/home" GNU_DIR="$repo_root" PATH="$tmp/bin:/usr/bin:/bin" \
    "$repo_root/prereq_packages.sh" install_html_css_support nonexistent_fn > /dev/null 2>&1; then
    echo "multi-target dispatch unexpectedly accepted unknown target" >&2
    exit 1
fi

# 7. Shared PowerShell helper file exists and is dot-sourced by both Windows scripts.
[[ -f "$repo_root/windows-common.ps1" ]]
grep -q 'windows-common\.ps1' "$repo_root/setup-dev-tools.ps1"
grep -q 'windows-common\.ps1' "$repo_root/install-windows-terminal-tooling.ps1"

# 8. install_markdown_support skips Puppeteer downloads during npm install and
# explicitly installs chrome-headless-shell outside CI (npm 11.20+/12+ blocks
# Puppeteer's postinstall script by default).
md_bin="$tmp/md-bin"
md_npm_root="$tmp/md-npm-root"
md_puppeteer_installer="$md_npm_root/@mermaid-js/mermaid-cli/node_modules/puppeteer/install.mjs"
mkdir -p "$md_bin" "$(dirname "$md_puppeteer_installer")"
: > "$md_puppeteer_installer"
cp "$tmp/bin/uname" "$tmp/bin/brew" "$md_bin/"
cat > "$md_bin/npm" << EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == "root" && "\${2:-}" == "-g" ]]; then
    printf '%s\n' "$md_npm_root"
    exit 0
fi
printf 'skip=%s npm %s\n' "\${PUPPETEER_SKIP_DOWNLOAD:-unset}" "\$*" >> "\$OPT_TEST_LOG"
EOF
cat > "$md_bin/node" << 'EOF'
#!/usr/bin/env bash
printf 'chrome_skip=%s node %s\n' "${PUPPETEER_CHROME_SKIP_DOWNLOAD:-unset}" "$*" >> "$OPT_TEST_LOG"
EOF
chmod +x "$md_bin/npm" "$md_bin/node"

export OPT_TEST_LOG="$tmp/md-local.log"
HOME="$tmp/home" GNU_DIR="$repo_root" PATH="$md_bin:/usr/bin:/bin" CI=false \
    "$repo_root/prereq_packages.sh" install_markdown_support > /dev/null 2>&1
grep -Fxq 'skip=true npm install -g @mermaid-js/mermaid-cli' "$OPT_TEST_LOG"
grep -Fxq "chrome_skip=true node $md_puppeteer_installer" "$OPT_TEST_LOG"

export OPT_TEST_LOG="$tmp/md-ci.log"
HOME="$tmp/home" GNU_DIR="$repo_root" PATH="$md_bin:/usr/bin:/bin" CI=true \
    "$repo_root/prereq_packages.sh" install_markdown_support > /dev/null 2>&1
grep -Fxq 'skip=true npm install -g @mermaid-js/mermaid-cli' "$OPT_TEST_LOG"
if grep -Fq 'node ' "$OPT_TEST_LOG"; then
    echo "install_markdown_support must not run Puppeteer browser installer in CI" >&2
    exit 1
fi

echo "Layer optimization and CI coverage specs passed"
