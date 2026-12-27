#!/bin/bash

set -euo pipefail

# usage: Scripts/release.sh /path/to/Strata.app 1.0 1
if [ "$#" -ne 3 ]; then
	echo "usage: $0 /path/to/Strata.app <short_version> <build_version>" >&2
	exit 1
fi

APP_PATH="$1"
SHORT_VERSION="$2"
BUILD_VERSION="$3"

PLIST="$APP_PATH/Contents/Info.plist"
TOOLS="$(cd "$(dirname "$0")/../Shared/Sparkle/bin" && pwd)"
ZIP_NAME="Strata_${SHORT_VERSION}.zip"

if [ "$(plutil -extract CFBundleIdentifier raw "$PLIST")" != "blog.micro.strata.desktop" ] ||
	[ "$(plutil -extract CFBundleShortVersionString raw "$PLIST")" != "$SHORT_VERSION" ] ||
	[ "$(plutil -extract CFBundleVersion raw "$PLIST")" != "$BUILD_VERSION" ]; then
	echo "Expected Strata $SHORT_VERSION ($BUILD_VERSION). Check the app and version numbers." >&2
	exit 1
fi

FEED=$(plutil -extract SUFeedURL raw "$PLIST")
MINIMUM_OS=$(plutil -extract LSMinimumSystemVersion raw "$PLIST")
PUBLIC_KEY=$(plutil -extract SUPublicEDKey raw "$PLIST")
SIGNING_KEY=$("$TOOLS/generate_keys" -p)
if [ "$PUBLIC_KEY" != "$SIGNING_KEY" ]; then
	echo "The Sparkle signing key in the Keychain does not match Strata’s public key." >&2
	exit 1
fi

echo "creating archive..."

ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_NAME"

echo "signing update..."

SIGNATURE=$("$TOOLS/sign_update" -p "$ZIP_NAME")

echo "calculating length..."

LENGTH=$(stat -f%z "$ZIP_NAME")

echo ""
echo "Upload this file:"
echo "$ZIP_NAME"
echo ""

echo "Add to the release item in $FEED"
echo ""

cat <<EOF
<enclosure url="${FEED%/*}/$ZIP_NAME"
           sparkle:shortVersionString="$SHORT_VERSION"
           sparkle:version="$BUILD_VERSION"
           sparkle:edSignature="$SIGNATURE"
           length="$LENGTH"
           type="application/octet-stream" />
<sparkle:minimumSystemVersion>$MINIMUM_OS</sparkle:minimumSystemVersion>
EOF
