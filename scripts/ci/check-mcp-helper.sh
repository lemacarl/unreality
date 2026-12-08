#!/bin/bash
# Backs ADR 0004's "no network" promise for the MCP helper (#230).
#
# Sources: Sources/UnrealityMCP names no socket or network API.
# Binary (when given): it links no Network or CFNetwork framework, and its
# undefined symbols include none of the socket calls, URLSession or
# CFSocket. Exact symbol names (`nm -u`), not substrings: GRDB's
# `sqlite3_bind_*` must not match `_bind`.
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

names='URLSession|URLRequest|CFSocket|CFStream|NWConnection|NWListener|NWEndpoint|socket\(|bind\(|listen\(|connect\(|accept\(|getaddrinfo|import Network'
if hits="$(grep -rnE "$names" "$root/Sources/UnrealityMCP")"; then
    echo "::error::The MCP helper's sources name a network API (ADR 0004):"
    echo "$hits"
    exit 1
fi

if [[ -n "$binary" ]]; then
    [[ -x "$binary" ]] || { echo "::error::No MCP helper at $binary"; exit 1; }
    if otool -L "$binary" | grep -E '/(Network|CFNetwork)\.framework/'; then
        echo "::error::The MCP helper links a network framework (ADR 0004)"
        exit 1
    fi
    symbols="$(nm -u "$binary")"
    if bad="$(grep -xE '_(socket|bind|listen|connect|accept)(\$.*)?' <<<"$symbols")"; then
        echo "::error::The MCP helper uses a network API symbol (ADR 0004): $bad"
        exit 1
    fi
    if bad="$(grep -E 'URLSession|CFSocket|CFStream|nw_connection|nw_listener' <<<"$symbols")"; then
        echo "::error::The MCP helper uses a network API symbol (ADR 0004): $bad"
        exit 1
    fi
    echo "MCP helper OK: no network framework or symbol in $binary; sources clean."
else
    echo "MCP helper sources OK: no network API names."
fi
