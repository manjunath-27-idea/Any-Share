/// PeerShare core: a zero-cloud, LAN-only chat and file transfer engine.
///
/// Everything in this package is pure Dart and runs unchanged on Android,
/// iOS, Windows, macOS and Linux. The Flutter application in `app/` is a thin
/// shell over [PeerShare].
library peershare_core;

export 'src/commands.dart';
export 'src/discovery.dart';
export 'src/file_safety.dart';
export 'src/identity.dart';
export 'src/mdns.dart';
export 'src/models.dart';
export 'src/peer_share.dart';
export 'src/store.dart';
export 'src/transfer.dart';
export 'src/transport.dart';
export 'src/util.dart';
export 'src/x509.dart';
