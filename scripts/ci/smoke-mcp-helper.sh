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
if "$helper" --verbose </dev/null 2>/dev/null; then
    echo "::error::the helper started with an argument"
    exit 1
fi
echo "MCP helper smoke test OK."
