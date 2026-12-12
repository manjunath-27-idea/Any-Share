#!/usr/bin/env bash
# Build the Linux release bundle. Requires GTK 3 dev headers, clang, cmake, ninja.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
app="$root/app"
dist="$root/dist/linux"
archive="$root/dist/Any-Share-linux-x64.tar.gz"

command -v flutter >/dev/null 2>&1 || { echo "flutter is not on PATH" >&2; exit 1; }

cd "$app"
flutter pub get
flutter analyze
flutter build linux --release

mkdir -p "$dist"
bundle="$app/build/linux/x64/release/bundle"
if [[ ! -d "$bundle" ]]; then
  bundle="$(find "$app/build/linux" -maxdepth 4 -type d -name bundle | head -n1)"
fi
[[ -d "$bundle" ]] || { echo "Linux bundle not found" >&2; exit 1; }

rm -rf "${dist:?}/"*
cp -R "$bundle/." "$dist/"
rm -f "$archive"
tar -C "$dist" -czf "$archive" .

echo
echo "Linux bundle: $dist"
echo "Archive:      $archive"
echo "Allow TCP 53317 and UDP 53318/5353 on the local subnet."
