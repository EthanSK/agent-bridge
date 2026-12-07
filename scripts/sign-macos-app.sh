#!/usr/bin/env bash
# Sign the packaged app, bundled Node and Sparkle for local use and hosted releases. — GPT-6.1 Sol
# Called by prepare-app-release.sh after package-macos-runtime.sh.
set -euo pipefail
app="${1:?Pass Agent Bridge.app}"
identity="${2:?Pass the Developer ID Application identity}"
entitlements="$(mktemp -t agent-bridge-node-entitlements)"
trap 'rm -f "$entitlements"' EXIT
cat > "$entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.cs.allow-jit</key><true/></dict></plist>
PLIST
codesign --force --options runtime --timestamp --sign "$identity" --entitlements "$entitlements" "$app/Contents/Resources/runtime/bin/node"
framework="$app/Contents/Frameworks/Sparkle.framework/Versions/B"
for executable in "$framework"/XPCServices/*.xpc "$framework/Autoupdate" "$framework/Updater.app" "$app/Contents/Frameworks/Sparkle.framework"; do
  codesign --force --options runtime --timestamp --sign "$identity" "$executable"
done
codesign --force --options runtime --timestamp --sign "$identity" "$app"
codesign --verify --deep --strict "$app"
