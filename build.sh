#!/bin/bash
# Builds MacMate.app into ./dist using only the Command Line Tools.
# ./build.sh            signs with the MacMate certificate when this Mac has it, ad hoc otherwise
# ./build.sh --release  stops when this Mac doesn't have the certificate
set -euo pipefail
cd "$(dirname "$0")"

# SHA-1 of the "MacMate Release Signing" certificate. macOS ties permissions such as Accessibility to it,
# so they survive updates. Changing it makes every user grant them again.
CERTIFICATE="1AA37327B2722C2D28120D8EB561DCC0C406995F"
IDENTITIES="$(security find-identity -p codesigning)"
if grep -q "$CERTIFICATE" <<< "$IDENTITIES"; then
    SIGN_AS="$CERTIFICATE"
elif [ "${1:-}" = "--release" ]; then
    echo "The MacMate Release Signing certificate is not in the keychain. See Releasing in CONTRIBUTING.md." >&2
    exit 1
else
    SIGN_AS="-"
fi

swift build -c release
APP="dist/MacMate.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/MacMate "$APP/Contents/MacOS/MacMate"
cp Packaging/Info.plist "$APP/Contents/Info.plist"

if [ ! -f Packaging/AppIcon.icns ]; then
    swift Packaging/make-icon.swift Packaging/AppIcon.iconset
    iconutil -c icns Packaging/AppIcon.iconset -o Packaging/AppIcon.icns
fi
cp Packaging/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

codesign --force --sign "$SIGN_AS" --identifier com.macmate.app "$APP"
if [ "$SIGN_AS" = "-" ]; then
    echo "Built $APP (signed ad hoc)"
else
    codesign --verify --strict -R="identifier \"com.macmate.app\" and certificate leaf = H\"$CERTIFICATE\"" "$APP"
    echo "Built $APP (signed with the MacMate certificate)"
fi
