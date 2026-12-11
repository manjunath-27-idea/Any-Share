import 'identity.dart';

/// OTP lifecycle, failed-attempt tracking and lockout.
///
/// The OTP is displayed only on the receiving device and is verified inside
/// TLS; it is never sent in the clear. Three wrong attempts lock pairing with
/// exponential backoff so a LAN attacker cannot brute-force six digits.
class PairingService {
  PairingService({Duration lifetime = const Duration(seconds: 60)})
      : _lifetime = lifetime {
    _code = OtpCode.generate(lifetime: lifetime);
  }

  final Duration _lifetime;
  late OtpCode _code;
  int _failures = 0;
  int _lockUntil = 0;
  int _lockSeconds = 30;
  int _lastAttemptAt = 0;
  int _minAttemptGapMs = 0;

  OtpCode get code => _code;
  bool get isLocked => DateTime.now().millisecondsSinceEpoch < _lockUntil;
  int get lockSecondsRemaining {
    final remaining = _lockUntil - DateTime.now().millisecondsSinceEpoch;
    return remaining <= 0 ? 0 : (remaining / 1000).ceil();
  }

  int get failures => _failures;

  OtpCode refresh() {
    _code = OtpCode.generate(lifetime: _lifetime);
    return _code;
  }

  /// Returns null when accepted, otherwise a machine-readable error code.
  String? verify(String candidate) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (isLocked) return 'locked';
    if (now - _lastAttemptAt < _minAttemptGapMs) return 'throttled';
    _lastAttemptAt = now;
    if (_code.isExpired) {
      _registerFailure();
      return 'expired';
    }
    if (!_code.matches(candidate)) {
      _registerFailure();
      return 'invalid_otp';
    }
    _failures = 0;
    _lockUntil = 0;
    _lockSeconds = 30;
    _minAttemptGapMs = 0;
    _code = OtpCode.generate(lifetime: _lifetime);
    return null;
  }

  void _registerFailure() {
    _failures++;
    if (_failures >= 3) {
      _lockUntil = DateTime.now().millisecondsSinceEpoch + _lockSeconds * 1000;
      _lockSeconds = (_lockSeconds * 2).clamp(30, 900);
      _minAttemptGapMs = 1500;
      _code = OtpCode.generate(lifetime: _lifetime);
      _failures = 0;
    }
  }
}
