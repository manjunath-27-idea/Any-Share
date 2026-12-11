#!/usr/bin/env bash
# Verify the core and the Flutter shell: analyze + tests.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

cd "$root/packages/peershare_core"
dart pub get
dart analyze
dart test

cd "$root/app"
flutter pub get
flutter analyze
flutter test

echo
echo "All analyzers and tests passed."
