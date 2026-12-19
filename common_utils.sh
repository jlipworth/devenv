#!/bin/bash

# Detect OS
OS="$(uname -s)"
NO_ADMIN="${NO_ADMIN:-false}"

# In ephemeral CI containers, skip Homebrew's implicit auto-update, 30-day
# cleanup, analytics, and hints unless explicitly overridden.
if [[ "${CI:-false}" == "true" ]]; then
    export HOMEBREW_NO_AUTO_UPDATE="${HOMEBREW_NO_AUTO_UPDATE:-1}"
    export HOMEBREW_NO_INSTALL_CLEANUP="${HOMEBREW_NO_INSTALL_CLEANUP:-1}"
    export HOMEBREW_NO_ENV_HINTS="${HOMEBREW_NO_ENV_HINTS:-1}"
    export HOMEBREW_NO_ANALYTICS="${HOMEBREW_NO_ANALYTICS:-1}"
fi

# Standard directory paths
# Priority:
# 1. Explicit GNU_DIR environment override
# 2. Directory containing this repo's common_utils.sh (works for any clone location)
# 3. CI current working directory fallback
# 4. Historical default: $HOME/GNU_files
if [[ -n "${GNU_DIR:-}" ]]; then
    :
else
    COMMON_UTILS_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
    if [[ -f "$COMMON_UTILS_DIR/versions.conf" ]]; then
        GNU_DIR="$COMMON_UTILS_DIR"
    elif [[ "${CI:-false}" == "true" ]]; then
        GNU_DIR="$(pwd)"
    else
        GNU_DIR="$HOME/GNU_files"
    fi
fi

# =============================================================================
# Logging function (must be defined first - used throughout)
# =============================================================================
log() {
    local message="$1"       # First argument is the message
    local level="${2:-INFO}" # Second argument is the log level (defaults to INFO)

    case "$level" in
        INFO)
            echo -e "\033[1;34m[INFO]\033[0m $message" # Blue
            ;;
        SUCCESS)
            echo -e "\033[1;32m[SUCCESS]\033[0m $message" # Green
            ;;
        WARNING)
            echo -e "\033[1;33m[WARNING]\033[0m $message" # Yellow
            ;;
        ERROR)
            echo -e "\033[1;31m[ERROR]\033[0m $message" # Red
            ;;
        DEBUG)
            echo -e "\033[1;35m[DEBUG]\033[0m $message" # Purple
            ;;
        *)
            echo -e "\033[1;34m[INFO]\033[0m $message" # Default format goes to INFO
            ;;
    esac
}

# =============================================================================
# Package manager configuration
# =============================================================================
if [[ "$OS" == "Darwin" ]]; then
    DISTRO="macos"
    INSTALL_CMD="brew install"
    CASK_CMD="brew install --cask"
    PIP_CMD="pipx install --include-deps"
    NODE_CMD="npm"
    UPDATE_CMD="brew update"
    CHECK_UPGRADE_CMD="brew outdated"
    UPGRADE_CMD="brew upgrade"
elif grep -qi 'arch\|endeavour\|manjaro' /etc/os-release 2> /dev/null; then
    DISTRO="arch"
    INSTALL_CMD="sudo pacman -S --needed --noconfirm"
    BREW_MANUAL_CMD="brew install"
    CASK_CMD="$INSTALL_CMD" # Placeholder, since Linux doesn't use cask
    PIP_CMD="pipx install --include-deps"
    NODE_CMD="npm"
    # Intentionally avoid metadata-only sync in helper flows.
    # Full system upgrades should be explicit (safe-update or pacman -Syu).
    UPDATE_CMD="true"
    CHECK_UPGRADE_CMD="pacman -Qu"
    UPGRADE_CMD="sudo pacman -S --noconfirm"
    # AUR helper detection
    if command -v yay &> /dev/null; then
        AUR_CMD="yay -S --needed --noconfirm"
    elif command -v paru &> /dev/null; then
        AUR_CMD="paru -S --needed --noconfirm"
    else
        AUR_CMD=""
    fi
elif grep -qi 'debian\|ubuntu\|mint' /etc/os-release 2> /dev/null; then
    DISTRO="debian"
    INSTALL_CMD="sudo apt-get install -y --no-install-recommends"
    BREW_MANUAL_CMD="brew install"
    CASK_CMD="$INSTALL_CMD" # Placeholder, since Linux doesn't use cask
    PIP_CMD="pipx install --include-deps"
    NODE_CMD="npm"
    UPDATE_CMD="sudo apt-get update -qq"
    CHECK_UPGRADE_CMD="apt list --upgradable 2>/dev/null | grep"
    UPGRADE_CMD="sudo apt-get install --only-upgrade -y --no-install-recommends"
elif grep -qi 'fedora\|rhel\|centos' /etc/os-release 2> /dev/null; then
    DISTRO="fedora"
    log "Fedora-based. Not tested. Use at your own risk." "WARNING"
    INSTALL_CMD="sudo dnf install -y"
    BREW_MANUAL_CMD="brew install"
    CASK_CMD="$INSTALL_CMD" # Placeholder for Fedora
    PIP_CMD="pipx install --include-deps"
    NODE_CMD="npm"
    UPDATE_CMD="sudo dnf makecache -q"
    CHECK_UPGRADE_CMD="dnf check-update >/dev/null 2>&1 && echo update_available"
    UPGRADE_CMD="sudo dnf upgrade -y"
