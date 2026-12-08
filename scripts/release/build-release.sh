#!/bin/bash
# Release build steps (#46), run from the repository root with XcodeGen and
# the pinned Xcode on PATH. Each step reads environment variables:
#
#   build     VERSION, BUILD_NUMBER: archive Unreality.app in Release,
#             UNSIGNED, with the package versions and revisions locked by
#             Package.resolved. No secrets are needed or present while
#             project and package code builds.
#   sign      TEAM_ID, KEYCHAIN: sign the app with the team's one
#             "Developer ID Application" identity (hardened runtime, secure
#             timestamp, App/Unreality.entitlements) and check the signature.
#             ADHOC=1 signs ad hoc instead (dry run), still checking the
#             hardened runtime and the exact entitlements.
#   package   VERSION, SIGNED=1 with TEAM_ID and KEYCHAIN to sign the DMG:
#             make OUT_DIR/Unreality-VERSION.dmg (default dist/) and its
#             .sha256. Only the DMG is stapled, not the app inside it.
#   notarize  VERSION, NOTARY_KEY_PATH, NOTARY_KEY_ID, NOTARY_ISSUER_ID:
#             notarise the DMG with an App Store Connect API key, staple
#             and check it.
#
# Dry run: `VERSION=0.1.0 ADHOC=1 scripts/release/build-release.sh build sign package`.
set -euo pipefail

fail() { echo "::error::$*" >&2; exit 1; }

work=".build/release-dist"
app="$work/Unreality.xcarchive/Products/Applications/Unreality.app"
out="${OUT_DIR:-dist}"
# The exact entitlements a release may carry: anything else (such as
# get-task-allow or a cs.* exception) weakens the hardened runtime.
expected_entitlements="com.apple.security.automation.apple-events,com.apple.security.device.camera"

need() { for name in "$@"; do [[ -n "${!name:-}" ]] || fail "missing $name"; done; }
check_version() {
    [[ "${VERSION:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "VERSION must be MAJOR.MINOR.PATCH, got '${VERSION:-}'"
}
dmg_path() { echo "$out/Unreality-$VERSION.dmg"; }

# The SHA-1 of the team's Developer ID Application identity in KEYCHAIN; a
# name would match by substring and could pick another identity.
identity_hash() {
    need TEAM_ID KEYCHAIN
    [[ "$TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || fail "TEAM_ID must be a 10-character team ID"
    local identities matches
    identities="$(security find-identity -v -p codesigning "$KEYCHAIN")"
    matches="$(grep -E "\"Developer ID Application: .*\\($TEAM_ID\\)\"" <<<"$identities" || true)"
    [[ "$(grep -c . <<<"$matches")" -eq 1 ]] || fail "expected one Developer ID Application identity for the team"
    awk '{print $2}' <<<"$matches"
}

step_build() {
    check_version
    local build="${BUILD_NUMBER:-1}"
    [[ "$build" =~ ^[0-9]+$ ]] || fail "BUILD_NUMBER must be a number, got '$build'"
    rm -rf "$work"
    mkdir -p "$work"
    xcodegen generate
    # Xcode reads the resolved versions from the project's workspace, not the
    # root Package.resolved, so put it there and forbid resolving anew.
    local resolved="Unreality.xcodeproj/project.xcworkspace/xcshareddata/swiftpm"
    mkdir -p "$resolved"
    cp Package.resolved "$resolved/Package.resolved"
    xcodebuild archive \
        -project Unreality.xcodeproj -scheme Unreality -configuration Release \
        -destination 'generic/platform=macOS' -archivePath "$work/Unreality.xcarchive" \
        -derivedDataPath "$work/derived" -disableAutomaticPackageResolution \
        "MARKETING_VERSION=$VERSION" "CURRENT_PROJECT_VERSION=$build" CODE_SIGNING_ALLOWED=NO
    [[ -d "$app" ]] || fail "archive has no Unreality.app"
    scripts/ci/check-bundle-id.sh --app "$app"
    local plist="$app/Contents/Info.plist"
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")" == "$VERSION" ]] \
        || fail "built app has the wrong CFBundleShortVersionString"
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")" == "$build" ]] \
        || fail "built app has the wrong CFBundleVersion"
}

