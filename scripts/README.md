# Build and packaging scripts

Scripts are intentionally thin wrappers around `flutter build` so they are easy
to read and adjust. Every script:

1. checks that the required tool is on `PATH`,
2. runs `flutter pub get` and `flutter analyze`,
3. builds a release artifact into `dist/<platform>/`,
4. prints the artifact path.

Run from the repository root or from anywhere; each script resolves the repo
root itself.

| Script | Host | Output |
| --- | --- | --- |
| `build_windows.ps1` | Windows + Visual Studio C++ workload | `dist/windows/` (release bundle) + portable zip |
| `build_macos.sh` | macOS + Xcode | `dist/macos/PeerShare.app` + zip |
| `build_linux.sh` | Linux + GTK dev headers | `dist/linux/` bundle + tar.gz |
| `build_android.sh` | any OS + Android SDK/JDK 17 | `dist/android/app-release.apk` (or `.aab`) |
| `build_ios.sh` | macOS + Xcode | `dist/ios/Runner.app` (unsigned archive) |
| `verify.ps1` / `verify.sh` | any | analyze + tests for core and app |
| `acceptance.ps1` / `acceptance.sh` | any | CLI two-node smoke test on loopback |

## Notes

* **Windows desktop needs** the Visual Studio “Desktop development with C++”
  workload (MSVC, CMake, Windows 10/11 SDK). `flutter doctor -v` must show a
  green Visual Studio entry.
* **macOS** builds are unsigned by default. For distribution, set
  `DEVELOPMENT_TEAM`, use `codesign`, then `xcrun notarytool`.
* **Linux** needs `libgtk-3-dev clang cmake ninja-build pkg-config`.
* **Android** needs `JAVA_HOME` pointing at a JDK 17 (not the Android Studio
  JBR if it fails to execute).
* **iOS** requires a Mac; `--no-codesign` produces an unsigned app/archive.
* Nothing in these scripts uploads or signs with cloud credentials.

## Packaging (Phase 3)

The scripts stop at a runnable artifact. Store packaging (MSIX, notarised DMG,
AppImage, Play AAB, App Store archive) is Phase 3 work; see
`docs/PHASES.md`.
