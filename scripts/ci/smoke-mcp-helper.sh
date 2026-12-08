#!/bin/bash
# Runs the built MCP helper (#230) once: it must answer server/discover and
# refuse a tool call while the server switch is off (no settings on a CI
# runner), and refuse to start with an argument.
#
# Usage: scripts/ci/smoke-mcp-helper.sh PATH/TO/unreality-mcp
set -euo pipefail

helper="$1"
meta='"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}'
output="$(printf '%s\n%s\n' \
    '{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{}}' \
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"get_status\",\"arguments\":{},$meta}}" \
    | "$helper")"
lines="$(grep -c . <<<"$output")"
[[ "$lines" -eq 2 ]] || { echo "::error::expected 2 answers, got $lines: $output"; exit 1; }
grep -q '"supportedVersions"' <<<"$(sed -n 1p <<<"$output")" \
    || { echo "::error::server/discover answer lacks supportedVersions: $output"; exit 1; }
second="$(sed -n 2p <<<"$output")"
grep -q '"isError":true' <<<"$second" && grep -q 'turned off' <<<"$second" \
    || { echo "::error::tool call was not refused with the server off: $second"; exit 1; }
# Settings come from the app's stored domain only: the switch turned on in
# the global domain or the helper's own domain must not count, and turning
# it on in the app's domain must count at the next call (no restart).
status_call="{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"tools/call\",\"params\":{\"name\":\"get_status\",\"arguments\":{},$meta}}"
cleanup() {
    defaults delete -g settings_mcpServerEnabled 2>/dev/null || true
    defaults delete com.lemacarl.unreality.mcp settings_mcpServerEnabled 2>/dev/null || true
    defaults delete com.lemacarl.unreality settings_mcpServerEnabled 2>/dev/null || true
}
trap cleanup EXIT
defaults write -g settings_mcpServerEnabled -bool YES
defaults write com.lemacarl.unreality.mcp settings_mcpServerEnabled -bool YES
other="$(printf '%s\n' "$status_call" | "$helper")"
grep -q 'turned off' <<<"$other" \
    || { echo "::error::a switch outside the app's domain turned the server on: $other"; exit 1; }
cleanup
on="$( { printf '%s\n' "$status_call"; sleep 2; defaults write com.lemacarl.unreality settings_mcpServerEnabled -bool YES
         sleep 1; printf '%s\n' "$status_call"; } | "$helper")"
grep -q 'turned off' <<<"$(sed -n 1p <<<"$on")" \
    || { echo "::error::the server was on before the app's switch: $on"; exit 1; }
if grep -q 'turned off' <<<"$(sed -n 2p <<<"$on")"; then
    echo "::error::the app's switch did not reach the running helper: $on"
    exit 1
fi
cleanup
if "$helper" --verbose </dev/null 2>/dev/null; then
    echo "::error::the helper started with an argument"
    exit 1
fi
echo "MCP helper smoke test OK."
