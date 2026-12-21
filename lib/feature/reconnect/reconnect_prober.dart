import 'dart:async';

import '../../core/net/address_guard.dart';
import '../../core/net/guarded_http.dart';
import '../../core/net/trust_store.dart';
import '../../core/ubus/ubus_client.dart' show causeChain;

sealed class ReconnectState {
  const ReconnectState();
}

class ReconnectProbing extends ReconnectState {
  const ReconnectProbing(this.remainingSeconds, this.elapsedSeconds);
  final int remainingSeconds, elapsedSeconds;
}

class ReconnectedKept extends ReconnectState {
  const ReconnectedKept(this.newAddress);
  final String newAddress;
}

class ReconnectedRolledBack extends ReconnectState {
  const ReconnectedRolledBack(this.oldAddress);
  final String oldAddress;
}

class ReconnectCertificateChanged extends ReconnectState {
  const ReconnectCertificateChanged(this.presentedFingerprint);
  final String presentedFingerprint;
}

class ReconnectTimeoutUnreachable extends ReconnectState {
  const ReconnectTimeoutUnreachable();
}

sealed class _Outcome {
  const _Outcome();
}

class _Success extends _Outcome {
  const _Success();
}

class _CertChanged extends _Outcome {
  const _CertChanged(this.fp);
  final String fp;
}

class _Unreachable extends _Outcome {
  const _Unreachable();
}

/// After a change that moves the router (new address), looks for it at the new and the old
/// address until OpenWrt's 120 s rollback has surely run. A changed certificate is a hard stop.
class ReconnectProber {
  ReconnectProber({this.totalDurationSeconds = defaultDurationSeconds, this.probeInterval = defaultInterval, this.dns = systemAddressGuardDns});

  static const defaultDurationSeconds = 130; // Exceeds the 120 s OpenWrt rollback timer.
  static const defaultInterval = Duration(seconds: 2);

  final int totalDurationSeconds;
  final Duration probeInterval;
  final AddressGuardDns dns;

  Stream<ReconnectState> probe(String currentAddress, String? candidateAddress, String pinnedFingerprint) async* {
    String? validCandidate;
    if (candidateAddress != null) {
      final host = Uri.tryParse(candidateAddress)?.host;
      if (host != null && host.isNotEmpty && await AddressGuard.isAllowed(host, dns: dns)) validCandidate = candidateAddress;
    }
    final trust = TrustStore()..pin('router', pinnedFingerprint);
    final http = GuardedHttp(trust,
        dns: dns,
        connectTimeout: const Duration(milliseconds: 1500),
        readTimeout: const Duration(milliseconds: 1500),
        followRedirects: false);
    final watch = Stopwatch()..start();
    final totalMs = totalDurationSeconds * 1000;
    try {
      while (true) {
        final elapsedMs = watch.elapsedMilliseconds;
        final elapsed = elapsedMs ~/ 1000;
        final remaining = totalDurationSeconds - elapsed;
        yield ReconnectProbing(remaining < 0 ? 0 : remaining, elapsed);

        // 1. The new address first (were the changes kept?).
        if (validCandidate != null) {
          final r = await _probe(http, validCandidate);
          if (r is _Success) {
            yield ReconnectedKept(validCandidate);
            return;
          }
          if (r is _CertChanged) {
            yield ReconnectCertificateChanged(r.fp); // Hard stop: never auto-trust.
            return;
          }
        }
        // 2. The current address (were the changes rolled back?).
        final r = await _probe(http, currentAddress);
        if (r is _Success) {
          yield ReconnectedRolledBack(currentAddress);
          return;
        }
        if (r is _CertChanged) {
          yield ReconnectCertificateChanged(r.fp);
          return;
        }
        if (elapsedMs >= totalMs) {
          yield const ReconnectTimeoutUnreachable();
          return;
        }
        await Future<void>.delayed(probeInterval);
      }
    } finally {
      http.close();
    }
  }

  Future<_Outcome> _probe(GuardedHttp http, String address) async {
    final url = Uri.tryParse(address);
    if (url == null || url.host.isEmpty) return const _Unreachable();
    if (!await AddressGuard.isAllowed(url.host, dns: dns)) return const _Unreachable();
    try {
      // Any reply means the TLS certificate matched the pin.
      await http.get(url.replace(path: '/ubus', query: null));
      return const _Success();
    } catch (e) {
      final fp = extractCertificateMismatch(e);
      return fp != null ? _CertChanged(fp) : const _Unreachable();
    }
  }

  static String? extractCertificateMismatch(Object error) {
    for (final c in causeChain(error)) {
      if (c is CertificateChangedException) return c.actualFingerprint;
      if (c is UntrustedCertificateException) return c.presentedFingerprint;
      final msg = c.toString();
      if (msg.contains('Certificate fingerprint mismatch')) {
        final m = RegExp(r'Got:\s*([0-9A-Fa-f:]+)').firstMatch(msg);
        if (m != null) return m.group(1);
      }
    }
    return null;
  }
}
