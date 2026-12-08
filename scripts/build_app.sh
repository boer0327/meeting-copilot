#!/bin/zsh
# Builds Meeting Copilot and wraps it in a signed .app bundle (needed for the mic / system-audio permission prompts).
# Usage: scripts/build_app.sh [--run]
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --arch arm64

APP="build/Meeting Copilot.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
BIN="$(swift build -c release --arch arm64 --show-bin-path)/MeetingCopilot"
cp "$BIN" "$APP/Contents/MacOS/MeetingCopilot"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Stamp version/build into the bundle's Info.plist when provided (e.g. from a git tag in CI).
if [[ -n "${APP_VERSION:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${APP_VERSION#v}" "$APP/Contents/Info.plist"
fi
if [[ -n "${APP_BUILD:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${APP_BUILD}" "$APP/Contents/Info.plist"
fi

# Sign with a stable identity when there is one (and not revoked), so macOS remembers permissions across rebuilds.
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
SIGN_OK=0
if [[ -n "$IDENTITY" && "$IDENTITY" != "-" ]]; then
  if [[ "$IDENTITY" == *"Developer ID Application"* ]]; then
    codesign --force --sign "$IDENTITY" --options runtime --timestamp "$APP" 2>/dev/null && SIGN_OK=1 || true
  else
    codesign --force --sign "$IDENTITY" --timestamp=none "$APP" 2>/dev/null && SIGN_OK=1 || true
  fi
fi

if [[ "$SIGN_OK" -eq 1 ]]; then
  ASSESS=$(spctl --assess -vvv "$APP" 2>&1 || true)
  if [[ "$ASSESS" == *CSSMERR_TP_CERT_REVOKED* ]]; then
    echo "Warning: \"$IDENTITY\" is revoked (CSSMERR_TP_CERT_REVOKED) — falling back to ad-hoc signing so macOS won't block the app."
    codesign --force --sign - --timestamp=none "$APP"
    echo "Built $APP (ad-hoc signed)"
  else
    echo "Built $APP (signed with $IDENTITY)"
  fi
else
  # E.g. no identity in CI, Keychain is locked, or SIGN_IDENTITY=-: fall back to ad-hoc.
  codesign --force --sign - --timestamp=none "$APP"
  echo "Built $APP (ad-hoc signed${IDENTITY:+; signing with \"$IDENTITY\" skipped or failed})"
fi

if [[ "${1:-}" == "--run" ]]; then
  open "$APP"
fi
