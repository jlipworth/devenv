#!/usr/bin/env python3
"""Read-only Homebrew queries for macOS CI when Homebrew cannot lock its API cache.

Homebrew 5+ tries to refresh its JSON API into
`$HOMEBREW_PREFIX/var/homebrew/locks/*.download.lock` when a runner account's
cache is cold or stale. The unprivileged `ci` account intentionally cannot write
to the shared Homebrew prefix, so fall back to pure local read-only queries
(`brew --prefix`, `brew tap`, `brew list --formula`, `brew list --cask`, and
local Cellar/Caskroom/opt metadata), which never touch the API or lock files.
"""

from __future__ import annotations

import json
import re
import subprocess
import sys
from pathlib import Path

DIRECTIVE_RE = re.compile(r"""^\s*(tap|brew|cask)\s+["']([^"']+)["'](.*)$""")


def run_lines(brew: str, *args: str) -> set[str]:
    proc = subprocess.run([brew, *args], capture_output=True, text=True, check=True)
    return {line.strip() for line in proc.stdout.splitlines() if line.strip()}


def brew_prefix(brew: str) -> Path:
    return Path(
        subprocess.run([brew, "--prefix"], capture_output=True, text=True, check=True).stdout.strip()
    )


def receipt_matches_tap(cellar_dir: Path, tap_name: str) -> bool:
    receipts = list(cellar_dir.glob("*/INSTALL_RECEIPT.json"))
    if not receipts:
        return False
    for receipt in receipts:
        try:
            data = json.loads(receipt.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError):
            continue
        if data.get("source", {}).get("tap") == tap_name:
            return True
    return False


def is_formula_installed(
    name: str, prefix: Path, taps: set[str], formulae: set[str]
) -> bool:
    if "/" in name:
        tap_name, short = name.rsplit("/", 1)
        if name in formulae:
            return True
        if short not in formulae:
            return False
        cellar_dir = prefix / "Cellar" / short
        if cellar_dir.is_dir():
            return receipt_matches_tap(cellar_dir, tap_name)
        return tap_name in taps
    return name in formulae or (prefix / "opt" / name).is_dir()


def is_cask_installed(name: str, casks: set[str]) -> bool:
    short = name.rsplit("/", 1)[-1]
    return name in casks or short in casks


def formula_versions(name: str, prefix: Path) -> list[str]:
    short = name.rsplit("/", 1)[-1]
    cellar_dir = prefix / "Cellar" / short
    if not cellar_dir.is_dir():
        opt_dir = prefix / "opt" / short
        if opt_dir.is_dir():
            resolved = opt_dir.resolve()
            if resolved.parent.parent.name == "Cellar":
                cellar_dir = resolved.parent
    if not cellar_dir.is_dir():
        return []
    return sorted(p.name for p in cellar_dir.iterdir() if p.is_dir() and not p.name.startswith("."))


def cask_versions(name: str, prefix: Path) -> list[str]:
    short = name.rsplit("/", 1)[-1]
    cask_dir = prefix / "Caskroom" / short
    if not cask_dir.is_dir():
        return []
    return sorted(p.name for p in cask_dir.iterdir() if p.is_dir() and not p.name.startswith("."))


def check_brewfiles(brew: str, paths: list[Path]) -> list[str]:
    prefix = brew_prefix(brew)
    taps = run_lines(brew, "tap")
    formulae = run_lines(brew, "list", "--formula")
    casks = run_lines(brew, "list", "--cask")

    missing: list[str] = []
    for path in paths:
        for raw_line in path.read_text(encoding="utf-8").splitlines():
            line = raw_line.split("#", 1)[0].strip()
            if not line:
                continue
            match = DIRECTIVE_RE.match(line)
            if not match:
                continue
            kind, name, rest = match.groups()
            if "OS.linux?" in rest and "OS.mac?" not in rest:
                continue
            if kind == "tap":
                if name not in taps:
                    missing.append(f"{path}: missing tap {name}")
            elif kind == "brew":
                if not is_formula_installed(name, prefix, taps, formulae):
                    missing.append(f"{path}: missing formula {name}")
            elif kind == "cask":
                if not is_cask_installed(name, casks):
                    missing.append(f"{path}: missing cask {name}")
    return missing


def handle_list(args: list[str]) -> int:
    cask = False
    formula = False
    versions = False
    positional: list[str] = []
    for arg in args:
        if arg in ("--cask", "--casks"):
            cask = True
        elif arg in ("--formula", "--formulae"):
            formula = True
        elif arg == "--versions":
            versions = True
        elif not arg.startswith("-"):
            positional.append(arg)
    if len(positional) < 2:
        print("usage: macos-brewfile-check.py --list [flags] REAL_BREW PACKAGE...", file=sys.stderr)
        return 64
    brew, packages = positional[0], positional[1:]
    prefix = brew_prefix(brew)
    taps = run_lines(brew, "tap")
    formulae = set() if cask else run_lines(brew, "list", "--formula")
    casks = set() if formula else run_lines(brew, "list", "--cask")

    missing = False
    for pkg in packages:
        if cask:
            found = is_cask_installed(pkg, casks)
            vers = cask_versions(pkg, prefix) if (found and versions) else []
        elif formula:
            found = is_formula_installed(pkg, prefix, taps, formulae)
            vers = formula_versions(pkg, prefix) if (found and versions) else []
        else:
            if is_formula_installed(pkg, prefix, taps, formulae):
                found = True
                vers = formula_versions(pkg, prefix) if versions else []
            elif is_cask_installed(pkg, casks):
                found = True
                vers = cask_versions(pkg, prefix) if versions else []
            else:
                found = False
                vers = []

        if not found:
            missing = True
            continue
        if versions:
            print(f"{pkg} {' '.join(vers)}" if vers else pkg)
        else:
            print(pkg)
    return 1 if missing else 0


def main(argv: list[str]) -> int:
    if not argv:
        print("usage: macos-brewfile-check.py [--list [flags]] REAL_BREW ARGS...", file=sys.stderr)
        return 64
    if argv[0] == "--list":
        return handle_list(argv[1:])
    if len(argv) < 2:
        print("usage: macos-brewfile-check.py REAL_BREW BREWFILE...", file=sys.stderr)
        return 64
    brew = argv[0]
    paths = [Path(p) for p in argv[1:]]
    missing = check_brewfiles(brew, paths)
    if missing:
        for item in missing:
            print(item, file=sys.stderr)
        return 69
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
