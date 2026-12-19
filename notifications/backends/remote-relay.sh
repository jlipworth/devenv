#!/usr/bin/env bash

set -euo pipefail

debug_log() {
    if [[ "${AI_NOTIFY_DEBUG:-0}" == "1" ]]; then
        printf '[ai-notify] %s\n' "$*" >&2
    fi
}

socket_path="${AI_NOTIFY_RELAY_SOCKET:-$HOME/.cache/ai-notify/relay.sock}"
relay_tcp="${AI_NOTIFY_RELAY_TCP:-}"
relay_port="${AI_NOTIFY_RELAY_TCP_PORT:-31997}"

if ! command -v nc > /dev/null 2>&1; then
    debug_log "remote relay skipped: nc missing"
    exit 0
fi

if [[ -z "$relay_tcp" && ! -S "$socket_path" ]]; then
    if nc -z -w 1 127.0.0.1 "$relay_port" > /dev/null 2>&1; then
        relay_tcp="127.0.0.1:$relay_port"
    else
        debug_log "remote relay target not available: $socket_path or 127.0.0.1:$relay_port"
        exit 0
    fi
fi

b64() {
    local b64_help
    b64_help="$(base64 --help 2>&1 || true)"
    if grep -q -- '-w' <<< "$b64_help"; then
        printf '%s' "$1" | base64 -w 0
    else
        printf '%s' "$1" | base64 | tr -d '\n'
    fi
}

title="${AI_NOTIFY_TITLE:-Task finished}"
body="${AI_NOTIFY_BODY:-A background task completed.}"
terminal="${AI_NOTIFY_TERMINAL_NAME:-}"

send_payload() {
    printf 'ai-notify-v1\n'
    printf 'terminal=%s\n' "$(b64 "$terminal")"
    printf 'title=%s\n' "$(b64 "$title")"
    printf 'body=%s\n' "$(b64 "$body")"
}

if [[ -n "$relay_tcp" ]]; then
    relay_host="${relay_tcp%:*}"
    relay_port="${relay_tcp##*:}"
    send_payload | nc -w 1 "$relay_host" "$relay_port" > /dev/null 2>&1 || true
else
    send_payload | nc -U -w 1 "$socket_path" > /dev/null 2>&1 || true
fi
