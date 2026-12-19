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
import os
import re
import subprocess
import sys
from pathlib import Path

DIRECTIVE_RE = re.compile(r"""^\s*(tap|brew|cask)\s+["']([^"']+)["'](?:\s+(.*))?$""")
SUPPORTED_MACOS_CONDITIONS = {
    "",
    "if OS.mac?",
    'if OS.mac? || ENV["DISPLAY"]',
    "if OS.mac? || ENV['DISPLAY']",
}
SKIPPED_LINUX_CONDITIONS = {
    "if OS.linux?",
}


def run_lines(brew: str, *args: str) -> set[str]:
    proc = subprocess.run([brew, *args], capture_output=True, text=True, check=True)
    return {line.strip() for line in proc.stdout.splitlines() if line.strip()}


def brew_prefix(brew: str) -> Path:
    return Path(
        subprocess.run([brew, "--prefix"], capture_output=True, text=True, check=True).stdout.strip()
    )


def load_inventory(brew: str) -> tuple[Path, set[str], set[str], set[str]]:
    inv_path = os.environ.get("MACOS_CI_BREW_INVENTORY", "")
    if inv_path:
        path = Path(inv_path)
        if path.is_file():
            try:
                data = json.loads(path.read_text(encoding="utf-8"))
                if data.get("brew") == brew:
                    return (
                        Path(data["prefix"]),
                        set(data["taps"]),
                        set(data["formulae"]),
                        set(data["casks"]),
                    )
            except (OSError, KeyError, json.JSONDecodeError):
                pass
    return (
        brew_prefix(brew),
        run_lines(brew, "tap"),
        run_lines(brew, "list", "--formula"),
        run_lines(brew, "list", "--cask"),
    )


def dump_inventory(brew: str, output_path: Path) -> int:
    prefix = brew_prefix(brew)
    data = {
        "brew": brew,
        "prefix": str(prefix),
        "taps": sorted(run_lines(brew, "tap")),
        "formulae": sorted(run_lines(brew, "list", "--formula")),
        "casks": sorted(run_lines(brew, "list", "--cask")),
    }
    output_path.write_text(json.dumps(data), encoding="utf-8")
    return 0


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


def formula_cellar_dir(name: str, prefix: Path) -> Path | None:
    short = name.rsplit("/", 1)[-1]
    cellar_dir = prefix / "Cellar" / short
    if not cellar_dir.is_dir():
        opt_dir = prefix / "opt" / short
        if opt_dir.is_dir():
            resolved = opt_dir.resolve()
            if resolved.parent.parent.name == "Cellar":
                cellar_dir = resolved.parent
    return cellar_dir if cellar_dir.is_dir() else None


def formula_versions(name: str, prefix: Path) -> list[str]:
    cellar_dir = formula_cellar_dir(name, prefix)
    if cellar_dir is None:
        return []
    return sorted(p.name for p in cellar_dir.iterdir() if p.is_dir() and not p.name.startswith("."))


def package_files(root: Path | None) -> list[str]:
    if root is None or not root.is_dir():
        return []
    files: list[str] = []
    for path in sorted(root.rglob("*")):
        if path.is_file() or path.is_symlink():
            files.append(str(path))
    return files


def cask_versions(name: str, prefix: Path) -> list[str]:
    short = name.rsplit("/", 1)[-1]
    cask_dir = prefix / "Caskroom" / short
    if not cask_dir.is_dir():
        return []
    return sorted(p.name for p in cask_dir.iterdir() if p.is_dir() and not p.name.startswith("."))


def strip_comment(raw_line: str) -> str:
    in_single = False
    in_double = False
    for idx, ch in enumerate(raw_line):
        if ch == "'" and not in_double:
            in_single = not in_single
        elif ch == '"' and not in_single:
            in_double = not in_double
        elif ch == "#" and not in_single and not in_double:
            return raw_line[:idx].strip()
    return raw_line.strip()


def check_brewfiles(brew: str, paths: list[Path]) -> list[str]:
    prefix, taps, formulae, casks = load_inventory(brew)

    failures: list[str] = []
    for path in paths:
        for line_no, raw_line in enumerate(path.read_text(encoding="utf-8").splitlines(), start=1):
            line = strip_comment(raw_line)
            if not line:
                continue
            match = DIRECTIVE_RE.match(line)
            if not match:
                failures.append(f"{path}:{line_no}: unsupported Brewfile syntax: {line}")
                continue
            kind, name, rest = match.groups()
            condition = " ".join((rest or "").split())
            if condition in SKIPPED_LINUX_CONDITIONS:
                continue
            if condition not in SUPPORTED_MACOS_CONDITIONS:
                failures.append(
                    f"{path}:{line_no}: unsupported Brewfile condition/options: {condition}"
                )
                continue
            if kind == "tap":
                if name not in taps:
                    failures.append(f"{path}: missing tap {name}")
            elif kind == "brew":
                if not is_formula_installed(name, prefix, taps, formulae):
                    failures.append(f"{path}: missing formula {name}")
            elif kind == "cask":
                if not is_cask_installed(name, casks):
                    failures.append(f"{path}: missing cask {name}")
    return failures


def handle_list(args: list[str]) -> int:
    cask = False
    formula = False
    versions = False
    verbose = False
    positional: list[str] = []
    for arg in args:
        if arg in ("--cask", "--casks"):
            cask = True
        elif arg in ("--formula", "--formulae"):
            formula = True
        elif arg == "--versions":
            versions = True
        elif arg in ("-v", "--verbose"):
            verbose = True
        elif not arg.startswith("-"):
            positional.append(arg)
    if len(positional) < 2:
        print("usage: macos-brewfile-check.py --list [flags] REAL_BREW PACKAGE...", file=sys.stderr)
        return 64
    brew, packages = positional[0], positional[1:]
    prefix, taps, formulae, casks = load_inventory(brew)

    missing = False
    for pkg in packages:
        is_cask_match = False
        if cask:
            found = is_cask_installed(pkg, casks)
            is_cask_match = found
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
                is_cask_match = True
                vers = cask_versions(pkg, prefix) if versions else []
            else:
                found = False
                vers = []

        if not found:
            missing = True
            continue
        if verbose:
            root = (
                prefix / "Caskroom" / pkg.rsplit("/", 1)[-1]
                if is_cask_match
                else formula_cellar_dir(pkg, prefix)
            )
            for file_path in package_files(root):
                print(file_path)
        elif versions:
            print(f"{pkg} {' '.join(vers)}" if vers else pkg)
        else:
            print(pkg)
    return 1 if missing else 0


def main(argv: list[str]) -> int:
    if not argv:
        print(
            "usage: macos-brewfile-check.py [--list [flags] | --dump-inventory OUT] REAL_BREW ARGS...",
            file=sys.stderr,
        )
        return 64
    if argv[0] == "--dump-inventory":
        if len(argv) != 3:
            print("usage: macos-brewfile-check.py --dump-inventory REAL_BREW OUTPUT", file=sys.stderr)
            return 64
        return dump_inventory(argv[1], Path(argv[2]))
    if argv[0] == "--list":
        return handle_list(argv[1:])
    if len(argv) < 2:
        print("usage: macos-brewfile-check.py REAL_BREW BREWFILE...", file=sys.stderr)
        return 64
    brew = argv[0]
    paths = [Path(p) for p in argv[1:]]
    failures = check_brewfiles(brew, paths)
    if failures:
        for item in failures:
            print(item, file=sys.stderr)
        return 69
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