else
    DISTRO="unknown"
    log "Unsupported OS: $OS"
    log "Only OS's that are fully supported are MacOS, Arch-based, and Debian-based distros."
    exit 1
fi

# =============================================================================
# User-local tool configuration (avoid sudo for npm globals, etc.)
# On Linux, always use a user-local npm prefix to avoid needing sudo.
# =============================================================================
# Skip redundant npm audit POSTs and funding messages during automated installs
# without changing CLI flags (so mocked npm specs see standard arguments).
export npm_config_fund="${npm_config_fund:-false}"
export npm_config_audit="${npm_config_audit:-false}"

if [[ "$OS" == "Linux" ]]; then
    NPM_GLOBAL_DIR="$HOME/.npm-global"
    mkdir -p "$NPM_GLOBAL_DIR"

    # Use a user-local npm global prefix for commands run from this script
    # without mutating the user's persisted npm configuration.
    export npm_config_prefix="$NPM_GLOBAL_DIR"

    # Ensure user bin directories are on PATH (npm, pipx, go, Emacs, etc.)
    export PATH="$HOME/.local/bin:$NPM_GLOBAL_DIR/bin:$HOME/go/bin:$PATH"
fi

get_nproc() {
    if [[ "$OS" == "Darwin" ]]; then
        sysctl -n hw.ncpu 2> /dev/null || echo 4
    else
        nproc 2> /dev/null || echo 4
    fi
}

detect_linux_gcc_version() {
    local gcc_version="" v
    if command -v gcc &> /dev/null; then
        gcc_version=$(gcc -dumpversion | cut -d. -f1)
    else
        for v in 15 14 13 12 11; do
            if command -v "gcc-$v" &> /dev/null; then
                gcc_version=$v
                break
            fi
        done
    fi
    echo "${gcc_version:-11}"
}

# Keep the macOS CI read-only Homebrew/sudo guard ahead of real Homebrew.
ensure_macos_ci_guard_first() {
    if [[ "${MACOS_CI:-false}" == "true" && -n "${MACOS_CI_GUARD_BIN:-}" && -d "$MACOS_CI_GUARD_BIN" ]]; then
        export PATH="${MACOS_CI_GUARD_BIN}:${PATH}"
    fi
}

# Configure Homebrew/Linuxbrew build toolchain env (PATH, PKG_CONFIG_PATH,
# binutils, and on Linux optionally Homebrew GCC). Shared by build_emacs30.sh
# and build_neovim.sh.
# Usage: configure_brew_toolchain_env [use_linux_brew_gcc: true|false]
configure_brew_toolchain_env() {
    local use_linux_brew_gcc="${1:-true}"
    local brew_prefix binutils_prefix

    brew_prefix="$(brew --prefix)"
    export PATH="${brew_prefix}/bin:${brew_prefix}/sbin:$PATH"
    ensure_macos_ci_guard_first
    export PKG_CONFIG_PATH="${brew_prefix}/lib/pkgconfig:${brew_prefix}/share/pkgconfig:${PKG_CONFIG_PATH:-}"

    # Prefer Homebrew binutils on Linux so Homebrew GCC uses a matching
    # assembler/linker toolchain rather than older system binutils.
    binutils_prefix="$(brew --prefix binutils 2> /dev/null || true)"
    if [[ -n "$binutils_prefix" && -d "$binutils_prefix" ]]; then
        if [[ -d "${binutils_prefix}/libexec/gnubin" ]]; then
            export PATH="${binutils_prefix}/libexec/gnubin:$PATH"
        elif [[ -d "${binutils_prefix}/bin" ]]; then
            export PATH="${binutils_prefix}/bin:$PATH"
        fi
        ensure_macos_ci_guard_first
        log "binutils tools configured from: $binutils_prefix"
    fi

    if [[ "$OS" == "Darwin" ]]; then
        return 0
    fi

    if [[ "$use_linux_brew_gcc" == "true" ]]; then
        local gcc_prefix latest_gcc_executable gcc_major
        gcc_prefix="$(brew --prefix gcc 2> /dev/null || true)"
        latest_gcc_executable="$(ls -1 "${brew_prefix}"/bin/gcc-[0-9]* 2> /dev/null | sort -V | tail -n 1 || true)"
        if [[ -n "$latest_gcc_executable" ]]; then
            gcc_major="$("$latest_gcc_executable" -dumpversion | cut -d. -f1)"
            export CC="gcc-${gcc_major}"
            export CXX="g++-${gcc_major}"
            if [[ -n "$gcc_prefix" && -d "${gcc_prefix}/lib/gcc/${gcc_major}" ]]; then
                export LIBRARY_PATH="${gcc_prefix}/lib/gcc/${gcc_major}:${LIBRARY_PATH:-}"
                export LD_LIBRARY_PATH="${gcc_prefix}/lib/gcc/${gcc_major}:${LD_LIBRARY_PATH:-}"
            fi
        else
            export CC="${CC:-gcc}"
            export CXX="${CXX:-g++}"
        fi
        log "Using compiler: CC=$CC, CXX=$CXX"
    fi
}

