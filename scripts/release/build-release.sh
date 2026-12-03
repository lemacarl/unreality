#!/bin/bash
# Builds Unreality.app in Release and packages it as a DMG (#46). Run from
# the repository root with XcodeGen and the pinned Xcode on PATH.
#
#   VERSION=0.1.0 BUILD_NUMBER=42 scripts/release/build-release.sh
#
# SIGNING=unsigned (default) builds without signing: a dry run of the
# packaging, never published. SIGNING=developer-id signs the app (hardened
# runtime, secure timestamp) and the DMG with the "Developer ID Application"
# identity in KEYCHAIN for team TEAM_ID, then notarises the DMG with the App
# Store Connect API key at NOTARY_KEY_PATH (NOTARY_KEY_ID, NOTARY_ISSUER_ID)
# and staples the ticket. Output: OUT_DIR (default dist/) holds
# Unreality-VERSION.dmg and its .sha256.
set -euo pipefail

fail() { echo "::error::$*" >&2; exit 1; }

version="${VERSION:-}"
build="${BUILD_NUMBER:-1}"
signing="${SIGNING:-unsigned}"
out="${OUT_DIR:-dist}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "VERSION must be MAJOR.MINOR.PATCH, got '$version'"
[[ "$build" =~ ^[0-9]+$ ]] || fail "BUILD_NUMBER must be a number, got '$build'"
case "$signing" in
    unsigned) sign_args=(CODE_SIGNING_ALLOWED=NO) ;;
    developer-id)
        for name in TEAM_ID KEYCHAIN NOTARY_KEY_PATH NOTARY_KEY_ID NOTARY_ISSUER_ID; do
            [[ -n "${!name:-}" ]] || fail "SIGNING=developer-id needs $name"
        done
        [[ "$TEAM_ID" =~ ^[A-Z0-9]{10}$ ]] || fail "TEAM_ID must be a 10-character team ID"
        identity="Developer ID Application"
        sign_args=(
            CODE_SIGN_STYLE=Manual "CODE_SIGN_IDENTITY=$identity" "DEVELOPMENT_TEAM=$TEAM_ID"
            "OTHER_CODE_SIGN_FLAGS=--timestamp --keychain $KEYCHAIN"
            CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO ENABLE_HARDENED_RUNTIME=YES
        )
        ;;
    *) fail "SIGNING must be unsigned or developer-id, got '$signing'" ;;
esac

work=".build/release"
archive="$work/Unreality.xcarchive"
rm -rf "$work" "$out"
mkdir -p "$work" "$out"

xcodegen generate
xcodebuild archive \
    -project Unreality.xcodeproj -scheme Unreality -configuration Release \
    -destination 'generic/platform=macOS' -archivePath "$archive" -derivedDataPath "$work/derived" \
    "MARKETING_VERSION=$version" "CURRENT_PROJECT_VERSION=$build" "${sign_args[@]}"

app="$archive/Products/Applications/Unreality.app"
[[ -d "$app" ]] || fail "archive has no Unreality.app"
scripts/ci/check-bundle-id.sh --app "$app"
plist="$app/Contents/Info.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")" == "$version" ]] \
    || fail "built app has the wrong CFBundleShortVersionString"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")" == "$build" ]] \
    || fail "built app has the wrong CFBundleVersion"

if [[ "$signing" == developer-id ]]; then
    codesign --verify --deep --strict --verbose=2 "$app"
    details="$(codesign --display --verbose=4 "$app" 2>&1)"
    grep -q '^CodeDirectory .*flags=.*runtime' <<<"$details" || fail "app is not signed with the hardened runtime"
    grep -q '^Timestamp=' <<<"$details" || fail "app signature has no secure timestamp"
    grep -q "^TeamIdentifier=$TEAM_ID\$" <<<"$details" || fail "app is signed by another team"
    entitlements="$(codesign --display --entitlements - --xml "$app" 2>/dev/null)"
    grep -q 'com.apple.security.get-task-allow' <<<"$entitlements" && fail "app has get-task-allow (debug) entitlement"
    grep -q 'com.apple.security.device.camera' <<<"$entitlements" || fail "app lacks the camera entitlement"
    grep -q 'com.apple.security.automation.apple-events' <<<"$entitlements" || fail "app lacks the Apple Events entitlement"
fi

stage="$work/dmg"
mkdir -p "$stage"
ditto "$app" "$stage/Unreality.app"
ln -s /Applications "$stage/Applications"
dmg="$out/Unreality-$version.dmg"
hdiutil create -volname "Unreality $version" -srcfolder "$stage" -fs HFS+ -format UDZO -ov "$dmg"

if [[ "$signing" == developer-id ]]; then
    codesign --sign "$identity" --timestamp --keychain "$KEYCHAIN" "$dmg"
    result="$work/notary.json"
    xcrun notarytool submit "$dmg" --key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" \
        --issuer "$NOTARY_ISSUER_ID" --wait --timeout 45m --output-format json > "$result" || true
    status="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("status", ""))' "$result" 2>/dev/null || true)"
    if [[ "$status" != "Accepted" ]]; then
        id="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("id", ""))' "$result" 2>/dev/null || true)"
        if [[ -n "$id" ]]; then
            xcrun notarytool log "$id" --key "$NOTARY_KEY_PATH" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID" || true
        fi
        fail "notarisation status '$status'"
    fi
    xcrun stapler staple "$dmg"
    xcrun stapler validate "$dmg"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"
fi

(cd "$out" && shasum -a 256 "Unreality-$version.dmg" > "Unreality-$version.dmg.sha256")
cat "$out/Unreality-$version.dmg.sha256"
