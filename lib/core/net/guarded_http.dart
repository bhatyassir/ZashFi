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
      final socket = _connect(uri.host, port, secure);
      return ConnectionTask.fromSocket(socket, () {});
    };
    return c;
  }

  static String hostHint(String host, int port) => '${host.contains(':') ? '[$host]' : host}:$port';

  Future<Socket> _connect(String host, int port, bool secure) async {
    final addresses = await AddressGuard.resolveAllowed(host, dns: dns);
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
    if (!url.isScheme('http') && !url.isScheme('https')) {
      throw ArgumentError('Only http and https are allowed: $url');
    }
    final req = await _http.openUrl(method, url).timeout(connectTimeout * 2);
    req.followRedirects = followRedirects;
    req.maxRedirects = 5;
    headers.forEach(req.headers.set);
    if (contentType != null) req.headers.set(HttpHeaders.contentTypeHeader, contentType);
    if (body != null) {
      req.contentLength = body.length;
      req.add(body);
    } else if (method != 'GET' && method != 'HEAD') {
      req.contentLength = 0;
    }
    final resp = await req.close().timeout(timeout ?? readTimeout);
    final bytes = await resp
        .fold<List<int>>(<int>[], (acc, chunk) => acc..addAll(chunk))
        .timeout(timeout ?? readTimeout);
    final hs = <String, String>{};
    resp.headers.forEach((name, values) => hs[name.toLowerCase()] = values.join(', '));
    final finalUrl = resp.redirects.isNotEmpty ? resp.redirects.last.location : url;
    return HttpResult(resp.statusCode, resp.reasonPhrase, hs, bytes, url.resolveUri(finalUrl));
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