# Configure compiler and library paths for a NO_ADMIN Linux build using
# preinstalled system toolchains. Shared by build_emacs30.sh and build_neovim.sh.
# Usage: configure_no_admin_linux_gcc_env <label> [gcc_version_override]
configure_no_admin_linux_gcc_env() {
    local build_label="$1"
    local gcc_version="${2:-}"
    local arch gcc_arch gcc_lib_path

    log "Homebrew not found and NO_ADMIN=true, so automatic dependency installation is disabled." "WARNING"
    log "Attempting to continue with preinstalled system dependencies already available on this machine." "WARNING"
    log "If configure fails, install or expose Linuxbrew first, or preinstall the ${build_label} build dependencies through your admin-approved path." "WARNING"

    if [[ "$gcc_version" == "auto" || -z "$gcc_version" ]]; then
        gcc_version="$(detect_linux_gcc_version)"
    fi

    if command -v "gcc-${gcc_version}" &> /dev/null; then
        export CC="gcc-${gcc_version}"
    elif command -v gcc &> /dev/null; then
        export CC="gcc"
    fi

    if command -v "g++-${gcc_version}" &> /dev/null; then
        export CXX="g++-${gcc_version}"
    elif command -v g++ &> /dev/null; then
        export CXX="g++"
    fi

    if [[ -n "${CC:-}" || -n "${CXX:-}" ]]; then
        log "Using preinstalled compiler toolchain: CC=${CC:-unset}, CXX=${CXX:-unset}"
    fi

    arch="$(dpkg --print-architecture 2> /dev/null || uname -m)"
    case "$arch" in
        amd64 | x86_64) gcc_arch="x86_64-linux-gnu" ;;
        arm64 | aarch64) gcc_arch="aarch64-linux-gnu" ;;
        *) gcc_arch="$arch" ;;
    esac

    gcc_lib_path="/usr/lib/gcc/${gcc_arch}/${gcc_version}"
    if [[ -d "$gcc_lib_path" ]]; then
        export LD_LIBRARY_PATH="${gcc_lib_path}:${LD_LIBRARY_PATH:-}"
        export LIBRARY_PATH="${gcc_lib_path}:${LIBRARY_PATH:-}"
        export CPATH="${gcc_lib_path}/include:${CPATH:-}"
        export PKG_CONFIG_PATH="${gcc_lib_path}/pkgconfig:${PKG_CONFIG_PATH:-}"
        log "Using preinstalled GCC library path: $gcc_lib_path"
    fi
}

activate_default_node() {
    # A system/Homebrew Node being present does not mean the configured nvm
    # default is active. Standalone make targets run in fresh shells, so prefer
    # nvm whenever it is installed instead of silently using whichever npm was
    # inherited from PATH.
    if [[ -n "${NVM_BIN:-}" ]] && command -v npm &> /dev/null && command -v node &> /dev/null; then
        if [[ "$(command -v npm)" == "$NVM_BIN/"* && "$(command -v node)" == "$NVM_BIN/"* ]]; then
            return 0
        fi
    fi

    local nvm_dir="${NVM_DIR:-$HOME/.nvm}"

    # Fast path (<1ms): resolve ~/.nvm/alias/default directly to an installed
    # node bin dir without sourcing the 4,000-line nvm.sh on every make target.
    if [[ -r "$nvm_dir/alias/default" && -d "$nvm_dir/versions/node" ]]; then
        local alias_val version_prefix resolved_dir=""
        IFS= read -r alias_val < "$nvm_dir/alias/default" || true
        if [[ "$alias_val" =~ ^v?[0-9]+(\.[0-9]+)*$ ]]; then
            version_prefix="v${alias_val#v}"
            if [[ -x "$nvm_dir/versions/node/$version_prefix/bin/node" ]]; then
                resolved_dir="$nvm_dir/versions/node/$version_prefix"
            else
                resolved_dir="$(ls -1d "$nvm_dir/versions/node/${version_prefix}."*/ 2> /dev/null | sort -V | tail -n 1 || true)"
                resolved_dir="${resolved_dir%/}"
            fi
            if [[ -n "$resolved_dir" && -x "$resolved_dir/bin/node" && -x "$resolved_dir/bin/npm" ]]; then
                export NVM_BIN="$resolved_dir/bin"
                export PATH="$NVM_BIN:$PATH"
                return 0
            fi
        fi
    fi

    local saved_npm_config_prefix="${npm_config_prefix-}"
    local saved_NPM_CONFIG_PREFIX="${NPM_CONFIG_PREFIX-}"
    unset npm_config_prefix
    unset NPM_CONFIG_PREFIX

    if [[ -s "$nvm_dir/nvm.sh" ]]; then
        # shellcheck source=/dev/null
        source "$nvm_dir/nvm.sh"

        if command -v nvm &> /dev/null; then
            nvm use --silent default > /dev/null 2>&1 || nvm use --silent node > /dev/null 2>&1 || true
        fi
    fi

    [[ -n "$saved_npm_config_prefix" ]] && export npm_config_prefix="$saved_npm_config_prefix"
    [[ -n "$saved_NPM_CONFIG_PREFIX" ]] && export NPM_CONFIG_PREFIX="$saved_NPM_CONFIG_PREFIX"

    command -v npm &> /dev/null && command -v node &> /dev/null
}

activate_default_node || true

no_admin_mode() {
    [[ "$NO_ADMIN" == "true" ]]
}

