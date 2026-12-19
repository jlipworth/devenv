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

# 4. Every .woodpecker/*.yml must parse cleanly (if PyYAML is present) and keep
# every makefile prereq-layers-all target covered by .woodpecker/layers.yml.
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
missing = [t for t in targets if f"make {t}" not in layers_yml]
assert not missing, f"layers.yml is missing prereq-layers-all targets: {missing}"

try:
    import yaml  # type: ignore
except ModuleNotFoundError:
    yaml = None

if yaml is not None:
    for path in sorted((root / ".woodpecker").glob("*.yml")):
        data = yaml.safe_load(path.read_text(encoding="utf-8"))
        assert isinstance(data, dict) and "steps" in data, f"invalid workflow: {path}"
PY

echo "Layer optimization and CI coverage specs passed"
