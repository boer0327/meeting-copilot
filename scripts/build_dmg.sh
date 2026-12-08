#!/bin/zsh
# Packages Meeting Copilot.app into a compressed drag-to-Applications .dmg and .sha256 in dist/.
# Usage: scripts/build_dmg.sh [version]
set -euo pipefail
cd "$(dirname "$0")/.."

RAW_VERSION="${1:-${APP_VERSION:-}}"
if [[ -z "$RAW_VERSION" ]]; then
  RAW_VERSION="$(git describe --tags --exact-match 2>/dev/null || true)"
fi
if [[ -z "$RAW_VERSION" ]]; then
  RAW_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
fi
VERSION="${RAW_VERSION#v}"
BUILD_NUM="${APP_BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"

APP_VERSION="$VERSION" APP_BUILD="$BUILD_NUM" scripts/build_app.sh

mkdir -p dist
DMG_NAME="Meeting-Copilot-${VERSION}-arm64.dmg"
DMG_PATH="dist/${DMG_NAME}"
rm -f "$DMG_PATH" "${DMG_PATH}.sha256"

STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT

cp -R "build/Meeting Copilot.app" "$STAGING/Meeting Copilot.app"
ln -s /Applications "$STAGING/Applications"

hdiutil create \
  -volname "Meeting Copilot" \
  -srcfolder "$STAGING" \
  -ov \
  -format UDZO \
  "$DMG_PATH" >/dev/null

(cd dist && shasum -a 256 "$DMG_NAME" > "${DMG_NAME}.sha256")
echo "Created $DMG_PATH and ${DMG_PATH}.sha256"
