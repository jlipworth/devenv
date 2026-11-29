#!/bin/sh
set -eu

if [ -z "${PLUGIN_TOKEN:-}" ]; then
    printf '%s\n' 'Missing the Woodpecker Renovate token.' >&2
    exit 1
fi

export RENOVATE_TOKEN="$PLUGIN_TOKEN"
unset PLUGIN_TOKEN
export RENOVATE_PLATFORM=github
export RENOVATE_REPOSITORIES=jlipworth/devenv
export RENOVATE_GIT_AUTHOR='Renovate Bot <renovate@noreply.github.com>'
export RENOVATE_EXIT_CODE_FOR_ERRORS=true
export LOG_LEVEL=info

exec renovate
