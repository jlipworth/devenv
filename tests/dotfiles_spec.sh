#!/usr/bin/env bash
# Exercise the setup entry points against disposable dotfiles and offline tools.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd -P)
fixture=$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-spec.XXXXXXXX")
trap 'rm -rf "$fixture"' EXIT
export HOME="$fixture/home" GNU_DIR="$fixture/checkout" GNU_FILES_DIR="$fixture/checkout"
export PATH="$fixture/bin:/usr/bin:/bin" SHELL=/bin/zsh CI=true
unset NVM_DIR NVM_BIN BASH_ENV
mkdir -p "$HOME/.tmux" "$HOME/.config/ghostty" "$GNU_DIR/.git" "$fixture/bin"
for file in makefile common_utils.sh prereq_packages.sh layers .spacemacs .vimrc .rustfmt.toml .shell_aliases .tmux.conf.local ghostty; do
    ln -s "$repo/$file" "$GNU_DIR/$file"
done

# A brew on PATH prevents common_utils.sh discovering the host Homebrew.
printf '#!/bin/sh\nexit 99\n' > "$fixture/bin/brew"
printf '#!/bin/sh\nexit 0\n' > "$fixture/bin/git"
printf '#!/bin/sh\ntest "$HOME/.spacemacs" -ef "$GNU_DIR/.spacemacs" && touch "$HOME/built"\n' > "$GNU_DIR/build_emacs30.sh"
chmod +x "$fixture/bin/"* "$GNU_DIR/build_emacs30.sh"

# Answer the actual bootstrap prompt on a controlling terminal. git would only
# update the offline fixture, and the Emacs builder checks its precondition.
bootstrap_yes() {
    python3 - "$repo/bootstrap.sh" << 'PY'
import errno
import os
import pty
import sys

pid, master = pty.fork()
if pid == 0:
    os.execl("/bin/bash", "bash", sys.argv[1])
os.write(master, b"y\n")
output = bytearray()
try:
    while True:
        data = os.read(master, 8192)
        if not data:
            break
        output.extend(data)
except OSError as error:
    if error.errno != errno.EIO:
        raise
finally:
    os.close(master)
_, status = os.waitpid(pid, 0)
if status:
    sys.stderr.buffer.write(output)
    sys.exit(1)
PY
}
bootstrap_yes
[[ -f "$HOME/built" && -L "$HOME/.spacemacs" && ! -e "$HOME/.vimrc" ]]
rm "$HOME/.spacemacs" "$HOME/built"
printf 'prior Spacemacs settings\n' > "$HOME/.spacemacs"
bootstrap_yes
[[ -f "$HOME/built" && -L "$HOME/.spacemacs" ]]
printf 'prior Vim settings\n' > "$HOME/.vimrc"
make -s -C "$GNU_DIR" editor-symlinks
make -s -C "$GNU_DIR" editor-symlinks

printf 'repo tmux base\n' > "$HOME/.tmux/.tmux.conf"
printf 'prior tmux settings\n' > "$HOME/.tmux.conf"
ln -s missing-tmux-config "$HOME/.tmux.conf.local"
printf 'prior Ghostty settings\n' > "$HOME/.config/ghostty/config"
ln -s .previous-aliases "$HOME/.shell_aliases"
printf 'prior shell aliases\n' > "$HOME/.previous-aliases"
cat > "$HOME/startup" << 'RC'
if [ -f ~/.shell_aliases ]; then source ~/.shell_aliases; fi
my_function() {
    if test -n "$1"; then
        echo "$1"
    fi
}
export MY_LOCAL_SETTING=yes
RC
cp "$HOME/startup" "$fixture/original"
chmod 640 "$HOME/startup"
ln -s startup "$HOME/.zshrc"

# Load the regular dispatcher with an already-tested, side-effect-free target.
# Run the CLI configuration function while overriding its installation steps.
# shellcheck source=prereq_packages.sh
source "$repo/prereq_packages.sh" install_editor_symlinks
install_cli_tools_core() { :; }
install_cli_tools_system() { :; }
install_starship() { :; }
install_syntax_highlighting() { :; }
is_installed() { return 1; }
install_cli_tools
install_cli_tools
cmp "$fixture/original" "$HOME/startup"

python3 - << 'PY'
from pathlib import Path
import os

home = Path.home()
for name, content in {
    ".vimrc": "prior Vim settings\n",
    ".spacemacs": "prior Spacemacs settings\n",
    ".tmux.conf": "prior tmux settings\n",
    ".config/ghostty/config": "prior Ghostty settings\n",
}.items():
    path = home / name
    assert path.is_symlink(), path
    backup, = path.parent.glob(path.name + ".backup.*")
    assert backup.read_text() == content, backup
for name, previous in {".tmux.conf.local": "missing-tmux-config", ".shell_aliases": ".previous-aliases"}.items():
    backup, = home.glob(name + ".backup.*")
    assert os.readlink(backup) == previous, backup
    assert os.path.samefile(home / name, Path(os.environ["GNU_DIR"]) / name)
PY

# The legacy managed block moves below user settings. The symlink, file mode,
# contents outside the block, and the second run must all survive.
cat > "$HOME/startup" << 'RC'
# Before
# Load custom shell aliases
if [ -f ~/.shell_aliases ]; then
    source ~/.shell_aliases
fi
# After
RC
ensure_shell_aliases_last "$HOME/.zshrc"
cp "$HOME/startup" "$fixture/reordered"
ensure_shell_aliases_last "$HOME/.zshrc"
cmp "$fixture/reordered" "$HOME/startup"
python3 - << 'PY'
from pathlib import Path
import stat

path = Path.home() / ".zshrc"
assert path.is_symlink()
assert stat.S_IMODE(path.stat().st_mode) == 0o640
assert path.read_text().splitlines() == [
    "# Before", "# After", "# Load custom shell aliases (MUST be last — ble.sh attaches here)",
    "if [ -f ~/.shell_aliases ]; then", "    source ~/.shell_aliases", "fi",
]
PY
echo "PASS: bootstrap, dotfile backups, and shell alias relocation"
