import 'dart:async';
import 'dart:convert';
import 'dart:io';

/*
 * "Find my router": looks for OpenWrt routers on the Wi-Fi the phone is on, so nobody has to
 * know or type 192.168.1.1.
 *
 *  1. Candidates: the phone's gateway (from Android), the usual factory addresses, and every
 *     other address of the phone's own /24 network (for extra access points).
 *  2. A quick TCP knock on port 443 and 80 weeds out addresses with nothing listening.
 *  3. Whatever answers is asked for its LuCI login page. Only a page that is clearly LuCI
 *     counts, and its <title> (usually the router's name) is shown.
 *
 * Nothing is sent but plain GET requests without credentials, and only private addresses are
 * touched. Signing in afterwards goes through the normal add-router flow with its certificate
 * check.
 */

class FoundRouter {
  const FoundRouter({required this.address, required this.host, required this.name, required this.https, this.isGateway = false});

  /// What the add-router form is filled with, e.g. https://192.168.1.1
  final String address;
  final String host;

  /// From the login page title, e.g. "OpenWrt" or "Living-room AP".
  final String name;
  final bool https;
  final bool isGateway;
}

/// The network calls, so tests can stand in for them.
abstract class DiscoveryNet {
  /// True when something accepts a TCP connection on [host]:[port] within [timeout].
  Future<bool> knock(String host, int port, Duration timeout);

  /// The body of GET [url] (first 64 kB), or null on any failure.
  Future<String?> fetch(Uri url, Duration timeout);

  /// The phone's own private IPv4 addresses.
  Future<List<String>> ownAddresses();
}

class RouterDiscovery {
  RouterDiscovery(this.net, {this.gateway, this.concurrency = 32, this.knockTimeout = const Duration(milliseconds: 600)});
  final DiscoveryNet net;
  final String? gateway;
  final int concurrency;
  final Duration knockTimeout;

  /// Factory addresses of common OpenWrt-based routers (OpenWrt, GL.iNet, Xiaomi, ISP boxes).
  static const usual = ['192.168.1.1', '192.168.0.1', '192.168.8.1', '192.168.2.1', '10.0.0.1', '192.168.31.1'];

  static final _ipv4 = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$');

  static List<int>? octets(String ip) {
    final m = _ipv4.firstMatch(ip.trim());
    if (m == null) return null;
    final n = [for (var i = 1; i <= 4; i++) int.parse(m.group(i)!)];
    return n.any((x) => x > 255) ? null : n;
  }

  static bool isPrivate(String ip) {
    final n = octets(ip);
    if (n == null) return false;
    return n[0] == 10 || (n[0] == 172 && n[1] >= 16 && n[1] <= 31) || (n[0] == 192 && n[1] == 168);
  }

  /// Gateway first, then the usual addresses, then the rest of the phone's /24 networks.
  static List<String> candidates({String? gateway, List<String> own = const []}) {
    final out = <String>[];
    void add(String ip) {
      if (isPrivate(ip) && !own.contains(ip) && !out.contains(ip)) out.add(ip);
    }

    if (gateway != null) add(gateway);
    for (final u in usual) {
      add(u);
    }
    for (final ip in own) {
      final n = octets(ip);
      if (n == null || !isPrivate(ip)) continue;
      for (var last = 1; last < 255; last++) {
        add('${n[0]}.${n[1]}.${n[2]}.$last');
      }
    }
    return out;
  }

  /// A LuCI page: its title, or null when the page is not LuCI.
  static String? luciTitle(String body) {
    final lower = body.toLowerCase();
    final isLuci = lower.contains('luci') || lower.contains('/cgi-bin/luci') || lower.contains('openwrt');
    if (!isLuci) return null;
    final m = RegExp(r'<title>([^<]{0,120})</title>', caseSensitive: false).firstMatch(body);
    var title = m == null ? '' : _unescape(m.group(1)!.trim());
    // "Living-room - LuCI", "OpenWrt | Overview", "OpenWrt - Overview - LuCI" -> the router's name.
    final suffix = RegExp(r'\s*[-|·]\s*(LuCI|Overview|Status|Login|Authorization Required)\s*$', caseSensitive: false);
    for (var before = ''; before != title;) {
      before = title;
      title = title.replaceAll(suffix, '').trim();
    }
    return title.isEmpty ? 'OpenWrt router' : title;
  }

  static String _unescape(String s) =>
      s.replaceAll('&amp;', '&').replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&#39;', "'").replaceAll('&quot;', '"');

  /// Finds routers. [onProgress] gets (checked, total) as the scan goes.
  Future<List<FoundRouter>> find({void Function(int, int)? onProgress}) async {
    final own = await net.ownAddresses();
    final list = candidates(gateway: gateway, own: own);
    final found = <FoundRouter>[];
    var next = 0, done = 0;

    Future<void> worker() async {
      while (next < list.length) {
        final ip = list[next++];
        final router = await _probe(ip);
        if (router != null) found.add(router);
        onProgress?.call(++done, list.length);
      }
    }

    await Future.wait([for (var i = 0; i < concurrency; i++) worker()]);
    found.sort((a, b) {
      if (a.isGateway != b.isGateway) return a.isGateway ? -1 : 1;
      return _ipOrder(a.host).compareTo(_ipOrder(b.host));
    });
    return found;
  }

  static int _ipOrder(String ip) => (octets(ip) ?? [0, 0, 0, 0]).fold(0, (a, b) => a * 256 + b);

  Future<FoundRouter?> _probe(String ip) async {
    for (final (https, port) in const [(true, 443), (false, 80)]) {
      if (!await net.knock(ip, port, knockTimeout)) continue;
      final body = await net.fetch(Uri.parse('${https ? 'https' : 'http'}://$ip/cgi-bin/luci/'), const Duration(seconds: 3));
      final title = body == null ? null : luciTitle(body);
      if (title != null) {
        return FoundRouter(
            address: '${https ? 'https' : 'http'}://$ip', host: ip, name: title, https: https, isGateway: ip == gateway);
      }
    }
    return null;
  }
}

/// The real network, with dart:io.
class IoDiscoveryNet implements DiscoveryNet {
  @override
  Future<bool> knock(String host, int port, Duration timeout) async {
    if (!RouterDiscovery.isPrivate(host)) return false;
    try {
      final s = await Socket.connect(host, port, timeout: timeout);
      s.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String?> fetch(Uri url, Duration timeout) async {
    if (!RouterDiscovery.isPrivate(url.host)) return null;
    // Only looks at the public login page; the certificate is checked properly when signing in.
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..badCertificateCallback = ((_, host, _) => RouterDiscovery.isPrivate(host));
    try {
      final req = await client.getUrl(url).timeout(timeout);
      req.followRedirects = false;
      final res = await req.close().timeout(timeout);
      final bytes = <int>[];
      await for (final chunk in res.timeout(timeout)) {
        bytes.addAll(chunk);
        if (bytes.length > 65536) break;
      }
      return utf8.decode(bytes, allowMalformed: true);
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<List<String>> ownAddresses() async {
    try {
      final ifs = await NetworkInterface.list(type: InternetAddressType.IPv4);
      return [
        for (final i in ifs)
          // Mobile data and VPN tunnels are not the home network.
          if (!RegExp(r'^(rmnet|ccmni|pdp|tun|ppp|clat|v4-)').hasMatch(i.name))
            for (final a in i.addresses)
            if (RouterDiscovery.isPrivate(a.address)) a.address,
      ];
    } catch (_) {
      return const [];
    }
  }
}
