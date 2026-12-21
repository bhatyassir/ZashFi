import '../../core/net/address_guard.dart';
import '../../core/net/trust_store.dart';
import '../../core/ubus/ubus_client.dart';
import '../../core/util/json.dart';
import '../../data/profile_repository.dart';

/// Plain helpers for the start screens (router list, add router, sign in).
class RouterDisplay {
  RouterDisplay._();

  static const httpNoPin = 'HTTP_NO_PIN';

  /// True when the router is reached over plain HTTP (no certificate to pin).
  static bool isPlainHttp(RouterProfile profile) =>
      profile.certificateFingerprint == httpNoPin || profile.address.toLowerCase().startsWith('http://');

  /// "192.168.1.1" or "192.168.1.1:8443": host plus any non-default port; the input itself if it is not a URL.
  static String hostLabel(String address) {
    final url = Uri.tryParse(address.trim());
    if (url == null || !(url.isScheme('http') || url.isScheme('https')) || url.host.isEmpty) return address;
    final defaultPort = url.isScheme('https') ? 443 : 80;
    final host = url.host.contains(':') ? '[${url.host}]' : url.host;
    final port = url.hasPort ? url.port : defaultPort;
    return port == defaultPort ? host : '$host:$port';
  }

  /// Splits "AA:BB:..." into lines of [pairsPerLine] pairs so a fingerprint can be read and compared.
  static List<String> fingerprintLines(String fingerprint, [int pairsPerLine = 8]) =>
      fingerprint.split(':').chunked(pairsPerLine).map((c) => c.join(':')).toList();

  /// Sign-in failure in plain English. Never includes the password.
  static String signInError(Object error) {
    for (final cause in causeChain(error)) {
      if (cause is CertificateChangedException) {
        return "This router's security certificate has changed since you added it. "
            'The app stopped to protect your password. If you reset or replaced the router, forget it and add it again.';
      }
      if (cause is AddressNotAllowedException) {
        return 'This address is not on a private network, so the app will not contact it.';
      }
    }
    return switch (error) {
      UbusAccessDenied() => 'Wrong user name or password. Please try again.',
      UbusNetworkError() => "Can't reach the router. Check that this phone is on the router's Wi-Fi or VPN.",
      _ => 'Sign-in failed: ${error.toString().isEmpty ? error.runtimeType : error}',
    };
  }
}