find_brew_bin() {
    local candidate
    for candidate in \
        "$(command -v brew 2> /dev/null || true)" \
        "/home/linuxbrew/.linuxbrew/bin/brew" \
        "$HOME/.linuxbrew/bin/brew" \
        "/opt/homebrew/bin/brew" \
        "/usr/local/bin/brew"; do
        if [[ -n "$candidate" && -x "$candidate" ]]; then
            echo "$candidate"
            return 0
        fi
    done
    return 1
}

# If Homebrew/Linuxbrew exists but is not yet on PATH in this shell, expose it.
BREW_BIN_AUTO="$(find_brew_bin || true)"
if [[ -n "$BREW_BIN_AUTO" ]] && ! command -v brew &> /dev/null; then
    eval "$("$BREW_BIN_AUTO" shellenv)"
fi

# Check if a dependency is installed.
# Historically this checked only PATH, but many callers pass package names that
# don't correspond 1:1 with a binary (e.g. "pulseaudio-utils", "gnupg").
is_installed() {
    local name="$1"

    # 1) Fast path: command exists in PATH.
    if command -v "$name" &> /dev/null; then
        log "$name is detected in PATH."
        return 0
    fi

    # 2) Fast native Linux package-manager checks (~5ms) before invoking Homebrew's Ruby CLI.
    if [[ "$DISTRO" == "debian" ]] && command -v dpkg-query &> /dev/null; then
        if [[ "$(dpkg-query -W -f='${Status}' "$name" 2> /dev/null)" == "install ok installed" ]]; then
            log "$name package is installed (dpkg)."
            return 0
        fi
    elif [[ "$DISTRO" == "arch" ]] && command -v pacman &> /dev/null; then
        if pacman -Qi "$name" &> /dev/null; then
            log "$name package is installed (pacman)."
            return 0
        fi
    fi

    # 3) Homebrew (macOS and Linuxbrew).
    if command -v brew &> /dev/null; then
        if brew list --versions "$name" &> /dev/null; then
            log "$name is installed via Homebrew."
            return 0
        fi
    fi

    log "$name is not installed (not in PATH and no matching package found)."
    return 1
}

# =============================================================================
# Emacs font helpers
# =============================================================================

install_all_the_icons_fonts() {
    if [[ "${CI:-false}" == "true" ]]; then
        log "CI=true: skipping all-the-icons font installation." "INFO"
        return 0
    fi

    if ! command -v emacs &> /dev/null; then
        log "Emacs not found in PATH. Skipping all-the-icons font installation for now." "WARNING"
        return 0
    fi

    if [[ ! -d "$HOME/.emacs.d" ]]; then
        log "$HOME/.emacs.d not found yet. Skipping all-the-icons font installation for now." "INFO"
        return 0
    fi

    log "Installing all-the-icons fonts for Emacs..."
    emacs --batch -l "$GNU_DIR/install_all_the_icons_fonts.el" &&
        log "all-the-icons fonts installed." "SUCCESS" ||
        log "Failed to install all-the-icons fonts automatically. You can rerun setup or use M-x all-the-icons-install-fonts inside Emacs." "WARNING"
}

# =============================================================================
# Shell configuration helpers
# =============================================================================

# Get the current shell's RC file path
get_shell_rc() {
    case "$SHELL" in
        */zsh) echo "$HOME/.zshrc" ;;
        */bash) echo "$HOME/.bashrc" ;;
        *) echo "$HOME/.bashrc" ;;
    esac
}

# Get the current shell name (for tools like zoxide that need it)
get_shell_name() {
    case "$SHELL" in
        */zsh) echo "zsh" ;;
        */bash) echo "bash" ;;
        *) echo "bash" ;;
    esac
}

# Preserve the original file (including a stale or dangling symlink) before
# installing a repo dotfile. Backups live next to the original so relative
# symlinks keep their meaning. mktemp avoids overwriting an earlier backup.
install_dotfile_link() {
    local source_file="$1" destination="$2" backup=""
    if [[ ! -f "$source_file" ]]; then
        log "Missing dotfile source: $source_file" "ERROR"
        return 1
    fi
    if [[ -L "$destination" && "$destination" -ef "$source_file" ]]; then
        return 0
    fi
    if [[ -e "$destination" || -L "$destination" ]]; then
        if [[ ! -f "$destination" && ! -L "$destination" ]]; then
            log "Expected a file or symlink at $destination." "ERROR"
            return 1
        fi
        backup=$(mktemp "${destination}.backup.XXXXXXXX") || return 1
        if ! mv -f "$destination" "$backup"; then
            rm -f "$backup"
            return 1
        fi
        log "Preserved $destination at $backup."
    fi
    if ! ln -s "$source_file" "$destination"; then
        if [[ -n "$backup" && ! -e "$destination" && ! -L "$destination" ]]; then
            mv "$backup" "$destination" || return 1
        fi
        return 1
    fi
}

