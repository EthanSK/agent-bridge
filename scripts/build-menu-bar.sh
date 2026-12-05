#!/usr/bin/env bash
# Build the optional native Agent Bridge menu-bar app from this checkout.
# Usage: scripts/build-menu-bar.sh /path/to/output-directory
set -euo pipefail

if [ "$#" -ne 1 ] || [ "$(uname -s)" != Darwin ]; then
  printf 'Usage on macOS: %s /path/to/output-directory\n' "$0" >&2
  exit 2
fi

root="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$1"
output="$(cd "$1" && pwd)"
app_name="Agent Bridge.app"
if [ -e "$output/$app_name" ]; then
  printf '%s already exists. Choose an empty output directory.\n' "$output/$app_name" >&2
  exit 1
fi

stage="$(mktemp -d "$output/.agent-bridge-build.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
contents="$stage/$app_name/Contents"
resources="$contents/Resources"
mkdir -p "$contents/MacOS" "$resources"

cp "$root/menu-bar/Info.plist" "$contents/Info.plist"
minimum="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$contents/Info.plist")"
xcrun swiftc -swift-version 5 -O -target "$(uname -m)-apple-macos$minimum" \
  -framework AppKit -framework ServiceManagement \
  "$root"/menu-bar/Sources/*.swift -o "$contents/MacOS/AgentBridge"

iconset="$stage/AppIcon.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$root/menu-bar/artwork/AppIcon.png" \
    --out "$iconset/icon_${size}x${size}.png" >/dev/null
  doubled=$((size * 2))
  sips -z "$doubled" "$doubled" "$root/menu-bar/artwork/AppIcon.png" \
    --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$resources/AppIcon.icns"
cp "$root/menu-bar/artwork/MenuBarIcon.png" "$resources/MenuBarIcon.png"
# Keep probes compatible even if the user updates the CLI or receiver separately.
cp "$root/agent-bridge" "$resources/agent-bridge-status"
cp "$root/LICENSE" "$root/LICENSING.md" "$resources/"

plutil -lint "$contents/Info.plist" >/dev/null
codesign --sign "${AGENT_BRIDGE_APP_SIGN_IDENTITY:--}" "$stage/$app_name"
codesign --verify --strict "$stage/$app_name"
mv "$stage/$app_name" "$output/$app_name"
printf '%s\n' "$output/$app_name"
