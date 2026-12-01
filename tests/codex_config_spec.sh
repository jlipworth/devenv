#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/codex-config-spec.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

(
    cd "$repo_root"
    ./check_codex_config.sh
) > "$tmp/guard.log"

mkdir -p "$tmp/darwin-home/.codex" "$tmp/linux-home/.codex"
cat > "$tmp/darwin-home/.codex/config.toml" << 'EOF'
model = "local-old-value"
service_tier = "priority"
model_reasoning_effort = "low"
model_instructions_file = "~/.codex/instructions.md"
approval_policy = "never"
notify = ["/Applications/Some.app/wrapper", "turn-ended"]

[tui]
screen_reader_detection_done = true

[plugins."browser@openai-bundled"]
enabled = true

[projects."/tmp/one"]
trust_level = "trusted"

[mcp_servers.safari-mcp]
command = "stale-command"
enabled_tools = ["evaluate_javascript"]

[projects."/tmp/two"]
trust_level = "trusted"

  [profiles.work] # indented local profile
model = "work-only"
EOF

# State left by older installs: the instructions link that fed
# model_instructions_file, and an empty AGENTS.md placeholder.
ln -s "$repo_root/.codex_instructions.md" "$tmp/darwin-home/.codex/instructions.md"
: > "$tmp/darwin-home/.codex/AGENTS.md"

# Exercise only the config installer: no CLI installs and no Safari/WebDriver session.
HOME="$tmp/darwin-home" GNU_DIR="$repo_root" CODEX_CONFIG_OS=Darwin \
    "$repo_root/prereq_packages.sh" install_codex_config > "$tmp/install.log"

python3 - "$tmp/darwin-home/.codex/config.toml" << 'PY'
import re
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    text = handle.read()

assert '[projects."/tmp/one"]\ntrust_level = "trusted"' in text
assert '[projects."/tmp/two"]\ntrust_level = "trusted"' in text
assert text.count("[projects.") == 2
assert "stale-command" not in text
assert "evaluate_javascript" not in text

# Repo-defined keys win; local-only keys and tables survive. The repo leaves
# model choice to each machine, so a local model is kept.
assert 'model = "local-old-value"' in text
assert text.split("[agents]", 1)[0].count('\nmodel = "local-old-value"') == 1
assert '  [profiles.work] # indented local profile\nmodel = "work-only"' in text
assert 'approval_policy = "never"' in text
assert 'notify = ["/Applications/Some.app/wrapper", "turn-ended"]' in text
assert text.count("[tui]") == 1
tui = re.search(r"(?ms)^\[tui\]\n(.*?)(?=^\[|\Z)", text).group(1)
assert "screen_reader_detection_done = true" in tui
assert "notifications = true" in tui
assert '[plugins."browser@openai-bundled"]\nenabled = true' in text
# A stale local Fast toggle and low effort are reset to the shared defaults.
settings = [line for line in text.splitlines() if not line.startswith("#")]
assert [line for line in settings if "service_tier" in line] == ['service_tier = "default"']
assert [line for line in settings if line.startswith("model_reasoning_effort")] == [
    'model_reasoning_effort = "medium"'
]
# The legacy key pointed at the link the installer retires.
assert "model_instructions_file" not in text

expected = "\n".join(
    [
        'command = "/usr/bin/safaridriver"',
        'args = ["--mcp"]',
        'enabled_tools = ["create_tab", "list_tabs", "switch_tab", "page_info", '
        '"get_page_content", "screenshot", "wait_for_navigation", '
        '"page_interactions", "close_tab"]',
    ]
)
matches = re.findall(
    r"(?ms)^\[mcp_servers\.safari-mcp\]\n(.*?)(?=^\[|\Z)", text
)
assert len(matches) == 1
assert matches[0].strip() == expected
PY

[[ ! -e "$tmp/darwin-home/.codex/instructions.md" && ! -L "$tmp/darwin-home/.codex/instructions.md" ]]
[[ "$(readlink "$tmp/darwin-home/.codex/AGENTS.md")" == "$repo_root/.claude_global.md" ]]

# A second install must be idempotent and continue preserving project trust.
cp "$tmp/darwin-home/.codex/config.toml" "$tmp/first-install.toml"
HOME="$tmp/darwin-home" GNU_DIR="$repo_root" CODEX_CONFIG_OS=Darwin \
    "$repo_root/prereq_packages.sh" install_codex_config > "$tmp/reinstall.log"
cmp "$tmp/first-install.toml" "$tmp/darwin-home/.codex/config.toml"

