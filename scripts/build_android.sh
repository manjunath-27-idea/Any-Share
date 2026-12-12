#!/usr/bin/env bash
# Build the Android APK (default) or AAB (pass "aab"). Requires JDK 17 + SDK.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
app="$root/app"
dist="$root/dist/android"
mode="${1:-apk}"

command -v flutter >/dev/null 2>&1 || { echo "flutter is not on PATH" >&2; exit 1; }

cd "$app"
flutter pub get
flutter analyze

if [[ "$mode" == "aab" ]]; then
  flutter build appbundle --release
  artifact="$(find build/app/outputs/bundle -name '*.aab' | head -n1)"
else
  flutter build apk --release
  artifact="$(find build/app/outputs/flutter-apk -name 'app-release.apk' | head -n1)"
fi

[[ -n "${artifact:-}" && -f "$artifact" ]] || { echo "Android artifact not found" >&2; exit 1; }

mkdir -p "$dist"
cp -f "$artifact" "$dist/"
echo
echo "Android artifact: $dist/$(basename "$artifact")"
if [[ "$mode" != "aab" ]]; then
  echo "Install with: adb install -r \"$dist/$(basename "$artifact")\""
fi
echo "Grant nearby-devices + notifications; keep the app open during transfers."
