import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'address_guard.dart';
import 'trust_store.dart';

/// One HTTP reply, fully read.
class HttpResult {
  HttpResult(this.statusCode, this.reasonPhrase, this.headers, this.bodyBytes, this.finalUrl);
  final int statusCode;
  final String reasonPhrase;
  final Map<String, String> headers;
  final List<int> bodyBytes;
  final Uri finalUrl;

  String get body => utf8.decode(bodyBytes, allowMalformed: true);
  String? header(String name) => headers[name.toLowerCase()];
  bool get isSuccessful => statusCode >= 200 && statusCode < 300;
}

/// Builds the app's only HTTP client. Every connection:
/// 1. resolves the host and refuses it unless every address is private ([AddressGuard]);
/// 2. connects to the checked address (so a later DNS answer cannot redirect it);
/// 3. for HTTPS, checks the leaf certificate's SHA-256 against [TrustStore] before
///    a single byte of the request is sent (never trust-all, never system CAs);
/// 4. checks every redirect target the same way (each hop opens a new guarded connection).
class GuardedHttp {
  GuardedHttp(
    this.trustStore, {
    this.dns = systemAddressGuardDns,
    this.connectTimeout = const Duration(seconds: 10),
    this.readTimeout = const Duration(seconds: 30),
    this.followRedirects = true,
  });

  final TrustStore trustStore;
  final AddressGuardDns dns;
  final Duration connectTimeout;
  final Duration readTimeout;
  final bool followRedirects;

  HttpClient? _client;

  HttpClient get _http => _client ??= _build();

  HttpClient _build() {
    final c = HttpClient()
      ..connectionTimeout = connectTimeout
      ..idleTimeout = const Duration(seconds: 15)
      ..findProxy = ((_) => 'DIRECT')
      ..autoUncompress = true;
    c.connectionFactory = (Uri uri, String? proxyHost, int? proxyPort) async {
      final secure = uri.isScheme('https');
      final port = uri.hasPort ? uri.port : (secure ? 443 : 80);
      // Check the address first so a refusal fails this request's own future.
      final addresses = await AddressGuard.resolveAllowed(uri.host, dns: dns);
      final socket = _connect(uri.host, port, secure, addresses);
      // The HTTP client reports a failed connection through the request; this only keeps the
      // same error from also being reported as unhandled.
      socket.then((_) {}, onError: (_) {});
      return ConnectionTask.fromSocket(socket, () {});
    };
    return c;
  }

  static String hostHint(String host, int port) => '${host.contains(':') ? '[$host]' : host}:$port';

  static bool canFollowRedirect(Uri from, Uri to, {required bool hasBody, required Iterable<String> headerNames}) {
    if ((!to.isScheme('http') && !to.isScheme('https')) || to.host.isEmpty || to.userInfo.isNotEmpty) return false;
    if (from.origin == to.origin) return true;
    return !hasBody && !headerNames.any((name) => const {
      HttpHeaders.authorizationHeader,
      HttpHeaders.proxyAuthorizationHeader,
      HttpHeaders.cookieHeader,
    }.contains(name.toLowerCase()));
  }

  Future<Socket> _connect(String host, int port, bool secure, List<InternetAddress> addresses) async {
    Object? lastError;
    for (final address in addresses) {
      Socket raw;
      try {
        raw = await Socket.connect(address, port, timeout: connectTimeout);
      } catch (e) {
        lastError = e;
        continue;
      }
      if (!secure) return raw;
      final SecureSocket tls;
      try {
        tls = await SecureSocket.secure(
          raw,
          host: host,
          context: SecurityContext(withTrustedRoots: false),
          // Accept the handshake provisionally; the pinned fingerprint is checked below,
          // before the socket is handed to the HTTP client.
          onBadCertificate: (_) => true,
        ).timeout(connectTimeout);
      } catch (e) {
        raw.destroy();
        rethrow;
      }
      final leaf = tls.peerCertificate;
      if (leaf == null) {
        tls.destroy();
        throw const HandshakeException('Server presented no certificate');
      }
      try {
        trustStore.validate(leaf.der, hostHint(host, port));
      } catch (e) {
        tls.destroy();
        rethrow;
      }
      return tls;
    }
    if (lastError is SocketException) throw lastError;
    throw SocketException('Could not connect to $host:$port (${lastError ?? 'no address'})');
  }

  /// Sends one request and reads the whole reply.
  Future<HttpResult> send(
    String method,
    Uri url, {
    Map<String, String> headers = const {},
    List<int>? body,
    String? contentType,
    Duration? timeout,
  }) async {
    if ((!url.isScheme('http') && !url.isScheme('https')) || url.host.isEmpty || url.userInfo.isNotEmpty) {
      throw ArgumentError('Use an HTTP or HTTPS URL without embedded credentials.');
    }
    // Redirects are followed here, one guarded request per hop, so a refused hop fails this
    // call (dart:io's own redirect handling reports such errors outside the caller's future).
    var current = url;
    var currentMethod = method;
    var currentBody = body;
    for (var hop = 0;; hop++) {
      final req = await _http.openUrl(currentMethod, current).timeout(connectTimeout * 2);
      req.followRedirects = false;
      headers.forEach(req.headers.set);
      if (contentType != null && currentBody != null) req.headers.set(HttpHeaders.contentTypeHeader, contentType);
      if (currentBody != null) {
        req.contentLength = currentBody.length;
        req.add(currentBody);
      } else if (currentMethod != 'GET' && currentMethod != 'HEAD') {
        req.contentLength = 0;
      }
      final resp = await req.close().timeout(timeout ?? readTimeout);
      final location = resp.headers.value(HttpHeaders.locationHeader);
      if (followRedirects && resp.isRedirect && location != null) {
        await resp.drain<void>().timeout(timeout ?? readTimeout);
        if (hop >= 5) throw const HttpException('Too many redirects');
        final next = current.resolve(location);
        if (!canFollowRedirect(current, next, hasBody: currentBody != null, headerNames: headers.keys)) {
          throw const HttpException('Unsafe redirect refused.');
        }
        // 303 (and 301/302 for POST, as browsers do) continue as GET without a body.
        if (resp.statusCode == 303 || ((resp.statusCode == 301 || resp.statusCode == 302) && currentMethod == 'POST')) {
          currentMethod = 'GET';
          currentBody = null;
        }
        current = next;
        continue;
      }
      final bytes = await resp
          .fold<List<int>>(<int>[], (acc, chunk) => acc..addAll(chunk))
          .timeout(timeout ?? readTimeout);
      final hs = <String, String>{};
      resp.headers.forEach((name, values) => hs[name.toLowerCase()] = values.join(', '));
      return HttpResult(resp.statusCode, resp.reasonPhrase, hs, bytes, current);
    }
  }

  Future<HttpResult> get(Uri url, {Map<String, String> headers = const {}, Duration? timeout}) =>
      send('GET', url, headers: headers, timeout: timeout);

  /// A client with different time limits sharing the same pins.
  GuardedHttp withTimeouts({Duration? connect, Duration? read, bool? follow}) => GuardedHttp(
        trustStore,
        dns: dns,
        connectTimeout: connect ?? connectTimeout,
        readTimeout: read ?? readTimeout,
        followRedirects: follow ?? followRedirects,
      );

  void close() {
    _client?.close(force: true);
    _client = null;
  }
}

/// True for errors that mean "could not reach it" (as opposed to a refused
/// certificate, a refused address or a wrong password).
bool isUnreachableError(Object e) => e is SocketException || e is TimeoutException;
