# shellcheck shell=bash
# Layer installer module: ai_tools

remove_codex_npm_shim() {
    if ! command -v npm &> /dev/null; then
        return 0
    fi

    # common_utils.sh exports npm_config_prefix on Linux to a script-local dir
    # ($HOME/.npm-global), but an npm-installed codex shim usually lives in
    # npm's *default* global prefix (the active nvm node, where an interactive
    # `npm install -g` lands). Query/uninstall against both prefixes so the
    # native binary always wins PATH resolution regardless of where the shim
    # was installed, then restore the script's override for later npm calls.
    local saved_npm_config_prefix="${npm_config_prefix-}"
    local saved_NPM_CONFIG_PREFIX="${NPM_CONFIG_PREFIX-}"
    local prefix
    for prefix in default "$saved_npm_config_prefix"; do
        case "$prefix" in
            default) unset npm_config_prefix NPM_CONFIG_PREFIX ;;
            "") continue ;;
            *) export npm_config_prefix="$prefix" ;;
        esac

        if npm list -g --depth=0 @openai/codex &> /dev/null; then
            log "Removing npm-installed @openai/codex so the native binary wins PATH resolution..."
            npm uninstall -g @openai/codex || log "Failed to remove npm-installed @openai/codex." "WARNING"
        fi
    done

    if [[ -n "$saved_npm_config_prefix" ]]; then
        export npm_config_prefix="$saved_npm_config_prefix"
    else
        unset npm_config_prefix
    fi
    [[ -n "$saved_NPM_CONFIG_PREFIX" ]] && export NPM_CONFIG_PREFIX="$saved_NPM_CONFIG_PREFIX"
}

codex_remote_control_enabled() {
    local settings="$HOME/.codex/app-server-daemon/settings.json"

    [[ -f "$settings" ]] || return 1
    grep -q '"remoteControlEnabled"[[:space:]]*:[[:space:]]*true' "$settings"
}

