import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zashfi/core/net/address_guard.dart';
import 'package:zashfi/core/net/guarded_http.dart';
import 'package:zashfi/core/net/trust_store.dart';

/// Literal IPs resolve to themselves; names resolve from [names] only (no network in tests).
AddressGuardDns fakeDns([Map<String, String> names = const {}]) => (host) async {
      final literal = InternetAddress.tryParse(host);
      if (literal != null) return [literal];
      final ip = names[host.toLowerCase()];
      if (ip == null) throw const SocketException('no such host');
      return [InternetAddress(ip)];
    };

final dns = fakeDns({'google.com': '142.250.190.46', 'evil.com': '203.0.113.9', 'router.lan': '8.8.8.8'});

Future<bool> allowed(String s) => AddressGuard.isAllowed(s, dns: dns);

Future<void> expectRefused(String url, [String? host]) async {
  try {
    await AddressGuard.requireAllowed(url, dns: dns);
    fail('expected $url to be refused');
  } on AddressNotAllowedException catch (e) {
    if (host != null) expect(e.host, host);
    expect(e.message, contains('refused'));
  }
}

void main() {
  test('redirect policy keeps credentials and request bodies on the original origin', () {
    final router = Uri.parse('https://router.lan');
    final sameOrigin = router.resolve('/cgi-bin/luci');
    final otherPort = Uri.parse('https://router.lan:8443');
    final cleartext = Uri.parse('http://router.lan');
    expect(GuardedHttp.canFollowRedirect(router, sameOrigin, hasBody: true, headerNames: ['Authorization']), isTrue);
    expect(GuardedHttp.canFollowRedirect(router, otherPort, hasBody: false, headerNames: ['Authorization']), isFalse);
    expect(GuardedHttp.canFollowRedirect(router, cleartext, hasBody: true, headerNames: []), isFalse);
    expect(GuardedHttp.canFollowRedirect(router, otherPort, hasBody: false, headerNames: ['Accept']), isTrue);
  });

  test('private, Tailscale, loopback and local IPv6 addresses are allowed', () async {
    for (final ip in [
      '192.168.1.1', '192.168.0.254', '10.0.0.1', '10.255.255.254', '172.16.0.1', '172.31.255.254',
      '100.64.0.1', '100.64.0.7', '100.127.255.254', '127.0.0.1', '127.0.0.2', 'localhost', '::1', 'fd00::1', 'fe80::1',
    ]) {
      expect(await allowed(ip), isTrue, reason: ip);
    }
  });

  test('public addresses are refused', () async {
    for (final ip in ['8.8.8.8', '1.1.1.1', '142.250.190.46', '208.67.222.222']) {
      expect(await allowed(ip), isFalse, reason: ip);
    }
  });

  test('just outside the allowed ranges is refused', () async {
    for (final ip in [
      '172.15.255.255', '172.15.0.1', '172.32.0.1', '172.32.255.255',
      '100.63.255.255', '100.63.0.1', '100.128.0.1', '100.128.255.255',
      '192.167.255.255', '192.169.0.1', '192.169.1.1',
    ]) {
      expect(await allowed(ip), isFalse, reason: ip);
    }
  });

  test('IPv4-mapped IPv6 is checked as the IPv4 address', () async {
    expect(await allowed('::ffff:8.8.8.8'), isFalse);
    expect(await allowed('[::ffff:8.8.8.8]'), isFalse);
    expect(await allowed('::ffff:192.168.1.1'), isTrue);
    expect(await allowed('[::ffff:192.168.1.1]'), isTrue);
  });

  test('dword, hex, octal and short IP forms are refused', () async {
    for (final ip in ['2130706433', '0x7f.1', '0177.0.0.1', '127.0.0.01', '127.1', '0x7f.0.0.1']) {
      expect(await allowed(ip), isFalse, reason: ip);
    }
    await expectRefused('http://2130706433/');
    await expectRefused('http://0x7f.1/');
  });

  test('user info in a URL cannot hide the real host', () async {
    await expectRefused('http://192.168.1.1@evil.com', 'evil.com');
    expect(await allowed('192.168.1.1@evil.com'), isFalse);
  });

  test('a .lan name that resolves to a public address is refused', () async {
    expect(await allowed('router.lan'), isFalse);
    await expectRefused('http://router.lan/', 'router.lan');
  });

  test('URLs are checked by host, for http and https alike', () async {
    for (final url in ['https://100.64.0.7/untangled/', 'http://192.168.1.1:80/ubus', 'https://10.0.0.1/']) {
      await AddressGuard.requireAllowed(url, dns: dns);
    }
    await expectRefused('https://google.com', 'google.com');
    await expectRefused('https://8.8.8.8/test', '8.8.8.8');
    for (final url in [
      'http://google.com/', 'https://google.com/', 'http://8.8.8.8/', 'https://8.8.8.8/',
      'http://1.1.1.1:8080/path', 'https://1.1.1.1:8443/path', 'http://208.67.222.222/', 'https://208.67.222.222/',
    ]) {
      expect(await allowed(url), isFalse, reason: url);
      await expectRefused(url);
    }
    for (final url in [
      'http://192.168.1.1/', 'https://192.168.29.1:3000/control/status', 'http://10.255.255.254:8080/',
      'https://172.31.255.254/', 'http://100.64.0.1:3000/', 'https://100.127.255.254/',
    ]) {
      expect(await allowed(url), isTrue, reason: url);
    }
  });

  test('a redirect to a public address is refused', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) {
      req.response
        ..statusCode = 302
        ..headers.set('Location', 'http://8.8.8.8/evil')
        ..close();
    });
    try {
      final http = GuardedHttp(TrustStore(), dns: dns);
      Object? error;
      try {
        await http.get(Uri.parse('http://127.0.0.1:${server.port}/start'));
      } catch (e) {
        error = e;
      }
      expect(error, isA<AddressNotAllowedException>());
      expect((error as AddressNotAllowedException).host, '8.8.8.8');
    } finally {
      await server.close(force: true);
    }
  });

  test('a redirect inside the LAN is followed', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) {
      if (req.uri.path == '/start') {
        req.response
          ..statusCode = 302
          ..headers.set('Location', '/ok')
          ..close();
      } else {
        req.response
          ..write('fine')
          ..close();
      }
    });
    try {
      final result = await GuardedHttp(TrustStore(), dns: dns).get(Uri.parse('http://127.0.0.1:${server.port}/start'));
      expect(result.statusCode, 200);
      expect(String.fromCharCodes(result.bodyBytes), 'fine');
      expect(result.finalUrl.path, '/ok');
    } finally {
      await server.close(force: true);
    }
  });
}
