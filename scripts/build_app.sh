#!/bin/bash
# Builds a release .app bundle at dist/微信表情.app
# Usage: scripts/build_app.sh [--debug] [--no-sign] [--identity "Name"]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

CONFIG="release"
SIGN_IDENTITY="${WECHAT_STICKERS_SIGN_IDENTITY:-}"
DO_SIGN=1

while [ $# -gt 0 ]; do
  case "$1" in
    --debug) CONFIG="debug"; shift ;;
    --no-sign) DO_SIGN=0; shift ;;
    --identity) SIGN_IDENTITY="$2"; shift 2 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG"

BIN=".build/$CONFIG/WeChatStickers"
[ -x "$BIN" ] || { echo "Binary not found: $BIN" >&2; exit 1; }

APP="$ROOT/dist/微信表情.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN" "$APP/Contents/MacOS/WeChatStickers"
chmod +x "$APP/Contents/MacOS/WeChatStickers"

# App icon (optional; script failure does not break the build).
if [ -f "$ROOT/scripts/make_icon.swift" ]; then
  ICON_OUT="$ROOT/.build/icon"
  rm -rf "$ICON_OUT"
  mkdir -p "$ICON_OUT"
  if swift "$ROOT/scripts/make_icon.swift" "$ICON_OUT" >/dev/null 2>&1; then
    if iconutil -c icns "$ICON_OUT/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns" 2>/dev/null; then
      echo "==> icon generated"
    fi
  fi
  rm -rf "$ICON_OUT"
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>微信表情</string>
    <key>CFBundleExecutable</key>
    <string>WeChatStickers</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.caffrey.WeChatStickers</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>微信表情</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
PLIST

# Normalize bundle permissions (respect umask 077 environments).
find "$APP" -type d -exec chmod 755 {} +
find "$APP" -type f -exec chmod 644 {} +
chmod 755 "$APP/Contents/MacOS/WeChatStickers"

if [ "$DO_SIGN" = "1" ]; then
  # No identity given: pick the first Apple Development certificate available
  # in this machine's keychain (stable designated requirement keeps TCC
  # permissions across rebuilds). Override with --identity or
  # WECHAT_STICKERS_SIGN_IDENTITY.
  if [ -z "$SIGN_IDENTITY" ]; then
    SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development:.*\)"/\1/p' | head -1)"
  fi
  if [ -n "$SIGN_IDENTITY" ] && security find-identity -v -p codesigning 2>/dev/null | grep -Fq "$SIGN_IDENTITY"; then
    echo "==> codesign with: $SIGN_IDENTITY"
    codesign --force --sign "$SIGN_IDENTITY" "$APP"
  else
    echo "==> no Apple Development identity found, falling back to ad-hoc signing (TCC permission will reset on rebuild)"
    codesign --force --sign - "$APP"
  fi
  codesign --verify --deep --strict "$APP"
else
  echo "==> skipping codesign"
fi

echo "==> built: $APP"
echo "    open \"$APP\""
