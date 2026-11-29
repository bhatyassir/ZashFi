import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../util/json.dart';

/// The server presented a certificate that does not match the pinned fingerprint.
///
/// This is a HARD STOP: the connection is aborted and never accepted silently,
/// alerting the user to a possible impersonation or a router reset.
class CertificateChangedException implements Exception {
  CertificateChangedException(this.host, this.expectedFingerprint, this.actualFingerprint);
  final String host;
  final String expectedFingerprint;
  final String actualFingerprint;
  @override
  String toString() =>
      "Certificate fingerprint mismatch for '$host'! Expected: $expectedFingerprint, Got: $actualFingerprint. Hard stop to prevent impersonation or MITM.";
}

/// The server presented a certificate that the owner has not approved yet. The
/// connection is refused; the UI reads [presentedFingerprint] and asks the owner.
class UntrustedCertificateException implements Exception {
  UntrustedCertificateException(this.host, this.presentedFingerprint);
  final String host;
  final String presentedFingerprint;
  @override
  String toString() =>
      "No pinned certificate for '$host'. Server presented fingerprint: $presentedFingerprint. User approval required before connecting.";
}

/// Trust-on-first-use certificate pinning for self-signed router certificates.
class TrustStore {
  /// "host:port" or "host" -> upper-case SHA-256 fingerprint ("XX:XX:...").
  final Map<String, String> _pins = {};
  final Map<String, String> _observed = {};

  void pin(String hostOrKey, String fingerprint) {
    _pins[normalizeKey(hostOrKey)] = fingerprint.trim().toUpperCase();
  }

  String? getPinned(String hostOrKey) => _pins[normalizeKey(hostOrKey)];

  String? getObserved(String hostOrKey) {
    final key = normalizeKey(hostOrKey);
    return _observed[key] ?? _observed[key.substringBefore(':')];
  }

  void clearPin(String hostOrKey) => _pins.remove(normalizeKey(hostOrKey));

  bool get isEmpty => _pins.isEmpty;

  static String normalizeKey(String key) =>
      key.trim().toLowerCase().removePrefix('https://').removePrefix('http://').substringBefore('/');

  /// Checks the server's leaf certificate. [hostHint] is "host:port".
  /// Throws [CertificateChangedException] or [UntrustedCertificateException].
  void validate(Uint8List leafDer, String? hostHint) {
    final actualFp = fingerprintOf(leafDer);
    if (hostHint != null) _observed[normalizeKey(hostHint)] = actualFp;

    if (hostHint != null) {
      final normalized = normalizeKey(hostHint);
      final hostOnly = _hostOnly(normalized);
      final expected = _pins[normalized] ?? _pins[hostOnly];
      if (expected != null) {
        if (actualFp.toUpperCase() != expected.toUpperCase()) {
          throw CertificateChangedException(hostHint, expected, actualFp);
        }
        return;
      }
    }

    if (_pins.isNotEmpty) {
      if (_pins.values.any((p) => p.toUpperCase() == actualFp.toUpperCase())) return;
      String expected = _pins.values.first;
      if (hostHint != null) {
        final normalized = normalizeKey(hostHint);
        expected = _pins[normalized] ?? _pins[_hostOnly(normalized)] ?? _pins.values.first;
      }
      throw CertificateChangedException(hostHint ?? 'router', expected, actualFp);
    }

    throw UntrustedCertificateException(hostHint ?? 'unknown', actualFp);
  }

  static String _hostOnly(String normalized) {
    // "[fd00::1]:443" -> "[fd00::1]"; "192.168.1.1:443" -> "192.168.1.1"
    if (normalized.startsWith('[')) return normalized.substringBefore(']') + ']';
    return normalized.count(':') == 1 ? normalized.substringBefore(':') : normalized;
  }

  /// SHA-256 of DER bytes, upper-case colon-separated ("AB:CD:...").
  static String fingerprintOf(List<int> der) =>
      sha256.convert(der).bytes.map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase()).join(':');
}