# Only move the exact alias guards emitted by previous installations. A custom
# guard can be nested in shell logic and must keep its original position.
ensure_shell_aliases_last() {
    python3 - "$1" << 'PY'
import os
from pathlib import Path
import re
import stat
import sys
import tempfile

path = Path(sys.argv[1]).resolve()
original = path.read_bytes() if path.exists() else b""
header = b"# Load custom shell aliases"
current_header = header + " (MUST be last — ble.sh attaches here)".encode()
guard = b"\nif [ -f ~/.shell_aliases ]; then\n    source ~/.shell_aliases\nfi"
managed = re.compile(b"^(?:" + re.escape(header) + b"|" + re.escape(current_header) +
                     b")" + re.escape(guard) + b"(?:\n|$)", re.MULTILINE)
remaining = managed.sub(b"", original)
custom_source = re.compile(rb"(?:^|[;\s])(?:source|\.)\s+[^;#]*\.shell_aliases")
if remaining == original and any(custom_source.search(line) for line in original.splitlines()
                                 if not line.lstrip().startswith(b"#")):
    # This guard belongs to the user. Its original scope and position matter.
    sys.exit(0)
separator = b"" if not remaining or remaining.endswith(b"\n") else b"\n"
updated = remaining + separator + current_header + guard + b"\n"

if updated != original:
    mode = stat.S_IMODE(path.stat().st_mode) if path.exists() else 0o600
    fd, temporary = tempfile.mkstemp(dir=path.parent, prefix=path.name + ".")
    try:
        with os.fdopen(fd, "wb") as output:
            os.fchmod(output.fileno(), mode)
            output.write(updated)
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)
PY
}

# Add a directory to PATH in shell RC file (idempotent)
# Usage: add_to_path "/path/to/dir" "Comment for the export"
add_to_path() {
    local dir="$1"
    local comment="${2:-Added by devenv}"
    local shell_rc
    shell_rc="$(get_shell_rc)"

    if ! grep -qF "$dir" "$shell_rc" 2> /dev/null; then
        log "Adding $dir to PATH in $shell_rc..."
        {
            echo ""
            echo "# $comment"
            echo "export PATH=\"$dir:\$PATH\""
        } >> "$shell_rc"
        log "Added $dir to PATH." "SUCCESS"
    else
        log "$dir already in PATH."
    fi
}

# Add a line to shell RC file if not present (idempotent)
# Usage: add_to_shell_rc "eval \"\$(opam env)\"" "opam configuration"
add_to_shell_rc() {
    local line="$1"
    local comment="${2:-Added by devenv}"
    local shell_rc
    shell_rc="$(get_shell_rc)"

    if ! grep -qF "$line" "$shell_rc" 2> /dev/null; then
        log "Adding to $shell_rc: $line"
        {
            echo ""
            echo "# $comment"
            echo "$line"
        } >> "$shell_rc"
        log "Configuration added to $shell_rc." "SUCCESS"
    else
        log "Configuration already present in $shell_rc."
    fi
}

# Add a block of text to shell RC file with markers (idempotent)
# Usage: add_to_shell_rc_block "section-name" "block of text"
add_to_shell_rc_block() {
    local name="$1"
    local block="$2"
    local shell_rc
    shell_rc="$(get_shell_rc)"
    local begin_marker="# BEGIN $name (added by devenv)"
    local end_marker="# END $name"

    if ! grep -qF "$begin_marker" "$shell_rc" 2> /dev/null; then
        log "Adding section $name to $shell_rc..."
        {
            echo ""
            echo "$begin_marker"
            echo "$block"
            echo "$end_marker"
        } >> "$shell_rc"
        log "Section $name added to $shell_rc." "SUCCESS"
    elif ! grep -qF "$end_marker" "$shell_rc" 2> /dev/null; then
        log "Found BEGIN marker for $name but missing END marker in $shell_rc. Refusing to rewrite to avoid truncating your RC file." "ERROR"
        return 1
    else
        log "Section $name already present in $shell_rc. Updating..."
        # Replace the existing block
        local temp_rc
        temp_rc=$(mktemp)
        # awk logic to replace between markers
        if awk -v b="$begin_marker" -v e="$end_marker" -v r="$block" '
            $0 == b {print; print r; skip=1; next}
            $0 == e {skip=0; print; next}
            !skip {print}
        ' "$shell_rc" > "$temp_rc"; then
            mv "$temp_rc" "$shell_rc"
            log "Section $name updated in $shell_rc." "SUCCESS"
        else
            rm -f "$temp_rc"
            log "Failed to update section $name in $shell_rc." "ERROR"
            return 1
        fi
    fi
}

# General function to install multiple packages (batched for speed)
_PACKAGES_UPDATED="${_PACKAGES_UPDATED:-false}"

