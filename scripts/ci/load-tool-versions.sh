#!/bin/bash
# Prints the pinned tool versions from scripts/ci/tool-versions.env as
# KEY=value lines for $GITHUB_ENV. Only the expected keys are emitted, each
# exactly once and in a strict format (versions are dotted numbers, digests
# 64 lowercase hex characters), so an edit to the file cannot inject other
# variables (PATH, BASH_ENV, NODE_OPTIONS, ...) into later workflow steps.
#
# Usage: scripts/ci/load-tool-versions.sh [ENV_FILE] >> "$GITHUB_ENV"
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
env_file="${1:-$root/scripts/ci/tool-versions.env}"

version='[0-9]+(\.[0-9]+)*'
digest='[0-9a-f]{64}'
expected=(
    "XCODE_VERSION:$version"
    "SWIFT_VERSION:$version"
    "XCODEGEN_VERSION:$version"
    "XCODEGEN_SHA256:$digest"
    "SWIFTLINT_VERSION:$version"
    "SWIFTLINT_SHA256:$digest"
)

failures=0
output=()
for entry in "${expected[@]}"; do
    key="${entry%%:*}" pattern="${entry#*:}"
    matches="$(grep -E "^$key=" "$env_file" || true)"
    count="$(grep -cE "^$key=" "$env_file" || true)"
    if [[ "$count" -ne 1 ]]; then
        echo "::error::$key must appear exactly once in ${env_file#"$root"/} (found $count)" >&2
        failures=$((failures + 1))
    elif ! grep -qxE "$key=$pattern" <<<"$matches"; then
        echo "::error::$key in ${env_file#"$root"/} has an unexpected format" >&2
        failures=$((failures + 1))
    else
        output+=("$matches")
    fi
done

# Any other assignment-like line is a mistake (or an injection attempt).
# (Built with a loop: macOS ships bash 3.2.)
keys=""
for entry in "${expected[@]}"; do
    keys="${keys:+$keys|}${entry%%:*}"
done
unexpected="$(grep -E '^[[:space:]]*[^#[:space:]]' "$env_file" | grep -vE "^($keys)=" || true)"
if [[ -n "$unexpected" ]]; then
    echo "::error::unexpected lines in ${env_file#"$root"/} (only the pinned keys are allowed):" >&2
    sed 's/^/  /' <<<"$unexpected" >&2
    failures=$((failures + 1))
fi

if [[ "$failures" -gt 0 ]]; then
    exit 1
fi
printf '%s\n' "${output[@]}"
