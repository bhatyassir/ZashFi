import 'dart:io';

import '../util/json.dart';

/// AddressGuard confines every network connection of the app to private RFC 1918
/// networks, Tailscale (100.64.0.0/10), loopback and local IPv6 ranges.
///
/// Public internet addresses (8.8.8.8, google.com), obfuscated DWORD/hex/octal IP
/// forms, IPv4-mapped IPv6 public addresses (::ffff:8.8.8.8) and names resolving to
/// public addresses are refused.
class AddressNotAllowedException implements Exception {
  AddressNotAllowedException(this.host, [String? message])
      : message = message ??
            "Access to address '$host' is refused. Only private LAN, Tailscale (100.64.0.0/10), loopback, and local IPv6 addresses are permitted.";
  final String host;
  final String message;
  @override
  String toString() => message;
}

/// Resolves a host name. Tests replace it.
typedef AddressGuardDns = Future<List<InternetAddress>> Function(String hostname);

Future<List<InternetAddress>> systemAddressGuardDns(String hostname) async {
  final literal = InternetAddress.tryParse(hostname);
  if (literal != null) return [literal];
  return InternetAddress.lookup(hostname);
}

class AddressGuard {
  AddressGuard._();

  static bool _allDigits(String s) => s.isNotEmpty && s.codeUnits.every((c) => c >= 48 && c <= 57);

  /// True for an obfuscated or non-canonical IP form (DWORD 2130706433, hex 0x7f.1,
  /// shorthand 127.1, dotted octal 0177.0.0.1).
  static bool isNonCanonicalIp(String host) {
    final clean = host.trim().removeSurrounding('[', ']');
    if (_allDigits(clean)) return true;
    if (clean.toLowerCase().contains('0x')) return true;
    final parts = clean.split('.');
    if (parts.length >= 2 && parts.length <= 3 && parts.every(_allDigits)) return true;
    if (parts.length >= 2 &&
        parts.length <= 4 &&
        parts.any((p) => p.length > 1 && p.startsWith('0') && _allDigits(p))) {
      return true;
    }
    return false;
  }

  /// True when an IP literal or host name is within permitted ranges.
  static Future<bool> isAllowed(String hostOrIp, {AddressGuardDns dns = systemAddressGuardDns}) async {
    final cleanHost = extractHost(hostOrIp).trim().removeSurrounding('[', ']');
    if (cleanHost.isEmpty || isNonCanonicalIp(cleanHost)) return false;
    if (cleanHost.toLowerCase() == 'localhost') return true;
    if (cleanHost.toLowerCase().startsWith('::ffff:') && cleanHost.contains('.')) {
      return isAllowed(cleanHost.substring(7), dns: dns);
    }
    try {
      final addresses = await dns(cleanHost);
      if (addresses.isEmpty) return false;
      return addresses.every(isAddressAllowed);
    } catch (_) {
      return false;
    }
  }

  /// Throws [AddressNotAllowedException] when the URL or host is not allowed.
  static Future<void> requireAllowed(String urlOrHost, {AddressGuardDns dns = systemAddressGuardDns}) async {
    final host = extractHost(urlOrHost);
    if (!await isAllowed(host, dns: dns)) throw AddressNotAllowedException(host);
  }

  /// Resolves [hostname] and returns its addresses only when every one is allowed.
  static Future<List<InternetAddress>> resolveAllowed(String hostname,
      {AddressGuardDns dns = systemAddressGuardDns}) async {
    final clean = hostname.trim().removeSurrounding('[', ']');
    if (clean.isEmpty || isNonCanonicalIp(clean)) throw AddressNotAllowedException(hostname);
    List<InternetAddress> addresses;
    try {
      addresses = await dns(clean);
    } on SocketException {
      rethrow;
    }
    if (addresses.isEmpty || !addresses.every(isAddressAllowed)) {
      throw AddressNotAllowedException(hostname);
    }
    return addresses;
  }

  static String extractHost(String urlOrHost) {
    final trimmed = urlOrHost.trim();
    final lower = trimmed.toLowerCase();
    final withoutScheme = lower.startsWith('http://')
        ? trimmed.substring(7)
        : lower.startsWith('https://')
            ? trimmed.substring(8)
            : trimmed;
    final authority = withoutScheme.substringBefore('/').substringBefore('?').substringBefore('#');
    // Strip userinfo: "192.168.1.1@evil.com" -> "evil.com".
    final hostAndPort = authority.contains('@') ? authority.substringAfterLast('@') : authority;
    if (hostAndPort.startsWith('[')) return hostAndPort.substringAfter('[').substringBefore(']');
    if (hostAndPort.count(':') == 1) return hostAndPort.substringBefore(':');
    return hostAndPort;
  }

  static bool isAddressAllowed(InternetAddress addr) {
    if (addr.isLoopback) return true;
    final b = addr.rawAddress;
    if (addr.type == InternetAddressType.IPv4) return isAllowedIpv4Bytes(b[0], b[1]);
    if (addr.type == InternetAddressType.IPv6) {
      final mapped = List.generate(10, (i) => b[i]).every((x) => x == 0) && b[10] == 0xFF && b[11] == 0xFF;
      if (mapped) return isAllowedIpv4Bytes(b[12], b[13]);
      if (addr.isLinkLocal) return true;
      // ULA fc00::/7
      if ((b[0] & 0xFE) == 0xFC) return true;
      return false;
    }
    return false;
  }

  static bool isAllowedIpv4Bytes(int b0, int b1) {
    if (b0 == 10) return true; // 10.0.0.0/8
    if (b0 == 172 && b1 >= 16 && b1 <= 31) return true; // 172.16.0.0/12
    if (b0 == 192 && b1 == 168) return true; // 192.168.0.0/16
    if (b0 == 100 && b1 >= 64 && b1 <= 127) return true; // 100.64.0.0/10 (CGNAT / Tailscale)
    if (b0 == 127) return true; // loopback
    return false;
  }

  /// Only RFC 1918 LAN ranges (not Tailscale, not loopback). Used to decide whether
  /// a connection should prefer the Wi-Fi network.
  static bool isPrivateLanBytes(int b0, int b1) =>
      b0 == 10 || (b0 == 172 && b1 >= 16 && b1 <= 31) || (b0 == 192 && b1 == 168);
}