step_sign() {
    [[ -d "$app" ]] || fail "run the build step first"
    local sign_args
    if [[ "${ADHOC:-0}" == 1 ]]; then
        sign_args=(--sign -)
    else
        local hash
        hash="$(identity_hash)"
        sign_args=(--sign "$hash" --keychain "$KEYCHAIN" --timestamp)
    fi
    # Nested code first, then the app. The MCP helper (ADR 0004) keeps its
    # own identifier and gets no entitlements.
    local helper="$app/Contents/Helpers/unreality-mcp" helper_id="com.lemacarl.unreality.mcp"
    [[ -x "$helper" ]] || fail "the MCP helper is missing from the app"
    while IFS= read -r -d '' nested; do
        if [[ "$nested" == "$helper" ]]; then
            codesign --force "${sign_args[@]}" --options runtime --identifier "$helper_id" "$nested"
        else
            codesign --force "${sign_args[@]}" --options runtime "$nested"
        fi
    done < <(find "$app/Contents" -depth \( -name '*.framework' -o -name '*.dylib' -o -name '*.xpc' \
        -o -name '*.appex' -o -name '*.app' -o \( -type f -perm -u+x -path '*/Helpers/*' \) \) -print0)
    codesign --force "${sign_args[@]}" --options runtime --entitlements App/Unreality.entitlements "$app"

    codesign --verify --deep --strict --verbose=2 "$app"
    local details
    details="$(codesign --display --verbose=4 "$app" 2>&1)"
    grep -q '^CodeDirectory .*flags=.*runtime' <<<"$details" || fail "app is not signed with the hardened runtime"
    if [[ "${ADHOC:-0}" != 1 ]]; then
        grep -q '^Timestamp=' <<<"$details" || fail "app signature has no secure timestamp"
        grep -q "^TeamIdentifier=$TEAM_ID\$" <<<"$details" || fail "app is signed by another team"
        grep -q '^Authority=Developer ID Application: ' <<<"$details" || fail "app is not signed with Developer ID"
    fi
    local helper_details
    helper_details="$(codesign --display --verbose=4 "$helper" 2>&1)"
    grep -q "^Identifier=$helper_id\$" <<<"$helper_details" || fail "MCP helper is not signed as $helper_id"
    grep -q '^CodeDirectory .*flags=.*runtime' <<<"$helper_details" || fail "MCP helper lacks the hardened runtime"
    if [[ "${ADHOC:-0}" != 1 ]]; then
        grep -q "^TeamIdentifier=$TEAM_ID\$" <<<"$helper_details" || fail "MCP helper is signed by another team"
    fi
    codesign --display --entitlements - --xml "$helper" 2>/dev/null > "$work/helper-entitlements.plist"
    python3 - "$work/helper-entitlements.plist" <<'PY' || fail "MCP helper has entitlements; it must have none"
import plistlib, sys
data = open(sys.argv[1], "rb").read().strip()
sys.exit(0 if not data or not plistlib.loads(data) else 1)
PY
    scripts/ci/check-mcp-helper.sh --binary "$helper" || fail "MCP helper failed the no-network check"
    codesign --display --entitlements - --xml "$app" 2>/dev/null > "$work/entitlements.plist"
    python3 - "$work/entitlements.plist" "$expected_entitlements" <<'PY' || fail "app entitlements are not exactly the expected set"
import plistlib, sys
entitlements = plistlib.load(open(sys.argv[1], "rb"))
expected = set(sys.argv[2].split(","))
sys.exit(0 if set(entitlements) == expected and all(entitlements[k] is True for k in expected) else 1)
PY
}

step_package() {
    check_version
    [[ -d "$app" ]] || fail "run the build step first"
    rm -rf "$work/dmg"
    mkdir -p "$out" "$work/dmg"
    ditto "$app" "$work/dmg/Unreality.app"
    ln -s /Applications "$work/dmg/Applications"
    local dmg
    dmg="$(dmg_path)"
    rm -f "$dmg" "$dmg.sha256"
    local attempt
    for attempt in 1 2 3; do # hdiutil sometimes fails with "Resource busy"
        rm -f "$dmg"
        hdiutil create -volname "Unreality $VERSION" -srcfolder "$work/dmg" -fs HFS+ -format UDZO "$dmg" && break
        [[ $attempt -lt 3 ]] || fail "hdiutil create failed"
        sleep 5
    done
    if [[ "${SIGNED:-0}" == 1 ]]; then
        local hash
        hash="$(identity_hash)"
        codesign --sign "$hash" --keychain "$KEYCHAIN" --timestamp "$dmg"
    fi
    (cd "$out" && shasum -a 256 "Unreality-$VERSION.dmg" > "Unreality-$VERSION.dmg.sha256")
    cat "$dmg.sha256"
}

step_notarize() {
    check_version
    need NOTARY_KEY_PATH NOTARY_KEY_ID NOTARY_ISSUER_ID
    local dmg result status id
    dmg="$(dmg_path)"
    result="$work/notary.json"
    local auth=(--key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID")
    xcrun notarytool submit "$dmg" "${auth[@]}" --wait --timeout 45m --output-format json > "$result" || true
    status="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("status", ""))' "$result" 2>/dev/null || true)"
    if [[ "$status" != "Accepted" ]]; then
        id="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("id", ""))' "$result" 2>/dev/null || true)"
        [[ -z "$id" ]] || xcrun notarytool log "$id" "${auth[@]}" || true
        fail "notarisation status '$status'"
    fi
    xcrun stapler staple "$dmg"
    xcrun stapler validate "$dmg"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
}

[[ $# -gt 0 ]] || fail "usage: build-release.sh build|sign|package|notarize ..."
for step in "$@"; do
    case "$step" in
        build) step_build ;;
        sign) step_sign ;;
        package) step_package ;;
        notarize) step_notarize ;;
        *) fail "unknown step '$step'" ;;
    esac
done