install_packages() {
    local package
    local to_install=()
    local already_installed=()

    if [[ "$OS" == "Linux" ]] && no_admin_mode; then
        log "NO_ADMIN=true: skipping Linux system package installation attempts." "WARNING"
        for package in "$@"; do
            if ! is_installed "$package"; then
                log "Skipping install of '$package' because it requires a system package manager." "WARNING"
            else
                log "$package is already available."
            fi
        done
        return 0
    fi

    for package in "$@"; do
        if ! is_installed "$package"; then
            to_install+=("$package")
        else
            already_installed+=("$package")
        fi
    done

    # Run package index refresh at most once per process after it succeeds, and
    # never memoize a skipped or failed refresh (CI Debian images strip apt lists).
    if [[ "$_PACKAGES_UPDATED" == "false" ]]; then
        if [[ "$DISTRO" == "arch" ]]; then
            log "Skipping metadata-only refresh on Arch (avoid partial-upgrade state)"
            _PACKAGES_UPDATED=true
        elif [[ "$OS" == "Darwin" && "${MACOS_CI:-false}" == "true" ]]; then
            log "MACOS_CI=true: using runner-provisioned Homebrew metadata"
            _PACKAGES_UPDATED=true
        elif [[ ${#to_install[@]} -gt 0 || "${CI:-false}" != "true" ]]; then
            log "Checking for new repositories..."
            if $UPDATE_CMD; then
                _PACKAGES_UPDATED=true
            else
                log "Package index refresh failed; continuing with available metadata." "WARNING"
            fi
        fi
    fi

    if [[ ${#to_install[@]} -gt 0 ]]; then
        log "Installing missing packages: ${to_install[*]}..."
        if ! $INSTALL_CMD "${to_install[@]}"; then
            log "Batch install failed; retrying packages individually..." "WARNING"
            for package in "${to_install[@]}"; do
                $INSTALL_CMD "$package" || echo "Error installing $package."
            done
        fi
    fi

    if [[ ${#already_installed[@]} -eq 0 ]]; then
        return 0
    fi

    if [[ "$OS" == "Darwin" && "${MACOS_CI:-false}" == "true" ]]; then
        for package in "${already_installed[@]}"; do
            log "$package is runner-provisioned; skipping host upgrades in macOS CI."
        done
        return 0
    fi

    if [[ "${CI:-false}" == "true" ]]; then
        log "CI=true: skipping upgrades for already-installed packages (${already_installed[*]})."
        return 0
    fi

    if [[ "$DISTRO" == "debian" ]]; then
        local upgradable_list
        local to_upgrade=()
        upgradable_list="$(apt list --upgradable 2> /dev/null || true)"
        for package in "${already_installed[@]}"; do
            if printf '%s\n' "$upgradable_list" | grep -q "^${package}/"; then
                to_upgrade+=("$package")
            else
                log "$package is up-to-date."
            fi
        done
        if [[ ${#to_upgrade[@]} -gt 0 ]]; then
            log "Updating packages: ${to_upgrade[*]}..."
            $UPGRADE_CMD "${to_upgrade[@]}" || echo "Error updating ${to_upgrade[*]}."
        fi
    elif [[ "$DISTRO" == "arch" ]]; then
        local upgradable_list
        upgradable_list="$(pacman -Qu "${already_installed[@]}" 2> /dev/null || true)"
        for package in "${already_installed[@]}"; do
            if printf '%s\n' "$upgradable_list" | grep -q "^${package} "; then
                log "$package has an update available."
                log "Skipping per-package upgrade on Arch; run full system upgrade (safe-update or sudo pacman -Syu)." "WARNING"
            else
                log "$package is up-to-date."
            fi
        done
    elif [[ "$OS" == "Darwin" ]]; then
        local outdated_list
        local to_upgrade=()
        # Query by package name so tap-qualified formulas resolve properly,
        # in one Homebrew invocation instead of one per package.
        outdated_list="$(brew outdated --quiet "${already_installed[@]}" 2> /dev/null || true)"
        for package in "${already_installed[@]}"; do
            if printf '%s\n' "$outdated_list" | grep -Eq "(^|/)${package}$"; then
                to_upgrade+=("$package")
            else
                log "$package is up-to-date."
            fi
        done
        if [[ ${#to_upgrade[@]} -gt 0 ]]; then
            log "Updating Homebrew packages: ${to_upgrade[*]}..."
            brew upgrade "${to_upgrade[@]}" || echo "Error updating ${to_upgrade[*]}."
        fi
    fi
}

# Install one or more global npm packages in a single batched invocation,
# falling back to per-package installs if the batch fails.
npm_install_global() {
    if [[ $# -eq 0 ]]; then
        return 0
    fi
    if "$NODE_CMD" install -g "$@"; then
        return 0
    fi
    if [[ $# -eq 1 ]]; then
        return 1
    fi
    log "Batch npm install failed; retrying packages individually..." "WARNING"
    local pkg
    for pkg in "$@"; do
        "$NODE_CMD" install -g "$pkg" || log "Error installing $pkg." "WARNING"
    done
}

# Install or upgrade Python CLI tools listed in requirements.txt using uv or pipx.
# Usage: install_python_requirements_tools <uv|pipx> [upgrade: true|false]
install_python_requirements_tools() {
    local py_tool="$1"
    local upgrade="${2:-false}"
    local requirements_file="$GNU_DIR/requirements.txt"
    local specs=()
    local line spec pkg_name

    if [[ -f "$requirements_file" ]]; then
        while IFS= read -r line || [[ -n "$line" ]]; do
            # Strip leading/trailing whitespace
            spec="${line#"${line%%[![:space:]]*}"}"
            spec="${spec%"${spec##*[![:space:]]}"}"
            [[ -z "$spec" || "$spec" == \#* ]] && continue
            specs+=("$spec")
        done < "$requirements_file"
    else
        log "requirements.txt not found. Using fallback Python tool list..." "WARNING"
        specs=("pyright" "debugpy" "autoflake" "flake8" "isort" "jupytext")
    fi

    local failed=0
    for spec in "${specs[@]+"${specs[@]}"}"; do
        # Extract bare package name (strip [extras] and version specifiers)
        pkg_name="${spec%%\[*}"
        pkg_name="${pkg_name%%[><=!]*}"
        pkg_name="${pkg_name%"${pkg_name##*[![:space:]]}"}"

        if [[ "$py_tool" == "uv" ]]; then
            log "Installing $pkg_name via uv..."
            if [[ "$upgrade" == "true" ]]; then
                if ! uv tool install --force --upgrade "$spec"; then
                    log "Error installing $pkg_name via uv." "ERROR"
                    failed=1
                fi
            else
                if ! uv tool install --force "$spec"; then
                    log "Error installing $pkg_name via uv." "ERROR"
                    failed=1
                fi
            fi
        else
            log "Installing $pkg_name via pipx..."
            if [[ "$upgrade" == "true" ]]; then
                if ! $PIP_CMD --force "$spec"; then
                    log "Error installing $pkg_name via pipx." "ERROR"
                    failed=1
                fi
            else
                if ! $PIP_CMD "$spec"; then
                    log "Error installing $pkg_name via pipx." "ERROR"
                    failed=1
                fi
            fi
        fi
    done
    return "$failed"
}

# Install AUR packages (Arch only)
install_aur_packages() {
    if [[ "$DISTRO" != "arch" ]]; then
        log "AUR packages only available on Arch-based systems." "WARNING"
        return 0
    fi

    if [[ -z "$AUR_CMD" ]]; then
        log "No AUR helper found (yay or paru). Skipping AUR packages." "WARNING"
        return 1
    fi

    local to_install=()
    local package
    for package in "$@"; do
        if ! is_installed "$package"; then
            to_install+=("$package")
        else
            log "$package is already installed."
        fi
    done
    if [[ ${#to_install[@]} -gt 0 ]]; then
        log "Installing AUR packages: ${to_install[*]}..."
        $AUR_CMD "${to_install[@]}" || echo "Error installing AUR packages: ${to_install[*]}."
    fi
}

# =============================================================================
# Neovim helpers
# =============================================================================

# Extract dotted Neovim version from an nvim executable (defaults to "nvim").
extract_neovim_version() {
    local bin="${1:-nvim}"
    if [[ "$bin" == */* ]]; then
        [[ -x "$bin" ]] || return 1
    elif ! command -v "$bin" &> /dev/null; then
        return 1
    fi

    "$bin" --version 2> /dev/null | head -1 | sed -E 's/^NVIM v([0-9]+(\.[0-9]+){1,2}).*/\1/'
}

# Compare two dotted version strings. Returns 0 (true) when $1 < $2.
# Missing components are treated as 0, so "0.12" < "0.12.4".
neovim_version_lt() {
    local IFS=.
    local lhs rhs
    local i
    read -r -a lhs <<< "$1"
    read -r -a rhs <<< "$2"

    for ((i = ${#lhs[@]}; i < ${#rhs[@]}; i++)); do
        lhs[i]=0
    done
    for ((i = ${#rhs[@]}; i < ${#lhs[@]}; i++)); do
        rhs[i]=0
    done

    for ((i = 0; i < ${#lhs[@]}; i++)); do
        if ((10#${lhs[i]} < 10#${rhs[i]})); then
            return 0
        fi
        if ((10#${lhs[i]} > 10#${rhs[i]})); then
            return 1
        fi
    done

    return 1
}

# =============================================================================
# lazygit (LazyVim git integration: <leader>gG)
# =============================================================================

# Install lazygit, shared by build_neovim.sh and prereq_packages.sh.
# macOS: Homebrew. Linux: Homebrew/Linuxbrew or the distro package manager,
# falling back to the upstream GitHub release tarball into ~/.local/bin.
# Idempotent: returns early when lazygit is already available.
install_lazygit() {
    if command -v lazygit &> /dev/null; then
        log "lazygit is already installed."
        return 0
    fi

    log "Installing lazygit..."

    if command -v brew &> /dev/null; then
        if brew install lazygit; then
            log "lazygit installed via Homebrew." "SUCCESS"
            return 0
        fi
        log "Error installing lazygit via Homebrew; trying other sources." "WARNING"
    fi

    if [[ "$OS" == "Darwin" ]]; then
        log "lazygit could not be installed (Homebrew is required on macOS)." "WARNING"
        log "Install it manually for LazyVim's <leader>gG lazygit view." "WARNING"
        return 0
    fi

    if [[ "$DISTRO" == "arch" ]] && ! no_admin_mode; then
        if install_packages "lazygit" && command -v lazygit &> /dev/null; then
            return 0
        fi
        log "Distro package install of lazygit did not provide a binary; falling back to GitHub release." "WARNING"
    fi

    install_lazygit_release
}

# Print the latest release version of GitHub repo $1 (owner/name) without the
# leading "v", or nothing on failure. Reads the releases/latest redirect, which
# is not subject to api.github.com's 60-requests-per-hour unauthenticated limit
# that kept failing CI.
github_latest_release_version() {
    local url
    url="$(curl -fsSLI -o /dev/null -w '%{url_effective}' \
        "https://github.com/$1/releases/latest" 2> /dev/null)" || return 0
    [[ "$url" == */releases/tag/* ]] || return 0
    url="${url##*/releases/tag/}"
    printf '%s\n' "${url#v}"
}

# Download the latest lazygit release tarball into ~/.local/bin (no admin needed).
install_lazygit_release() {
    log "Installing lazygit from GitHub releases..."

    local lg_version
    lg_version="$(github_latest_release_version jesseduffield/lazygit)"

    if [[ -z "$lg_version" ]]; then
        log "Failed to determine the latest lazygit version from GitHub." "WARNING"
        log "Install lazygit manually for LazyVim's <leader>gG lazygit view." "WARNING"
        return 0
    fi

    local lg_arch
    case "$(uname -m)" in
        x86_64 | amd64) lg_arch="x86_64" ;;
        aarch64 | arm64) lg_arch="arm64" ;;
        *) lg_arch="$(uname -m)" ;;
    esac

    local lg_os="Linux"
    if [[ "$OS" == "Darwin" ]]; then
        lg_os="Darwin"
    fi

    local tmp_dir
    tmp_dir="$(mktemp -d "${TMPDIR:-/tmp}/lazygit.XXXXXX")"

    if ! curl -fsSL \
        "https://github.com/jesseduffield/lazygit/releases/download/v${lg_version}/lazygit_${lg_version}_${lg_os}_${lg_arch}.tar.gz" \
        -o "$tmp_dir/lazygit.tar.gz"; then
        log "Failed to download lazygit ${lg_version} for ${lg_os}/${lg_arch}." "WARNING"
        rm -rf "$tmp_dir"
        return 0
    fi

    if ! tar -xzf "$tmp_dir/lazygit.tar.gz" -C "$tmp_dir" lazygit; then
        log "Failed to extract the lazygit tarball." "WARNING"
        rm -rf "$tmp_dir"
        return 0
    fi

    mkdir -p "$HOME/.local/bin"
    mv "$tmp_dir/lazygit" "$HOME/.local/bin/lazygit"
    chmod +x "$HOME/.local/bin/lazygit"
    rm -rf "$tmp_dir"

    export PATH="$HOME/.local/bin:$PATH"
    add_to_path "$HOME/.local/bin" "lazygit"
    log "lazygit ${lg_version} installed to ~/.local/bin" "SUCCESS"
}

# Returns 0 when a tree-sitter CLI is on PATH *and* actually runs. A binary can
# be present yet unusable (Mason and npm ship prebuilt CLIs that need a newer
# glibc than Debian bookworm provides), so presence alone is not enough.
tree_sitter_cli_works() {
    command -v tree-sitter &> /dev/null && tree-sitter --version &> /dev/null
}

# Install the tree-sitter CLI that nvim-treesitter (main) uses to build
# grammars (it needs >= 0.26.1). Prefer Homebrew's tree-sitter-cli formula
# (the plain tree-sitter formula is the library only): its Linux bottles link
# against Homebrew's own glibc, so they run on older distributions where the
# GitHub-release binaries that npm and Mason download fail with
# "GLIBC_2.39 not found".
ensure_tree_sitter_cli() {
    if tree_sitter_cli_works; then
        log "tree-sitter CLI is already installed ($(tree-sitter --version 2> /dev/null))."
        return 0
    fi

    log "Installing the tree-sitter CLI (used to build nvim-treesitter grammars)..."
    if command -v brew &> /dev/null; then
        brew install tree-sitter-cli || log "Error installing tree-sitter-cli via Homebrew." "WARNING"
    elif [[ -n "${NODE_CMD:-}" ]] && command -v "$NODE_CMD" &> /dev/null; then
        $NODE_CMD install -g tree-sitter-cli || log "Error installing tree-sitter-cli via $NODE_CMD." "WARNING"
    fi
    hash -r 2> /dev/null || true

    if tree_sitter_cli_works; then
        log "tree-sitter CLI installed ($(tree-sitter --version 2> /dev/null))." "SUCCESS"
    elif command -v tree-sitter &> /dev/null; then
        log "tree-sitter is on PATH but does not run here (likely a glibc mismatch); nvim-treesitter cannot build grammars until a working CLI is installed (Homebrew: brew install tree-sitter-cli)." "WARNING"
    else
        log "tree-sitter CLI unavailable; nvim-treesitter cannot build grammars until it is installed." "WARNING"
    fi
}

# Symlink ~/.config/nvim to the repo LazyVim config (used by build_neovim.sh
# and install_neovim).
link_nvim_config() {
    local nvim_config_dir="$HOME/.config/nvim"
    local nvim_source="$GNU_DIR/nvim"

    # A link into a git worktree dangles once the worktree is removed, so
    # only the main checkout manages ~/.config/nvim (override with
    # NVIM_LINK_FROM_WORKTREE=true when deliberately testing a worktree).
    if [[ "$GNU_DIR" == */.worktrees/* ]] && [[ "${NVIM_LINK_FROM_WORKTREE:-false}" != "true" ]]; then
        log "GNU_DIR is a worktree ($GNU_DIR); not relinking $nvim_config_dir. Run 'make neovim' from the main checkout." "WARNING"
        return 0
    fi

    mkdir -p "$HOME/.config"

    if [ -L "$nvim_config_dir" ]; then
        log "A symbolic link already exists at $nvim_config_dir. Replacing it."
        rm "$nvim_config_dir"
    elif [ -d "$nvim_config_dir" ]; then
        log "A directory exists at $nvim_config_dir. Backing it up."
        mv "$nvim_config_dir" "${nvim_config_dir}_backup_$(date +%Y%m%d%H%M%S)"
    elif [ -e "$nvim_config_dir" ]; then
        log "A non-directory file exists at $nvim_config_dir. Backing it up."
        mv "$nvim_config_dir" "${nvim_config_dir}_backup_$(date +%Y%m%d%H%M%S)"
    fi

    ln -s "$nvim_source" "$nvim_config_dir"
    log "Neovim config symlinked: $nvim_config_dir -> $nvim_source" "SUCCESS"
}
