#!/usr/bin/env bash
# Packages the Theos-built .app into Hypostasis.ipa and Hypostasis.tipa (TrollStore Lite).
set -euo pipefail

APP_DIR="$1"
OUT_DIR="$2"
IPA_ENT="$3"
TIPA_ENT="$4"
REPO_ROOT="$5"

if [ ! -d "$APP_DIR" ]; then
    echo "error: built app bundle not found at $APP_DIR" >&2
    exit 1
fi

mkdir -p "$OUT_DIR"

COMMIT="$(git -C "$REPO_ROOT" rev-parse --short=12 HEAD 2>/dev/null || echo unknown)"
BUILD_DATE="$(date -u +%Y-%m-%dT%H:%M:%SZ)"

# Refuse to ship Apple firmware or boot ROMs in the repository / bundle.
rm -f "$APP_DIR/AVPBooter.vmapple2.bin"
if find "$APP_DIR" \( -iname 'AVPBooter*' -o -iname 'AVPSEPBooter*' -o -iname '*.ipsw' \) | grep -q .; then
    echo "error: Apple firmware / boot ROM found inside app bundle; refusing to package." >&2
    exit 1
fi

inject_meta() {
    local plist="$1/Info.plist"
    if command -v plutil >/dev/null 2>&1; then
        plutil -replace HypostasisBuildCommit -string "$COMMIT" "$plist" 2>/dev/null || plutil -insert HypostasisBuildCommit -string "$COMMIT" "$plist"
        plutil -replace HypostasisBuildDate -string "$BUILD_DATE" "$plist" 2>/dev/null || plutil -insert HypostasisBuildDate -string "$BUILD_DATE" "$plist"
    elif command -v python3 >/dev/null 2>&1; then
        python3 - "$plist" "$COMMIT" "$BUILD_DATE" <<'PY'
import plistlib, sys
p, c, d = sys.argv[1], sys.argv[2], sys.argv[3]
with open(p, "rb") as f:
    data = plistlib.load(f)
data["HypostasisBuildCommit"] = c
data["HypostasisBuildDate"] = d
with open(p, "wb") as f:
    plistlib.dump(data, f)
PY
    fi
}

sign_bundle() {
    local bundle="$1"
    local ent="$2"
    if command -v ldid >/dev/null 2>&1; then
        ldid "-S$ent" "$bundle/Hypostasis"
    elif command -v codesign >/dev/null 2>&1; then
        codesign --force --sign - --timestamp=none --entitlements "$ent" "$bundle"
    else
        echo "error: neither ldid nor codesign found" >&2
        exit 1
    fi
}

build_pkg() {
    local ent="$1"
    local out_file="$2"
    local stage
    stage="$(mktemp -d)"
    trap 'rm -rf "$stage"' RETURN
    mkdir -p "$stage/Payload"
    cp -R "$APP_DIR" "$stage/Payload/Hypostasis.app"
    inject_meta "$stage/Payload/Hypostasis.app"
    sign_bundle "$stage/Payload/Hypostasis.app" "$ent"
    (cd "$stage" && zip -qry "$out_file.tmp" Payload)
    mv -f "$out_file.tmp" "$out_file"
    echo "==> packaged $out_file"
}

build_pkg "$IPA_ENT" "$OUT_DIR/Hypostasis.ipa"
build_pkg "$TIPA_ENT" "$OUT_DIR/Hypostasis.tipa"
