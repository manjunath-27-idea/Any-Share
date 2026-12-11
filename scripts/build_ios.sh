#!/usr/bin/env bash
# Build an unsigned iOS archive. Requires macOS + Xcode.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
app="$root/app"
dist="$root/dist/ios"

command -v flutter >/dev/null 2>&1 || { echo "flutter is not on PATH" >&2; exit 1; }
[[ "$(uname -s)" == "Darwin" ]] || { echo "iOS build requires macOS" >&2; exit 1; }

cd "$app"
flutter pub get
flutter analyze
flutter build ios --release --no-codesign

mkdir -p "$dist"
bundle="$app/build/ios/iphoneos/Runner.app"
[[ -d "$bundle" ]] || { echo "iOS app bundle not found" >&2; exit 1; }
rm -rf "$dist/Runner.app"
cp -R "$bundle" "$dist/Runner.app"

echo
echo "iOS app: $dist/Runner.app"
echo "Unsigned. Open app/ios/Runner.xcworkspace to set a team and archive for TestFlight."
