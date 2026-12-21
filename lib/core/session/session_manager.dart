import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../../data/profile_repository.dart';
import '../net/address_guard.dart';
import '../net/guarded_http.dart';
import '../net/trust_store.dart';
import '../ubus/ubus_client.dart';
import 'secrets.dart';

/// Decides whether sign-in may try the router's next address (home first, then VPN).
/// Only "could not reach it" moves on. A certificate problem, a refused address or a wrong
/// password stops at once, so the password is never sent to a second address after those.
class RouteChooser {
  static bool tryNextAddress(Object e) {
    final chain = causeChain(e);
    if (chain.any((c) =>
        c is CertificateChangedException ||
        c is UntrustedCertificateException ||
        c is TlsException ||
        c is AddressNotAllowedException)) {
      return false;
    }
    return chain.any((c) => c is SocketException || c is TimeoutException);
  }
}

@immutable
class ProbeDiagnostic {
  const ProbeDiagnostic({this.exceptionClass, required this.socketConnected, this.detail});
  final String? exceptionClass;
  final bool socketConnected;
  final String? detail;
}

class ProbeException implements Exception, HasCause {
  ProbeException(this.diagnostic, {this.cause});
  final ProbeDiagnostic diagnostic;
  @override
  final Object? cause;
  String get message => diagnostic.detail ?? diagnostic.exceptionClass ?? 'Probe failed';
  @override
  String toString() => message;
}

sealed class SessionState {
  const SessionState();
}

class LoggedOut extends SessionState {
  const LoggedOut();
}

class LoggingIn extends SessionState {
  const LoggingIn();
}

class LoggedIn extends SessionState {
  LoggedIn({
    required this.profile,
    required this.token,
    required this.timeoutSeconds,
    int? loggedInAt,
    String? endpoint,
    this.viaVpn = false,
  })  : loggedInAt = loggedInAt ?? DateTime.now().millisecondsSinceEpoch,
        endpoint = endpoint ?? profile.address;
  final RouterProfile profile;
  final String token;
  final int timeoutSeconds;
  final int loggedInAt;

  /// The address this session talks to: the home address, or the VPN address.
  final String endpoint;
  final bool viaVpn;
}

class SessionError extends SessionState {
  const SessionError(this.error);
  final Object error;
}

enum ResumeResult { restored, rejected, unreachable, unavailable }

/// Sentinel "fingerprint" for a router reached over plain HTTP.
const httpNoPin = 'HTTP_NO_PIN';

/// Manages the active OpenWrt session.
class SessionManager {
  SessionManager(
    this._ubus,
    this._trust,
    this._http, {
    this.loginTimeoutSeconds,
    Future<void> Function(LoggedIn)? onSignedIn,
    Future<void> Function()? onSignedOut,
  })  : _onSignedIn = onSignedIn ?? ((_) async {}),
        _onSignedOut = onSignedOut ?? (() async {});

  final UbusClient _ubus;
  final TrustStore _trust;
  final GuardedHttp _http;

  /// Sign-ins last a week (rpcd login timeout); null keeps the router default.
  final int? loginTimeoutSeconds;
  final Future<void> Function(LoggedIn) _onSignedIn;
  final Future<void> Function() _onSignedOut;

  final ValueNotifier<SessionState> state = ValueNotifier(const LoggedOut());

  String? get currentActiveToken => switch (state.value) { LoggedIn(:final token) => token, _ => null };
  RouterProfile? get currentProfile => switch (state.value) { LoggedIn(:final profile) => profile, _ => null };

