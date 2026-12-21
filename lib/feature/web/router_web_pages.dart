import '../../core/net/guarded_http.dart';

enum RouterWebUi {
  untangled('UnTangled'),
  luci('LuCI');

  const RouterWebUi(this.label);
  final String label;
}

/// Links into the router's web interfaces. LuCI addresses from its menu definitions
/// (openwrt/luci master menu.d files, read 2026-11-17).
class RouterWebPages {
  RouterWebPages._();
  static const _luci = '/cgi-bin/luci/';

  static const _luciPaths = {
    'wireless': 'admin/network/wireless',
    'guest': 'admin/network/wireless',
    'extend': 'admin/network/wireless',
    'wan': 'admin/network/network',
    'lan': 'admin/network/network',
    'ipv6': 'admin/network/network',
    'vpn': 'admin/network/network',
    'tailscale': 'admin/network/network',
    'dualwan': 'admin/network/network',
    'ddns': 'admin/services/ddns',
    'upnp': 'admin/services/upnp',
    'qos': 'admin/network/sqm',
    'firewall': 'admin/network/firewall',
    'portfwd': 'admin/network/firewall/forwards',
    'dmz': 'admin/network/firewall/forwards',
    'parental': 'admin/network/firewall/rules',
    'aiprotect': 'admin/network/firewall/rules',
    'traffic': 'admin/status/realtime/bandwidth',
    'usage': 'admin/status/realtime/bandwidth',
    'admin': 'admin/system/system',
    'log': 'admin/status/logs',
    'doctor': 'admin/network/diagnostics',
    'usb': 'admin/system/mounts',
    'software': 'admin/system/package-manager',
    'services': 'admin/system/startup',
    'health': 'admin/status/overview',
  };

  /// LuCI page for a feature, or LuCI's front page.
  static String luciPath(String? featureId) => _luci + (_luciPaths[featureId] ?? '');

  static String target(String origin, RouterWebUi webUi, String? featureId) => switch (webUi) {
        RouterWebUi.untangled => '$origin/untangled/${featureId != null ? '#$featureId' : ''}',
        RouterWebUi.luci => origin + luciPath(featureId),
      };

  /// True when the router serves UnTangled's page. Uses the app's guarded client (pinned certificate).
  static Future<bool> detectUntangled(GuardedHttp http, String origin) async {
    try {
      final r = await http.get(Uri.parse('$origin/untangled/'));
      final body = r.body;
      return r.statusCode == 200 && (body.length > 4096 ? body.substring(0, 4096) : body).toLowerCase().contains('untangled');
    } catch (_) {
      return false;
    }
  }
}
