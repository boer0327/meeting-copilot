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

# Sign with a stable identity when there is one (and not revoked), so macOS remembers permissions across rebuilds.
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
if [[ -n "$IDENTITY" && "$IDENTITY" != "-" ]] && codesign --force --sign "$IDENTITY" --timestamp=none "$APP" 2>/dev/null; then
  ASSESS=$(spctl --assess -vvv "$APP" 2>&1 || true)
  if [[ "$ASSESS" == *CSSMERR_TP_CERT_REVOKED* ]]; then
    echo "Warning: \"$IDENTITY\" is revoked (CSSMERR_TP_CERT_REVOKED) — falling back to ad-hoc signing so macOS won't block the app."
    codesign --force --sign - --timestamp=none "$APP"
    echo "Built $APP (ad-hoc signed)"
  else
    echo "Built $APP (signed with $IDENTITY)"
  fi
else
  # E.g. the Keychain is locked or asks for access: fall back to ad-hoc (macOS may re-ask for permissions).
  codesign --force --sign - --timestamp=none "$APP"
  echo "Built $APP (ad-hoc signed${IDENTITY:+; signing with \"$IDENTITY\" failed — unlock your Keychain and rebuild to keep permissions})"
fi

if [[ "${1:-}" == "--run" ]]; then
  open "$APP"
fi
