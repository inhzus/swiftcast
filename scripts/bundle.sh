#!/usr/bin/env bash
# Builds a native arm64 release binary and wraps it in an app.
#
#   FLAVOR         dev (default): "build/SwiftCast Dev.app", ID io.zunish.swiftcast.dev, so it
#                  keeps its own settings, data and permission grants apart from the installed
#                  app; release: build/SwiftCast.app, ID io.zunish.swiftcast
#   VERSION        CFBundleShortVersionString (default: the one in Resources/Info.plist)
#   SIGN_IDENTITY  codesign identity: a name like "Developer ID Application: …" or a SHA-1
#                  hash. SIGN_KEYCHAIN selects the temporary release keychain. For dev, the
#                  "SwiftCast Development" certificate from scripts/make-dev-cert.sh if it's in
#                  the keychain; otherwise ad-hoc
set -euo pipefail

cd "$(dirname "$0")/.."

if [[ "$(uname -m)" != arm64 ]]; then
    echo "SwiftCast requires an Apple silicon Mac running a native arm64 shell." >&2
    exit 1
fi

scripts/make-emoji-data.sh
scripts/build-flint.sh >/dev/null  # the calculator's math libraries, linked statically

# Use SwiftPM's native build path. Swift 6.3.3's universal build loses macro targets.
swift build -c release
BIN_DIR="$(swift build -c release --show-bin-path)"
ARCHS="$(lipo -archs "$BIN_DIR/SwiftCast")"
if [[ "$ARCHS" != arm64 ]]; then
    echo "Expected an arm64-only SwiftCast executable, got $ARCHS" >&2
    exit 1
fi

FLAVOR="${FLAVOR:-dev}"
case "$FLAVOR" in
    dev) APP="build/SwiftCast Dev.app" ;;
    release) APP="build/SwiftCast.app" ;;
    *) echo "FLAVOR must be dev or release, not $FLAVOR" >&2; exit 1 ;;
esac
PLIST="$APP/Contents/Info.plist"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/SwiftCast" "$APP/Contents/MacOS/SwiftCast"
cp Resources/Info.plist "$PLIST"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# Notices and licence texts for the libraries linked in (FLINT, MPFR and GMP are LGPL).
cp THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/"
cp -R licenses "$APP/Contents/Resources/licenses"
# Plugins' resource bundles (such as the Emoji plugin's names), which they look for here.
for bundle in "$BIN_DIR"/*.bundle; do
    cp -R "$bundle" "$APP/Contents/Resources/"
done

if [[ -n "${VERSION:-}" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
fi
if [[ "$FLAVOR" == dev ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier io.zunish.swiftcast.dev" "$PLIST"
    /usr/libexec/PlistBuddy -c "Set :CFBundleName SwiftCast Dev" "$PLIST"
    /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName SwiftCast Dev" "$PLIST"
fi
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$PLIST"

# A fixed certificate keeps the dev build's permission grants across rebuilds; an ad-hoc
# signature changes with every build. Listed without -v: a self-signed certificate isn't
# trusted, so it isn't "valid", but codesign signs with it fine.
if [[ -z "${SIGN_IDENTITY:-}" && "$FLAVOR" == dev ]]; then
    SIGN_IDENTITY="$(security find-identity -p codesigning 2>/dev/null \
        | awk '/"SwiftCast Development"/ {print $2; exit}')"
    if [[ -z "$SIGN_IDENTITY" ]]; then
        echo "warning: no \"SwiftCast Development\" certificate; signing ad-hoc, so permissions" \
            "reset on every build. Run scripts/make-dev-cert.sh once to keep them." >&2
    fi
fi

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    # Secure timestamps are for Developer ID (notarization needs them); a self-signed
    # identity, given by name or SHA-1, signs without one.
    TIMESTAMP=--timestamp=none
    if [[ "$SIGN_IDENTITY" == "Developer ID Application:"* ]]; then
        TIMESTAMP=--timestamp
    fi
    if [[ -n "${SIGN_KEYCHAIN:-}" ]]; then
        codesign --force --options runtime --timestamp --keychain "$SIGN_KEYCHAIN" --sign "$SIGN_IDENTITY" "$APP"
    else
        codesign --force --options runtime "$TIMESTAMP" --sign "$SIGN_IDENTITY" "$APP"
    fi
else
    codesign --force --sign - "$APP"
fi

echo "Built $APP ($(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST") ($BUILD_NUMBER))"
