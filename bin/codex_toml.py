"""Read the subset of TOML that the Codex config editors can safely rewrite."""

import json
import re

try:
    import tomllib
except ModuleNotFoundError:  # macOS system Python 3.9
    tomllib = None


BARE_OR_QUOTED = r"""(?:"(?:[^"\\]|\\.)*"|'[^']*'|[A-Za-z0-9_-]+)"""
DOTTED = BARE_OR_QUOTED + r"(?:\s*\.\s*" + BARE_OR_QUOTED + r")*"
HEADER = re.compile(r"^\[\s*(" + DOTTED + r")\s*\]\s*(?:#.*)?$")
KEY = re.compile(r"^\s*(" + DOTTED + r")\s*=")


def normalize(dotted):
    parts = []
    for part in re.findall(BARE_OR_QUOTED, dotted):
        if part.startswith('"'):
            part = tomllib.loads("key = " + part)["key"] if tomllib else json.loads(part)
        elif part.startswith("'"):
            part = part[1:-1]
        parts.append(part)
    return tuple(parts)


def depth_change(line):
    """Net [ / { nesting opened by this line, ignoring strings and comments."""
    depth, quote, i = 0, None, 0
    while i < len(line):
        c = line[i]
        if quote:
            if c == "\\" and quote == '"':
                i += 2
                continue
            if c == quote:
                quote = None
        elif c in "\"'":
            quote = c
        elif c == "#":
            break
        elif c in "[{":
            depth += 1
        elif c in "]}":
            depth -= 1
        i += 1
    return depth


def parse(text):
    """Return [(name, header_line, entries, leading)]; root has name None.

    entries is a list of (key, lines); key is None for comments and blanks.
    leading holds the comment/blank lines directly above the header, so a
    comment introducing a table stays with it.
    """
    if tomllib:
        tomllib.loads(text)
    tables = [(None, None, [], [])]
    depth = 0
    for line in text.splitlines():
        if '"""' in line or "'''" in line:
            raise ValueError("multi-line strings are not supported")
        entries = tables[-1][2]
        if depth > 0:
            entries[-1][1].append(line)
            depth += depth_change(line)
            continue
        stripped = line.lstrip()
        if stripped.startswith("[["):
            raise ValueError("arrays of tables are not supported: " + line)
        if stripped.startswith("["):
            match = HEADER.match(stripped)
            if not match:
                raise ValueError("unrecognized table header: " + line)
            leading = []
            while entries and entries[-1][0] is None:
                leading = entries.pop()[1] + leading
            tables.append((normalize(match.group(1)), line.rstrip(), [], leading))
            continue
        match = KEY.match(line)
        if match:
            entries.append((normalize(match.group(1)), [line]))
            depth = depth_change(line)
        elif not stripped or stripped.startswith("#"):
            entries.append((None, [line]))
        else:
            raise ValueError("unrecognized TOML statement")
    if depth != 0:
        raise ValueError("unterminated array or inline table")
    # Catch duplicate or conflicting paths even on system Python without tomllib.
    headers, values, parents, dotted_tables = set(), set(), set(), set()
    for name, _, entries, _ in tables:
        section = name or ()
        if section in headers or section in values or section in dotted_tables:
            raise ValueError("duplicate or conflicting table: " + ".".join(section))
        headers.add(section)
        for key, _ in entries:
            if key is None:
                continue
            path = section + key
            if path in values or path in headers or path in parents:
                raise ValueError("duplicate or conflicting key: " + ".".join(path))
            values.add(path)
            dotted_tables.update(path[:i] for i in range(len(section) + 1, len(path)))
            parents.update(path[:i] for i in range(1, len(path)))
        parents.update(section[:i] for i in range(1, len(section)))
    if values & parents:
        raise ValueError("key used as a table")
    return tables
