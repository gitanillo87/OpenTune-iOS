#!/usr/bin/env bash
# Builds an unsigned .ipa from this checkout.
#
# The result installs with Sideloadly, AltStore, SideStore or TrollStore, which
# re-sign it with your own Apple ID. It cannot be installed as-is: an iOS app
# needs a signature. To get a signed build instead, open the project in Xcode
# with your team selected and use Product -> Archive.
#
# Usage: scripts/build-unsigned-ipa.sh
set -euo pipefail

cd "$(dirname "$0")/.."

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "xcodebuild not found: this needs macOS with Xcode 15 or newer." >&2
  exit 1
fi
if ! command -v xcodegen >/dev/null 2>&1; then
  echo "xcodegen not found: brew install xcodegen" >&2
  exit 1
fi
if [ ! -f project.yml ]; then
  echo "project.yml not found: run this from the repository root." >&2
  exit 1
fi

xcodegen generate

# Archive without signing. CODE_SIGNING_ALLOWED=NO keeps the build from asking
# for a certificate or a provisioning profile.
xcodebuild \
  -project Mierdify.xcodeproj \
  -scheme Mierdify \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath build/Mierdify.xcarchive \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  DEVELOPMENT_TEAM="" \
  PROVISIONING_PROFILE_SPECIFIER="" \
  archive

app="build/Mierdify.xcarchive/Products/Applications/Mierdify.app"
if [ ! -d "$app" ]; then
  echo "The archive did not produce $app" >&2
  exit 1
fi

rm -rf build/Payload build/Mierdify-unsigned.ipa
mkdir -p build/Payload
cp -R "$app" build/Payload/
( cd build && zip -qry Mierdify-unsigned.ipa Payload )

echo
echo "IPA: $(pwd)/build/Mierdify-unsigned.ipa ($(du -h build/Mierdify-unsigned.ipa | cut -f1))"

