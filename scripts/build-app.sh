#!/bin/bash
# Builds build/Cider.app (Release, arm64) with the Windows runtime inside, signed ad hoc.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Cider.app"
VERSION="$(cat "$ROOT/VERSION")"
BUILD="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)"

log() { printf '\033[1;35m==>\033[0m %s\n' "$*"; }

[ -x "$ROOT/build/runtime/wine/bin/wine" ] || "$ROOT/scripts/build-runtime.sh"
[ -f "$ROOT/App/Resources/AppIcon.icns" ] || "$ROOT/scripts/make-icon.sh"

log "Compiling Cider (release, arm64)"
swift build -c release --arch arm64 --package-path "$ROOT/App" 2>&1 | grep -vE "^\[[0-9]+/[0-9]+\]" || true
BIN="$(swift build -c release --arch arm64 --package-path "$ROOT/App" --show-bin-path)/Cider"
[ -x "$BIN" ] || { echo "build failed" >&2; exit 1; }

log "Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# SwiftPM records the deployment target as the SDK version, which makes macOS treat the app
# as "built for macOS 14" and disables Liquid Glass. Record the real SDK.
vtool -set-build-version macos 14.0 "$(xcrun --show-sdk-version)" -replace -output "$APP/Contents/MacOS/Cider" "$BIN"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" "$ROOT/App/Resources/Info.plist" > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
cp "$ROOT/App/Resources/AppIcon.icns" "$APP/Contents/Resources/"
cp -R "$ROOT/App/Resources/es.lproj" "$ROOT/App/Resources/en.lproj" "$APP/Contents/Resources/"
cp -cR "$ROOT/build/runtime" "$APP/Contents/Resources/runtime"
# Notices and the source of our own Windows helper
cp "$ROOT"/licenses/*.md "$APP/Contents/Resources/runtime/licenses/"
cp "$ROOT/runtime-src/steamwebhelper/webhelper_wrapper.c" "$ROOT/runtime-src/padtest/padtest.c" "$APP/Contents/Resources/runtime/licenses/"
cp "$ROOT"/patches/dxmt/*.patch "$ROOT"/patches/wine/*.patch "$APP/Contents/Resources/runtime/licenses/"

# Epic Games and GOG tools (the ones Heroic uses), GPL-3.0, unmodified upstream releases.
TOOLS="$ROOT/third_party/tools"; mkdir -p "$TOOLS" "$APP/Contents/Resources/tools"
fetch_tool() { # name url sha
  if [ ! -f "$TOOLS/$1" ] || [ "$(shasum -a 256 "$TOOLS/$1" | cut -d' ' -f1)" != "$3" ]; then
    log "Downloading $1"; curl -fL --retry 3 -o "$TOOLS/$1" "$2"
  fi
  [ "$(shasum -a 256 "$TOOLS/$1" | cut -d' ' -f1)" = "$3" ] || { echo "checksum mismatch: $1" >&2; exit 1; }
  cp "$TOOLS/$1" "$APP/Contents/Resources/tools/$1"; chmod +x "$APP/Contents/Resources/tools/$1"
}
fetch_tool legendary https://github.com/derrod/legendary/releases/download/0.21.1/legendary_macOS_arm64 \
  d87978321dba9cb731fab40c72f0a30bed55baca8b5341ab21024c5733cd837e
fetch_tool gogdl https://github.com/Heroic-Games-Launcher/heroic-gogdl/releases/download/v1.4.1/gogdl_macos_arm64 \
  5ddf2ae5382c8366ff97a48f7472bc3f60fe9cfb05cc9884282ca0e9bcfdd32f
cp "$ROOT/licenses/GPL-3.0.txt" "$APP/Contents/Resources/tools/LICENSE-GPL-3.0.txt"
cat > "$APP/Contents/Resources/tools/README.md" <<MD
legendary 0.21.1 (https://github.com/derrod/legendary) and gogdl 1.4.1
(https://github.com/Heroic-Games-Launcher/heroic-gogdl): unmodified upstream macOS arm64 releases,
GPL-3.0 (LICENSE-GPL-3.0.txt). Source code is available at those addresses.
MD

log "Signing (ad hoc)"
codesign --force --deep --sign - "$APP/Contents/Resources/runtime/wine/lib/GStreamer.framework" 2>/dev/null || true
codesign --force --deep --sign - --timestamp=none "$APP"
codesign --verify --deep --strict "$APP" && log "Signature OK"
du -sh "$APP"
