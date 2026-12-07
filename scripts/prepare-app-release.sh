#!/usr/bin/env bash
# Builds and publishes the signed macOS app on an ephemeral GitHub runner.
# Called by .github/workflows/macos-release.yml, with credentials in Actions secrets.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
work="$RUNNER_TEMP/agent-bridge-release"
keychain="${RELEASE_KEYCHAIN:-$RUNNER_TEMP/release-signing.keychain-db}"
key="${RELEASE_SPARKLE_KEY:-$RUNNER_TEMP/release-sparkle-key}"
version="$(node -p "require('./mcp-server/package.json').version")"
archive="Agent-Bridge-v$version-macos-arm64.zip"
case "${1:-}" in
  tools)
    mkdir -p "$work/sparkle"
    curl -fL --retry 3 -o "$work/sparkle.tar.xz" https://github.com/sparkle-project/Sparkle/releases/download/2.10.1/Sparkle-2.10.1.tar.xz
    tar -xJf "$work/sparkle.tar.xz" -C "$work/sparkle"
    printf 'SPARKLE_TOOLS=%s\n' "$work/sparkle/bin" >> "$GITHUB_ENV"
    ;;
  package)
    mkdir -p "$work/sparkle" "$work/app" "$work/archives"
    AGENT_BRIDGE_SPARKLE_DIR="$work/sparkle" bash scripts/build-menu-bar.sh "$work/app"
    app="$work/app/Agent Bridge.app"
    bash scripts/package-macos-runtime.sh "$app"
    node scripts/check-macos-package.mjs "$app"
    identity="$(security find-identity -v -p codesigning "$keychain" | sed -n 's/.*"\(Developer ID Application:.*\)"/\1/p' | head -1)"
    test -n "$identity"
    bash scripts/sign-macos-app.sh "$app" "$identity"
    ditto -c -k --keepParent "$app" "$work/submission.zip"
    xcrun notarytool submit "$work/submission.zip" --keychain-profile "$NOTARY_PROFILE" --keychain "$keychain" --wait
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    ditto -c -k --keepParent "$app" "$work/archives/$archive"
    "$work/sparkle/bin/generate_appcast" --ed-key-file "$key" --download-url-prefix "https://github.com/$GITHUB_REPOSITORY/releases/download/v$version/" "$work/archives"
    ;;
  publish)
    tag="v$version"
    if gh release view "$tag" >/dev/null 2>&1; then
      echo "Release $tag already exists; refusing to replace its signed bytes."
      exit 1
    fi
    gh release create "$tag" "$work/archives/$archive" --target "$GITHUB_SHA" --title "Agent Bridge $version" --generate-notes --latest
    feed="$RUNNER_TEMP/agent-bridge-feed"
    gh auth setup-git
    if git ls-remote --exit-code --heads "https://github.com/$GITHUB_REPOSITORY.git" gh-pages >/dev/null; then
      git clone --depth 1 --branch gh-pages "https://github.com/$GITHUB_REPOSITORY.git" "$feed"
    else
      mkdir -p "$feed"
      git -C "$feed" init
      git -C "$feed" checkout --orphan gh-pages
      git -C "$feed" remote add origin "https://github.com/$GITHUB_REPOSITORY.git"
    fi
    cp "$work/archives/appcast.xml" "$feed/appcast.xml"
    git -C "$feed" config user.name github-actions
    git -C "$feed" config user.email github-actions@users.noreply.github.com
    git -C "$feed" add appcast.xml
    git -C "$feed" commit -m "Publish Agent Bridge $version update feed"
    git -C "$feed" push origin gh-pages
    ;;
  *) echo 'Usage: prepare-app-release.sh tools|package|publish' >&2; exit 2 ;;
esac