restart_codex_app_server_daemon() {
    command -v codex &> /dev/null || return 0
    codex_remote_control_enabled || return 0

    # The installer swaps ~/.codex/packages/standalone/current out from under any
    # running app-server, leaving a daemon on the old binary still holding the
    # control socket. Worse, an IDE/SSH `codex app-server proxy` spawns its own
    # app-server *without* --remote-control whenever it reaches a free socket
    # first, and that squatter makes `codex remote-control start` fail for good.
    # Clear both (plus the updater loop, which outlives `remote-control stop`),
    # then reclaim the socket with a remote-control-enabled daemon.
    log "Restarting the Codex app-server daemon on the freshly installed binary..."
    codex remote-control stop &> /dev/null || true
    pkill -f 'codex .*app-server --listen' 2> /dev/null || true
    pkill -f 'app-server daemon pid-update-loop' 2> /dev/null || true
    sleep 1
    rm -f "$HOME/.codex/app-server-control/app-server-control.sock"
    rm -f "$HOME"/.codex/app-server-daemon/*.pid

    # A daemon restarted this abruptly can come up before its backend connection
    # re-registers, so the first start reports "the connection is errored". That
    # settles on its own; give it one retry before warning.
    local attempt
    for attempt in 1 2; do
        if codex remote-control start; then
            log "Codex remote-control daemon restarted." "SUCCESS"
            return 0
        fi
        [[ "$attempt" == 1 ]] && sleep 15
    done

    log "Failed to restart Codex remote control; run 'codex remote-control start' by hand." "WARNING"
}

install_codex_cli_native() {
    log "Installing Codex CLI via the official standalone installer..."

    local installer
    installer="$(mktemp "${TMPDIR:-/tmp}/codex-install.XXXXXX")"

    if ! curl -fsSL https://chatgpt.com/codex/install.sh -o "$installer"; then
        rm -f "$installer"
        log "Failed to download the official Codex standalone installer." "WARNING"
        return 1
    fi

    if ! CODEX_NON_INTERACTIVE=1 sh "$installer"; then
        rm -f "$installer"
        log "Codex CLI standalone installation failed." "WARNING"
        return 1
    fi
    rm -f "$installer"

    add_to_path "$HOME/.local/bin" "Local user binaries"
    remove_codex_npm_shim

    # Migrate older setups to one user-facing Codex installation. The copy
    # embedded in ChatGPT.app is app-owned and intentionally left untouched.
    # Never mutate host Homebrew in read-only macOS CI.
    if [[ "$OS" == "Darwin" && "${MACOS_CI:-false}" != "true" ]] && command -v brew &> /dev/null && brew list --cask codex &> /dev/null; then
        log "Removing the redundant Homebrew Codex cask; standalone Codex owns ~/.local/bin/codex..."
        brew uninstall --cask codex || log "Failed to remove the redundant Codex cask." "WARNING"
    fi

    if [[ -x "$HOME/.local/bin/codex" ]]; then
        log "Codex CLI $("$HOME/.local/bin/codex" --version) standalone install complete." "SUCCESS"
    else
        log "Codex CLI installer completed but ~/.local/bin/codex is unavailable." "WARNING"
        return 1
    fi

    restart_codex_app_server_daemon
}

install_codex_config() {
    # Merge the repo's base config into ~/.codex/config.toml (copy, not
    # symlink): repo-defined keys win, local-only keys and tables survive.
    log "Setting up Codex config..."
    mkdir -p "$HOME/.codex"
    if [[ -f "$GNU_DIR/.codex_config.toml" ]]; then
        local codex_target="$HOME/.codex/config.toml"
        local codex_config_os="${CODEX_CONFIG_OS:-$OS}"
        local codex_base codex_tmp
        codex_base="$(mktemp "$HOME/.codex/config.base.XXXXXX")"
        codex_tmp="$(mktemp "$HOME/.codex/config.toml.XXXXXX")"

        # Build the shared base config. Safari's MCP transport exists only on
        # macOS, so omit its table elsewhere rather than leaving Codex to spawn
        # a missing /usr/bin/safaridriver executable at startup.
        sed '/^\[projects\./,$d' "$GNU_DIR/.codex_config.toml" |
            awk -v install_safari="$([[ "$codex_config_os" == "Darwin" ]] && printf 1 || printf 0)" '
                $0 == "[mcp_servers.safari-mcp]" && !install_safari {
                    skip_safari = 1
                    next
                }
                skip_safari && /^\[/ { skip_safari = 0 }
                !skip_safari { print }
            ' > "$codex_base"

        local merge_args=()
        [[ "$codex_config_os" != "Darwin" ]] && merge_args+=(--drop mcp_servers.safari-mcp)
        local local_config="/dev/null"
        if [[ -s "$codex_target" ]]; then
            local_config="$codex_target"
        fi

        # Repo-defined keys (including the Safari MCP allowlist) replace stale
        # local values; local-only settings such as [projects.*] trust, Codex
        # app plugins, and model/approval overrides are preserved.
        if python3 "$GNU_DIR/bin/codex-config-merge" ${merge_args[@]+"${merge_args[@]}"} \
            "$codex_base" "$local_config" > "$codex_tmp"; then
            mv "$codex_tmp" "$codex_target"
            log "Merged Codex config (repo settings synced, local settings preserved)."
        else
            rm -f "$codex_tmp"
            log "Could not merge $codex_target; left it unchanged." "WARNING"
        fi
        rm -f "$codex_base"
    else
        log "Codex config not found at $GNU_DIR/.codex_config.toml" "WARNING"
    fi
    # Codex reads global instructions from ~/.codex/AGENTS.md; share the same
    # file Claude Code gets as ~/.claude/CLAUDE.md.
    local global_instructions="$GNU_DIR/.claude_global.md"
    local codex_agents="$HOME/.codex/AGENTS.md"
    # Retire the old ~/.codex/instructions.md link. It fed model_instructions_file,
    # which replaced Codex's built-in instructions instead of adding to them.
    # (.codex_instructions.md stays as a symlink to .claude_global.md so machines
    # whose config.toml still names that file keep working until they re-run this.)
    # Keep it while config.toml still names it (e.g. the merge was refused).
    if [[ -L "$HOME/.codex/instructions.md" ]] &&
        [[ "$(readlink "$HOME/.codex/instructions.md")" == "$GNU_DIR/"* ]] &&
        ! grep -Eq '^[[:space:]]*model_instructions_file[[:space:]]*=.*instructions\.md' \
            "$HOME/.codex/config.toml" 2> /dev/null; then
        rm -f "$HOME/.codex/instructions.md"
    fi
    if [[ ! -f "$global_instructions" ]]; then
        log "Global agent instructions not found at $global_instructions" "WARNING"
    elif [[ -s "$codex_agents" && ! -L "$codex_agents" ]]; then
        # Never clobber hand-written instructions.
        log "Keeping existing non-empty $codex_agents; not linking repo global instructions." "WARNING"
    else
        ln -sf "$global_instructions" "$codex_agents"
        log "Symlinked Codex global instructions (AGENTS.md)."
    fi
}

install_claude_safari_mcp() {
    # Register Apple's Safari MCP server (safaridriver --mcp) with Claude Code
    # and the Claude desktop app (Cowork), mirroring [mcp_servers.safari-mcp]
    # in .codex_config.toml. Both configs are JSON files that the apps rewrite
    # themselves, so merge one key in place rather than copying or symlinking.
    # macOS-only: /usr/bin/safaridriver does not exist elsewhere.
    local config_os="${CODEX_CONFIG_OS:-$OS}"
    if [[ "$config_os" != "Darwin" ]]; then
        log "Skipping Safari MCP registration for Claude (macOS only)."
        return 0
    fi
    if ! command -v python3 > /dev/null 2>&1; then
        log "python3 not found; cannot register Safari MCP for Claude." "WARNING"
        return 0
    fi
    log "Registering Safari MCP server with Claude Code and Claude Desktop..."
    local claude_code_config="${CLAUDE_CODE_USER_CONFIG:-$HOME/.claude.json}"
    local claude_desktop_config="${CLAUDE_DESKTOP_CONFIG:-$HOME/Library/Application Support/Claude/claude_desktop_config.json}"
    local claude_settings="${CLAUDE_SETTINGS:-$HOME/.claude/settings.json}"
    local safaridriver="${SAFARIDRIVER_BIN:-/usr/bin/safaridriver}"
    python3 - "$claude_code_config" "$claude_desktop_config" "$claude_settings" "$safaridriver" << 'PY'
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

claude_code_config, claude_desktop_config, claude_settings, safaridriver = map(Path, sys.argv[1:5])
SERVER = "safari-mcp"
COMMAND = "/usr/bin/safaridriver"
ARGS = ["--mcp"]
# Keep in sync with enabled_tools in .codex_config.toml (check_codex_config.sh).
ALLOWED = [
    "create_tab", "list_tabs", "switch_tab", "page_info", "get_page_content",
    "screenshot", "wait_for_navigation", "page_interactions", "close_tab",
]


def load(path):
    if not path.exists() or path.stat().st_size == 0:
        return {}
    return json.loads(path.read_text(encoding="utf-8"))


def save(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=path.name + ".")
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        json.dump(data, handle, indent=2)
        handle.write("\n")
    os.replace(tmp, path)


def register(path, entry, label):
    data = load(path)
    servers = data.setdefault("mcpServers", {})
    if servers.get(SERVER) == entry:
        print(f"{label}: {SERVER} already registered")
        return
    servers[SERVER] = entry
    save(path, data)
    print(f"{label}: registered {SERVER} in {path}")


# Claude Code stores user-scope MCP servers in ~/.claude.json (same as
# `claude mcp add --scope user`); Claude Desktop uses claude_desktop_config.json.
register(claude_code_config, {"type": "stdio", "command": COMMAND, "args": ARGS, "env": {}}, "Claude Code")
register(claude_desktop_config, {"command": COMMAND, "args": ARGS}, "Claude Desktop")


def list_tools():
    """Ask safaridriver --mcp for its tool names over stdio JSON-RPC."""
    if not safaridriver.exists():
        return None
    msgs = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
            "protocolVersion": "2025-06-18", "capabilities": {},
            "clientInfo": {"name": "devenv-install", "version": "0"}}},
        {"jsonrpc": "2.0", "method": "notifications/initialized"},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}},
    ]
    payload = "".join(json.dumps(m) + "\n" for m in msgs)
    try:
        proc = subprocess.run([str(safaridriver), *ARGS], input=payload, capture_output=True,
                              text=True, timeout=20)
    except (OSError, subprocess.TimeoutExpired):
        return None
    for line in proc.stdout.splitlines():
        try:
            msg = json.loads(line)
        except ValueError:
            continue
        if msg.get("id") == 2 and "result" in msg:
            return sorted(t["name"] for t in msg["result"].get("tools", []))
    return None


# Claude Code has no per-server enabled_tools; enforce the Codex allowlist by
# denying every other tool the server advertises (permissions.deny wins over
# allow). Tool names are discovered live so new safaridriver tools stay denied.
tools = list_tools()
if tools is None:
    print("WARNING: could not enumerate safaridriver --mcp tools; Claude Code deny-list not updated", file=sys.stderr)
    sys.exit(0)
prefix = f"mcp__{SERVER}__"
wanted_deny = sorted(prefix + t for t in tools if t not in ALLOWED)
wanted_allow = sorted(prefix + t for t in ALLOWED if t in tools)
settings = load(claude_settings)
perms = settings.setdefault("permissions", {})
deny = [d for d in perms.get("deny", []) if not d.startswith(prefix)] + wanted_deny
allow = [a for a in perms.get("allow", []) if not a.startswith(prefix)] + wanted_allow
changed = deny != perms.get("deny", []) or allow != perms.get("allow", [])
perms["deny"], perms["allow"] = deny, allow
if changed:
    save(claude_settings, settings)
    print(f"Claude Code: allow {len(wanted_allow)} / deny {len(wanted_deny)} {SERVER} tools in {claude_settings}")
else:
    print("Claude Code: safari-mcp tool permissions already current")
PY
}

# Remove a globally installed npm package from every prefix it may have landed
# in (Homebrew node, /usr/local, ~/.npm-global, each nvm version). Usage:
#   remove_legacy_npm_global_package <npm-package> <label> [override-prefix]
remove_legacy_npm_global_package() {
    local package="$1"
    local label="$2"
    local override_prefix="${3:-}"
    local prefix
    local prefixes=()

    if [[ -n "$override_prefix" ]]; then
        prefixes+=("$override_prefix")
    else
        prefixes=(
            "/opt/homebrew"
            "/usr/local"
            "$HOME/.npm-global"
        )

        if [[ -d "$HOME/.nvm/versions/node" ]]; then
            for prefix in "$HOME"/.nvm/versions/node/*; do
                [[ -d "$prefix" ]] && prefixes+=("$prefix")
            done
        fi
    fi

    for prefix in "${prefixes[@]}"; do
        if [[ ! -d "$prefix/lib/node_modules/$package" ]]; then
            continue
        fi

        log "Removing legacy npm-managed $label from $prefix..."
        if ! "$NODE_CMD" uninstall -g --prefix "$prefix" "$package"; then
            log "Failed to remove legacy $label from $prefix." "ERROR"
            return 1
        fi
    done
}

remove_legacy_opencode_npm_installations() {
    remove_legacy_npm_global_package opencode-ai OpenCode "${OPENCODE_LEGACY_NPM_PREFIX:-}"
}

# Gemini CLI is deprecated upstream in favour of the Antigravity CLI (`agy`).
remove_legacy_gemini_cli_installations() {
    remove_legacy_npm_global_package @google/gemini-cli "Gemini CLI" "${GEMINI_LEGACY_NPM_PREFIX:-}"
}

install_antigravity_cli() {
    log "Installing Antigravity CLI (agy)..."

    remove_legacy_gemini_cli_installations || return 1

    if [[ "$OS" == "Darwin" ]]; then
        if ! command -v brew &> /dev/null; then
            log "Homebrew is required to install Antigravity CLI on macOS." "ERROR"
            return 1
        fi
        # The cask wraps agy with auto-update disabled; `brew upgrade` owns it.
        # Installed via Brewfile.ai_tools from install_opencode's brew bundle.
        if brew list --cask antigravity-cli &> /dev/null; then
            log "Antigravity CLI already installed via Homebrew."
        else
            brew install --cask antigravity-cli || {
                log "Error installing antigravity-cli cask." "ERROR"
                return 1
            }
        fi
    else
        # The official installer drops a self-updating binary in ~/.local/bin
        # and exits early when one already exists.
        curl -fsSL https://antigravity.google/cli/install.sh | bash || {
            log "Error installing Antigravity CLI via its native installer." "ERROR"
            return 1
        }
        add_to_path "$HOME/.local/bin" "Antigravity CLI"
    fi

    log "Antigravity CLI installation complete." "SUCCESS"
}

install_opencode() {
    log "Installing OpenCode with a self-updater-compatible package manager..."

    remove_legacy_opencode_npm_installations || return 1

    if [[ "$OS" == "Darwin" ]]; then
        if ! command -v brew &> /dev/null; then
            log "Homebrew is required to install OpenCode on macOS." "ERROR"
            return 1
        fi

        log "Adding the OpenCode Homebrew tap..."
        brew tap anomalyco/tap || {
            log "Error adding anomalyco/tap." "ERROR"
            return 1
        }

        # Homebrew 5+ requires explicit trust for third-party formulae. Keep the
        # grant scoped to the reviewed OpenCode formula rather than the full tap.
        if brew help trust &> /dev/null; then
            log "Trusting the reviewed OpenCode formula..."
            brew trust --formula anomalyco/tap/opencode || {
                log "Error trusting anomalyco/tap/opencode." "ERROR"
                return 1
            }
        fi

        brew bundle --file="$GNU_DIR/brewfiles/Brewfile.ai_tools" || {
            log "Error with Brewfile.ai_tools." "ERROR"
            return 1
        }
    else
        # The native installer keeps OpenCode independent of nvm versions and
        # user-local npm prefix overrides, both of which can defeat detection by
        # `opencode upgrade`.
        # Pin the version so the installer skips its own rate-limited GitHub
        # API lookup (empty VERSION falls back to that lookup).
        local opencode_version
        opencode_version="$(github_latest_release_version anomalyco/opencode)"
        curl -fsSL https://opencode.ai/install | VERSION="$opencode_version" bash || {
            log "Error installing OpenCode via its native installer." "ERROR"
            return 1
        }
        add_to_path "$HOME/.opencode/bin" "OpenCode"
    fi

    log "OpenCode installation complete." "SUCCESS"
}

install_claude_code() {
    # An existing native install updates itself in place; the installer only
    # runs when there is none (or the update fails).
    local claude_bin="$HOME/.local/bin/claude"
    if [[ -x "$claude_bin" && "$(readlink "$claude_bin")" == "$HOME/.local/share/claude/"* ]]; then
        log "Updating Claude Code ($("$claude_bin" --version 2> /dev/null))..."
        if "$claude_bin" update; then
            return 0
        fi
        log "claude update failed; re-running the native installer." "WARNING"
    else
        log "Installing Claude Code via native installer..."
    fi
    curl -fsSL https://claude.ai/install.sh | bash || log "Error installing Claude Code." "WARNING"
}

install_ai_tools() {
    log "Installing AI coding assistant tools..."

    install_claude_code

    # Codex CLI - official standalone installer
    install_codex_cli_native

    # OpenCode and Antigravity are installed by their own functions so each
    # self-updater can identify the owning package manager reliably.
    install_opencode || return 1

    install_antigravity_cli || return 1

    # Create Claude Code config links/defaults. Keep mutable settings local:
    # Claude Code rewrites settings.json, so symlinking it into the repo causes
    # normal UI/model preference changes to dirty the checkout.
    log "Setting up Claude Code config..."
    mkdir -p "$HOME/.claude"
    if [[ -f "$GNU_DIR/.claude_global.md" ]]; then
        if install_dotfile_link "$GNU_DIR/.claude_global.md" "$HOME/.claude/CLAUDE.md"; then
            log "Symlinked Claude Code global instructions (CLAUDE.md)."
        fi
    else
        log "Claude global config not found at $GNU_DIR/.claude_global.md" "WARNING"
    fi
    if [[ -f "$GNU_DIR/.claude_settings.json" ]]; then
        local claude_settings_target="$HOME/.claude/settings.json"
        if [[ -L "$claude_settings_target" ]]; then
            local claude_settings_tmp
            claude_settings_tmp="$(mktemp "$HOME/.claude/settings.json.XXXXXX")"
            if cp "$claude_settings_target" "$claude_settings_tmp" 2> /dev/null; then
                rm -f "$claude_settings_target"
                mv "$claude_settings_tmp" "$claude_settings_target"
                log "Converted Claude Code settings symlink to local file."
            else
                rm -f "$claude_settings_tmp"
                rm -f "$claude_settings_target"
                cp "$GNU_DIR/.claude_settings.json" "$claude_settings_target"
                log "Recreated Claude Code settings as local file from repo defaults." "WARNING"
            fi
        elif [[ -f "$claude_settings_target" ]]; then
            log "Claude Code settings already exist locally; leaving them unchanged."
        else
            cp "$GNU_DIR/.claude_settings.json" "$claude_settings_target"
            log "Copied Claude Code settings defaults to local settings.json."
        fi
    else
        log "Claude settings not found at $GNU_DIR/.claude_settings.json" "WARNING"
    fi
    # Defaults above only seed new machines; managed keys (commit/PR
    # attribution) are merged into existing settings on every run.
    if command -v python3 > /dev/null 2>&1; then
        python3 "$GNU_DIR/bin/claude-settings-defaults" || log "Could not apply managed Claude Code settings." "WARNING"
    fi
    if [[ -f "$GNU_DIR/.claude_statusline.sh" ]]; then
        if install_dotfile_link "$GNU_DIR/.claude_statusline.sh" "$HOME/.claude/statusline-command.sh"; then
            log "Symlinked Claude Code statusline script."
        fi
    else
        log "Claude statusline script not found at $GNU_DIR/.claude_statusline.sh" "WARNING"
    fi

    install_codex_config
    install_claude_safari_mcp

    # Remove the legacy Codex stop hook that was copied from Claude Code settings.
    # Keeping this hook makes Codex completion also emit a misleading "Claude Code task finished"
    # macOS notification. Only delete the exact legacy hook, leaving any user
    # customized Codex hooks intact.
    local codex_hooks_target="$HOME/.codex/hooks.json"
    if [[ -f "$codex_hooks_target" ]] && command -v python3 > /dev/null 2>&1; then
        if python3 - "$codex_hooks_target" << 'PY'; then
import json
import sys
from pathlib import Path

path = Path(sys.argv[1])
try:
    data = json.loads(path.read_text())
except Exception:
    sys.exit(1)

legacy = {
    "hooks": {
        "Stop": [
            {
                "hooks": [
                    {
                        "type": "command",
                        "command": 'ai-notify-if-unfocused "Claude Code task finished"',
                    }
                ]
            }
        ]
    }
}

sys.exit(0 if data == legacy else 1)
PY
            rm -f "$codex_hooks_target"
            log "Removed legacy Codex stop hook that duplicated Claude Code notifications."
        else
            log "Codex hooks.json contains custom hooks; leaving it unchanged."
        fi
    fi

    # Existing Claude settings are mutable and may still contain the old Stop
    # hook. Retire only repo-managed notification entries, preserving local
    # preferences and Codex app integrations.
    if command -v python3 > /dev/null 2>&1; then
        python3 "$GNU_DIR/bin/use-native-ai-notifications" || log "Could not migrate AI notification settings." "WARNING"
    fi

    # Install tmux helper scripts
    log "Setting up tmux helper scripts..."
    for helper in "$GNU_DIR"/bin/tmux-*; do
        [[ -f "$helper" ]] || continue
        chmod +x "$helper"
        ln -sf "$helper" "$HOME/.local/bin/$(basename "$helper")"
    done
    log "Symlinked tmux helpers to ~/.local/bin."

    # Create symlink for OpenCode config
    log "Setting up OpenCode config..."
    mkdir -p "$HOME/.config/opencode"
    if [[ -f "$GNU_DIR/.opencode.json" ]]; then
        if install_dotfile_link "$GNU_DIR/.opencode.json" "$HOME/.config/opencode/opencode.json"; then
            log "Symlinked OpenCode config (vim mode enabled)."
        fi
    else
        log "OpenCode config not found at $GNU_DIR/.opencode.json" "WARNING"
    fi
}
