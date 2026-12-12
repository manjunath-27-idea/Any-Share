#!/usr/bin/env bash
# Build the macOS release app. Requires macOS + Xcode command line tools.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
app="$root/app"
dist="$root/dist/macos"

command -v flutter >/dev/null 2>&1 || { echo "flutter is not on PATH" >&2; exit 1; }
[[ "$(uname -s)" == "Darwin" ]] || { echo "macOS build requires macOS" >&2; exit 1; }

cd "$app"
flutter pub get
flutter analyze
flutter build macos --release

mkdir -p "$dist"
app_bundle="$app/build/macos/Build/Products/Release/Any-Share.app"
if [[ ! -d "$app_bundle" ]]; then
  app_bundle="$(find "$app/build/macos" -maxdepth 4 -name '*.app' -type d | head -n1)"
fi
[[ -d "$app_bundle" ]] || { echo "macOS app bundle not found" >&2; exit 1; }

rm -rf "$dist/Any-Share.app"
cp -R "$app_bundle" "$dist/Any-Share.app"

zip_path="$root/dist/Any-Share-macos.zip"
rm -f "$zip_path"
ditto -c -k --sequesterRsrc --keepParent "$dist/Any-Share.app" "$zip_path"

echo
echo "macOS app: $dist/Any-Share.app"
echo "Zip:       $zip_path"
echo "Unsigned. For distribution set DEVELOPMENT_TEAM, codesign, then notarize."
