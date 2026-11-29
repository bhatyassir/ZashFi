import 'package:flutter/services.dart';

/// The few Android features Flutter has no plugin for: FLAG_SECURE, the gateway address of the
/// current Wi-Fi, and the quick action a tile or the widget opened the app with. MainActivity
/// answers on [channel]; every call fails soft so the app still runs without it (tests, desktop).
class NativeBridge {
  NativeBridge._();
  static const channel = MethodChannel('com.shaazifi.app/native');

  static int _secureHolds = 0;

  /// Blocks screenshots and the recent-apps preview while at least one hold is active.
  static Future<void> holdSecure() async {
    _secureHolds++;
    if (_secureHolds == 1) await _call('setSecure', true);
  }

  static Future<void> releaseSecure() async {
    if (_secureHolds == 0) return;
    _secureHolds--;
    if (_secureHolds == 0) await _call('setSecure', false);
  }

  /// The DHCP gateway of the current network, or null when unknown.
  static Future<String?> gatewayAddress() async {
    final v = await _call('gatewayAddress');
    return v is String && v.isNotEmpty ? v : null;
  }

  /// The quick action the app was launched or resumed with (and clears it), or null.
  static Future<Map<String, String>?> takeLaunchAction() async {
    final v = await _call('takeLaunchAction');
    if (v is! Map) return null;
    return v.map((k, val) => MapEntry('$k', '$val'));
  }

  /// Opens a web page in the phone's browser. False when nothing could open it.
  static Future<bool> openUrl(String url) async => await _call('openUrl', url) == true;

  /// Tells the quick settings tiles to redraw (after sign-in or AdGuard changes).
  static Future<void> refreshTiles() => _call('refreshTiles');

  static Future<Object?> _call(String method, [Object? args]) async {
    try {
      return await channel.invokeMethod<Object?>(method, args);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}
