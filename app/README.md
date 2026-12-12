# PeerShare Flutter shell

This package is the UI for PeerShare. All protocol logic lives in
[`../packages/peershare_core`](../packages/peershare_core); this app only wires
lifecycle, navigation and view state to that core.

## Run

```bash
flutter pub get
flutter run -d windows   # or macos / linux / android / ios
```

## Structure

```
lib/main.dart                 app shell, theme, AppScope
lib/app_controller.dart       ChangeNotifier over PeerShare + streams
lib/screens/home_screen.dart  identity card, contacts, nearby, transfers
lib/screens/chat_screen.dart  messages, composer, attachments, verification
lib/screens/settings_screen.dart  alias, downloads, discovery, security
lib/screens/scanner_screen.dart   QR pairing camera
lib/widgets/pairing_dialogs.dart  code/QR, OTP, SAS, manual add
lib/util/format.dart          byte/time formatting
```

## Tests

```bash
flutter analyze
flutter test
```

See the repository root `README.md` and `docs/` for the protocol, security model
and platform requirements.