  /// Probes an unknown address for its TLS certificate fingerprint (or plain-HTTP reachability).
  /// The password is NEVER sent. Returns the SHA-256 fingerprint, or [httpNoPin].
  Future<String> probeCertificate(String address) async {
    final trimmed = address.trim();
    final normalized = (trimmed.startsWith('http://') || trimmed.startsWith('https://')) ? trimmed : 'https://$trimmed';
    final isHttp = normalized.startsWith('http://');
    final existing = _trust.getPinned(normalized);
    if (existing != null) return existing;

    var socketConnected = false;
    try {
      final r = await _http.withTimeouts(follow: false).get(Uri.parse(normalized));
      socketConnected = true;
      if (isHttp || !r.finalUrl.isScheme('https')) return httpNoPin;
      final observed = _trust.getObserved(normalized);
      if (observed != null) return observed;
      throw ProbeException(const ProbeDiagnostic(
          exceptionClass: 'StateError', socketConnected: true, detail: 'Connected over HTTPS but no peer certificate captured'));
    } on UntrustedCertificateException catch (e) {
      return e.presentedFingerprint;
    } on CertificateChangedException catch (e) {
      // Probing an unpinned address: the actual fingerprint is the server's certificate.
      return e.actualFingerprint;
    } on ProbeException {
      rethrow;
    } catch (e) {
      final tls = e is TlsException;
      throw ProbeException(
        ProbeDiagnostic(
          exceptionClass: e.runtimeType.toString(),
          socketConnected: socketConnected || tls,
          detail: e.toString(),
        ),
        cause: e,
      );
    }
  }

  /// Pins the approved certificate for each address and signs in, home address first.
  Future<UbusSession> login(RouterProfile profile, String password) async {
    state.value = const LoggingIn();
    final endpoints = profile.endpoints();
    for (var i = 0; i < endpoints.length; i++) {
      final e = endpoints[i];
      try {
        // Pin the certificate approved for this address before anything is sent to it.
        if (e.fingerprint != httpNoPin) _trust.pin(e.address, e.fingerprint);
        final session = await _ubus.login(e.address,
            username: 'root', password: password, timeoutSeconds: loginTimeoutSeconds);
        final loggedIn = LoggedIn(
          profile: profile,
          token: session.token,
          timeoutSeconds: session.timeoutSeconds,
          endpoint: e.address,
          viaVpn: e.viaVpn,
        );
        state.value = loggedIn;
        try {
          await _onSignedIn(loggedIn);
        } catch (_) {}
        return session;
      } catch (ex) {
        // Move to the VPN address only when the home address could not be reached at all.
        if (i < endpoints.length - 1 && RouteChooser.tryNextAddress(ex)) continue;
        state.value = SessionError(ex);
        rethrow;
      }
    }
    throw StateError('no address to sign in to');
  }

  Future<void> logout() async {
    final current = state.value;
    if (current is LoggedIn) {
      try {
        await _ubus.destroySession(current.endpoint, current.token);
      } catch (_) {}
    }
    state.value = const LoggedOut();
    try {
      await _onSignedOut();
    } catch (_) {}
  }

  /// Checks the kept token using the profile's approved addresses and pins.
  Future<ResumeResult> resume(RouterProfile profile, SavedSession saved) async {
    assert(profile.id == saved.profileId);
    final endpoints = profile.endpoints();
    final preferred = endpoints.where((e) => e.address == saved.endpoint && e.viaVpn == saved.viaVpn).firstOrNull;
    if (preferred == null) return ResumeResult.unavailable;
    final ordered = [preferred, ...endpoints.where((e) => e != preferred)];
    for (final endpoint in ordered) {
      try {
        if (endpoint.fingerprint != httpNoPin) _trust.pin(endpoint.address, endpoint.fingerprint);
        await _ubus.call(endpoint.address, saved.token, 'system', 'board');
      } on UbusAccessDenied {
        return ResumeResult.rejected;
      } catch (e) {
        if (RouteChooser.tryNextAddress(e)) continue;
        if (e is UbusNetworkError && e.cause is SocketException) return ResumeResult.unreachable;
        if (e is UbusHttpError && e.statusCode >= 500 && e.statusCode <= 599) return ResumeResult.unreachable;
        return ResumeResult.unavailable;
      }
      final session = LoggedIn(
        profile: profile,
        token: saved.token,
        timeoutSeconds: loginTimeoutSeconds ?? SavedSession.timeoutSeconds,
        endpoint: endpoint.address,
        viaVpn: endpoint.viaVpn,
      );
      try {
        await _onSignedIn(session);
      } catch (_) {
        // Resume still works in memory if the kept copy cannot be refreshed.
      }
      state.value = session;
      return ResumeResult.restored;
    }
    return ResumeResult.unreachable;
  }

  /// For demo mode and tests.
  void setState(SessionState s) => state.value = s;
}
