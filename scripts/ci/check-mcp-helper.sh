#!/bin/bash
# Backs ADR 0004's "no network" promise for the MCP helper (#230).
#
# Sources: neither Sources/UnrealityMCP nor Sources/UnrealityCore (which the
# helper links statically) names a socket or network API outside comments.
# Binary (when given): it links no Network or CFNetwork framework, and its
# undefined symbols include none of the socket and name-lookup calls, nor
# URLSession, NSURLConnection, NSStream, NSHost, CFSocket or CFStream.
# Exact symbol names (`nm -u`), not substrings, for the C calls: GRDB's
# `sqlite3_bind_*` must not match `_bind`. A tool that fails is a failure.
#
# Usage: scripts/ci/check-mcp-helper.sh --sources-only [REPO_ROOT]
#        scripts/ci/check-mcp-helper.sh --binary PATH/TO/unreality-mcp [REPO_ROOT]
set -euo pipefail

binary=""
case "${1:-}" in
    --sources-only) shift ;;
    --binary) binary="$2"; shift 2 ;;
    *) echo "usage: $0 --sources-only|--binary PATH [REPO_ROOT]" >&2; exit 2 ;;
esac
root="${1:-$(cd "$(dirname "$0")/../.." && pwd)}"

names='URLSession|URLRequest|NSURLConnection|NSStream|getStreamsToHost|NSHost|CFSocket|CFStream|NWConnection|NWListener|NWEndpoint|socket\(|bind\(|listen\(|connect\(|accept\(|connectx|sendto\(|getaddrinfo|gethostbyname|import Network|contentsOf: *(URL|url|link|address)'
status=0
hits="$(grep -rnE --include='*.swift' "$names" "$root/Sources/UnrealityMCP" "$root/Sources/UnrealityCore")" || status=$?
[[ $status -le 1 ]] || { echo "::error::grep failed ($status)"; exit 1; }
hits="$(grep -vE '^[^:]+:[0-9]+:[[:space:]]*//' <<<"$hits" || true)"
if [[ -n "$hits" ]]; then
    echo "::error::The MCP helper's sources name a network API (ADR 0004):"
    echo "$hits"
    exit 1
fi

if [[ -n "$binary" ]]; then
    [[ -x "$binary" ]] || { echo "::error::No MCP helper at $binary"; exit 1; }
    libraries="$(otool -L "$binary")" || { echo "::error::otool failed on $binary"; exit 1; }
    if grep -E '/(Network|CFNetwork)\.framework/' <<<"$libraries"; then
        echo "::error::The MCP helper links a network framework (ADR 0004)"
        exit 1
    fi
    symbols="$(nm -u "$binary")" || { echo "::error::nm failed on $binary"; exit 1; }
    [[ -n "$symbols" ]] || { echo "::error::nm listed no undefined symbols in $binary"; exit 1; }
    calls='_(socket|bind|listen|connect|connectx|accept|sendto|sendmsg|getaddrinfo|gethostbyname|gethostbyname2)(\$.*)?'
    if bad="$(grep -xE "$calls" <<<"$symbols")"; then
        echo "::error::The MCP helper uses a network API symbol (ADR 0004): $bad"
        exit 1
    fi
    if bad="$(grep -E 'URLSession|NSURLConnection|NSStream|NSHost|CFSocket|CFStream|nw_connection|nw_listener' <<<"$symbols")"; then
        echo "::error::The MCP helper uses a network API symbol (ADR 0004): $bad"
        exit 1
    fi
    echo "MCP helper OK: no network framework or symbol in $binary; sources clean."
else
    echo "MCP helper sources OK: no network API names."
fi
