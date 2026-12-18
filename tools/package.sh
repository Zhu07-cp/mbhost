#!/usr/bin/env bash
# Package LiquidGlassHelper (液态玻璃助手) IPAs:
#   1. <名称>-<ver>.ipa             ad-hoc signed, for AltStore / SideStore / Impactor / Sideloadly / LiveContainer
#   2. <名称>-<ver>-TrollStore.tipa ad-hoc signed with application-identifier, for TrollStore / TrollStore Lite
#   3. <名称>-<ver>-signed.ipa      optional, copy of an Apple Development / Distribution signed .app
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
UNSIGNED_APP=${1:-build/Build/Products/Release-iphoneos/LiquidGlassHelper.app}
SIGNED_APP=${2:-}
OUT_DIR=${OUT_DIR:-$ROOT/dist}
ENTITLEMENTS="$ROOT/tools/entitlements-trollstore.plist"

[[ -d "$UNSIGNED_APP" ]] || { echo "unsigned app not found: $UNSIGNED_APP" >&2; exit 1; }
[[ -f "$UNSIGNED_APP/Info.plist" ]] || { echo "Info.plist missing in $UNSIGNED_APP" >&2; exit 1; }
APP_NAME=$(basename "$UNSIGNED_APP")
VERSION=$(plutil -extract CFBundleShortVersionString raw -o - "$UNSIGNED_APP/Info.plist")
DISPLAY_NAME=$(plutil -extract CFBundleDisplayName raw -o - "$UNSIGNED_APP/Info.plist")
OUT_BASE="$DISPLAY_NAME-$VERSION"
mkdir -p "$OUT_DIR"
OUT_DIR=$(cd "$OUT_DIR" && pwd)

TMP=$(mktemp -d "${TMPDIR:-/tmp}/liquidglasshelper-package.XXXXXX")
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

# 1) Standard sideload IPA
mkdir -p "$TMP/sideload/Payload"
cp -R "$UNSIGNED_APP" "$TMP/sideload/Payload/$APP_NAME"
codesign --force --sign - --timestamp=none "$TMP/sideload/Payload/$APP_NAME"
rm -f "$OUT_DIR/$OUT_BASE.ipa"
(cd "$TMP/sideload" && zip -qry "$OUT_DIR/$OUT_BASE.ipa" Payload)

# 2) TrollStore .tipa
mkdir -p "$TMP/troll/Payload"
cp -R "$UNSIGNED_APP" "$TMP/troll/Payload/$APP_NAME"
codesign --force --sign - --timestamp=none --entitlements "$ENTITLEMENTS" "$TMP/troll/Payload/$APP_NAME"
rm -f "$OUT_DIR/$OUT_BASE-TrollStore.tipa"
(cd "$TMP/troll" && zip -qry "$OUT_DIR/$OUT_BASE-TrollStore.tipa" Payload)

# 3) Optional pre-signed IPA (must already carry embedded.mobileprovision)
if [[ -n "$SIGNED_APP" && -d "$SIGNED_APP" ]]; then
    SIGNED_NAME=$(basename "$SIGNED_APP")
    [[ -f "$SIGNED_APP/embedded.mobileprovision" ]] || { echo "signed app has no embedded.mobileprovision: $SIGNED_APP" >&2; exit 1; }
    mkdir -p "$TMP/signed/Payload"
    cp -R "$SIGNED_APP" "$TMP/signed/Payload/$SIGNED_NAME"
    codesign --verify --deep --strict "$TMP/signed/Payload/$SIGNED_NAME"
    rm -f "$OUT_DIR/$OUT_BASE-signed.ipa"
    (cd "$TMP/signed" && zip -qry "$OUT_DIR/$OUT_BASE-signed.ipa" Payload)
fi

ls -lh "$OUT_DIR"/"$OUT_BASE"*
shasum -a 256 "$OUT_DIR"/"$OUT_BASE"*
