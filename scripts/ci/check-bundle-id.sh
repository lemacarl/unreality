#!/bin/bash
# Fails if AppIdentity.bundleIdentifier (Sources/UnrealityCore/AppIdentity.swift)
# and PRODUCT_BUNDLE_IDENTIFIER in project.yml disagree, or, when --app is
# given, if the built app's Info.plist CFBundleIdentifier differs from them.
# macOS ties privacy (TCC) grants to the bundle ID, so drift is a bug.
# project.yml holds exactly two identifiers: the app's, and the MCP helper's
# (the app's plus ".mcp", ADR 0004); with --app the helper must be in
# Contents/Helpers with that identifier in its embedded Info.plist.
#
# Usage: scripts/ci/check-bundle-id.sh [--app PATH/TO/Unreality.app] [REPO_ROOT]
set -euo pipefail

app=""
if [[ "${1:-}" == "--app" ]]; then
    app="$2"
    shift 2
fi
root="${1:-$(cd "$(dirname "$0")/../.." && pwd)}"

swift_file="$root/Sources/UnrealityCore/AppIdentity.swift"
swift_ids="$(sed -nE 's/^[[:space:]]*public static let bundleIdentifier = "([^"]*)"[[:space:]]*$/\1/p' "$swift_file")"
yml_ids="$(sed -nE 's/^[[:space:]]*PRODUCT_BUNDLE_IDENTIFIER:[[:space:]]*"?([^"[:space:]]+)"?[[:space:]]*$/\1/p' "$root/project.yml")"

if [[ "$(printf '%s\n' "$swift_ids" | grep -c .)" -ne 1 ]]; then
    echo "::error::Expected exactly one 'public static let bundleIdentifier = \"...\"' in AppIdentity.swift, found: '$swift_ids'"
    exit 1
fi
helper_id="$swift_ids.mcp"
if [[ "$(printf '%s\n' "$yml_ids" | grep -c .)" -ne 2 ]]; then
    echo "::error::Expected exactly two PRODUCT_BUNDLE_IDENTIFIERs (app and MCP helper) in project.yml, found: '$yml_ids'"
    exit 1
fi
app_yml_id="$(printf '%s\n' "$yml_ids" | sed -n 1p)"
helper_yml_id="$(printf '%s\n' "$yml_ids" | sed -n 2p)"
if [[ "$swift_ids" != "$app_yml_id" ]]; then
    echo "::error::Bundle ID drift: AppIdentity.bundleIdentifier is '$swift_ids' but project.yml PRODUCT_BUNDLE_IDENTIFIER is '$app_yml_id'"
    exit 1
fi
if [[ "$helper_yml_id" != "$helper_id" ]]; then
    echo "::error::Bundle ID drift: the MCP helper's PRODUCT_BUNDLE_IDENTIFIER is '$helper_yml_id', expected '$helper_id'"
    exit 1
fi

if [[ -n "$app" ]]; then
    built_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
    if [[ "$built_id" != "$swift_ids" ]]; then
        echo "::error::Bundle ID drift: built app CFBundleIdentifier is '$built_id', expected '$swift_ids'"
        exit 1
    fi
    helper="$app/Contents/Helpers/unreality-mcp"
    if [[ ! -x "$helper" ]]; then
        echo "::error::The MCP helper is missing from the built app (Contents/Helpers/unreality-mcp)"
        exit 1
    fi
    if ! launchctl plist __TEXT,__info_plist "$helper" | grep -qF "\"CFBundleIdentifier\" = \"$helper_id\";"; then
        echo "::error::Bundle ID drift: the built MCP helper's embedded Info.plist does not name '$helper_id'"
        exit 1
    fi
    echo "Bundle ID OK: $swift_ids and $helper_id (AppIdentity, project.yml, built Info.plists)."
else
    echo "Bundle ID OK: $swift_ids and $helper_id (AppIdentity, project.yml)."
fi