# Non-macOS installs must remain valid without referencing Apple's executable,
# including when an older install left a Safari table behind.
cat > "$tmp/linux-home/.codex/config.toml" << 'EOF'
[mcp_servers.safari-mcp]
command = "/usr/bin/safaridriver"
EOF
HOME="$tmp/linux-home" GNU_DIR="$repo_root" CODEX_CONFIG_OS=Linux \
    "$repo_root/prereq_packages.sh" install_codex_config > "$tmp/linux-install.log"
if grep -Eq 'safari-mcp|safaridriver' "$tmp/linux-home/.codex/config.toml"; then
    echo "non-macOS Codex config must omit the Safari MCP server" >&2
    exit 1
fi

# The merge helper must run on the oldest supported python3 (macOS ships 3.9).
if [[ -x /usr/bin/python3 ]]; then
    /usr/bin/python3 "$repo_root/bin/codex-config-merge" "$repo_root/.codex_config.toml" \
        "$tmp/darwin-home/.codex/config.toml" > /dev/null
fi

# Unsupported TOML (multi-line strings) leaves the existing config untouched.
mkdir -p "$tmp/odd-home/.codex"
printf 'model_instructions_file = "~/.codex/instructions.md"\ndeveloper_instructions = """\nhello\n"""\n' \
    > "$tmp/odd-home/.codex/config.toml"
ln -s "$repo_root/.codex_instructions.md" "$tmp/odd-home/.codex/instructions.md"
cp "$tmp/odd-home/.codex/config.toml" "$tmp/odd-before.toml"
HOME="$tmp/odd-home" GNU_DIR="$repo_root" CODEX_CONFIG_OS=Darwin \
    "$repo_root/prereq_packages.sh" install_codex_config > "$tmp/odd-install.log" 2>&1
cmp "$tmp/odd-before.toml" "$tmp/odd-home/.codex/config.toml"
grep -q "left it unchanged" "$tmp/odd-install.log"
# The unchanged config still names the legacy link, so it must survive.
[[ -L "$tmp/odd-home/.codex/instructions.md" ]]

# Failed transformations must preserve a user's symlink and the target bytes.
mv "$tmp/odd-home/.codex/config.toml" "$tmp/odd-target.toml"
ln -s "$tmp/odd-target.toml" "$tmp/odd-home/.codex/config.toml"
HOME="$tmp/odd-home" GNU_DIR="$repo_root" CODEX_CONFIG_OS=Darwin \
    "$repo_root/prereq_packages.sh" install_codex_config > "$tmp/symlink-install.log" 2>&1
[[ -L "$tmp/odd-home/.codex/config.toml" ]]
if HOME="$tmp/odd-home" python3 "$repo_root/bin/use-native-ai-notifications" > "$tmp/odd-migrate.log" 2>&1; then
    echo "Unsupported notification config was accepted" >&2
    exit 1
fi
cmp "$tmp/odd-before.toml" "$tmp/odd-target.toml"

# Each table keeps its own keys. A header comment, indentation, and a
# multiline local array must survive migration and a second run.
mkdir -p "$tmp/migrate/.codex"
config="$tmp/migrate/.codex/config.toml"
cat > "$config" << 'EOF'
notify = ["ai-notify-if-unfocused"]

  [tui] # display options
  notifications = false
  status_line = [
    "model",
  ]
  [profiles.work] # profile overrides
  notify = ["ai-notify-if-unfocused"]
  notifications = false
EOF
HOME="$tmp/migrate" python3 "$repo_root/bin/use-native-ai-notifications"
grep -Fxq '  [tui] # display options' "$config"
[[ "$(grep -c 'ai-notify-if-unfocused' "$config")" == 1 ]]
python3 - "$config" << 'PY'
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text()
expected = [
    'notification_condition = "unfocused"', 'notifications = true',
    '  status_line = [', '    "model",', '  ]',
]
assert text.split('  [tui] # display options\n')[1].split('  [profiles.work]')[0].splitlines() == expected
assert text.endswith('  notify = ["ai-notify-if-unfocused"]\n  notifications = false\n')
PY
cp "$config" "$tmp/first-migration.toml"
HOME="$tmp/migrate" python3 "$repo_root/bin/use-native-ai-notifications"
cmp "$config" "$tmp/first-migration.toml"

# full-setup reaches prereq-layers-all, whose ai-tools layer invokes this installer.
make -C "$repo_root" -n full-setup > "$tmp/full-setup-dry-run.log"
grep -q './prereq_packages.sh install_ai_tools' "$tmp/full-setup-dry-run.log"
grep -q 'make neovim' "$tmp/full-setup-dry-run.log"

echo "Codex config install tests passed"
