import '../../core/util/json.dart';
import '../router/feature_mappers.dart';
import '../router/router_reader.dart';

/// A guest network's join details, kept only in screen memory while the QR code is shown.
/// [toString] never prints the password.
class GuestCredential {
  const GuestCredential({required this.ssid, required this.band, required this.qrType, required this.key, required this.hidden});
  final String ssid;
  final String band;

  /// "WPA", "WEP" or "nopass"; null when the network type cannot be shared by QR code.
  final String? qrType;
  final String? key;
  final bool hidden;

  @override
  String toString() => 'GuestCredential(ssid=$ssid, band=$band, type=$qrType, hidden=$hidden)';
}

/// Guest Wi-Fi QR code. Text format and escaping from ZXing's "Barcode Contents" wiki
/// (github.com/zxing/zxing/wiki/Barcode-Contents, read 2026-11-17).
class GuestQr {
  GuestQr._();

  /// `\ ; , " :` get a backslash in front (as in MECARD).
  static String escape(String s) {
    final out = StringBuffer();
    for (final ch in s.split('')) {
      if ('\;,":'.contains(ch)) out.write('\\');
      out.write(ch);
    }
    return out.toString();
  }

  /// OpenWrt `encryption` value to the QR "T:" value. Enterprise (802.1X) and OWE: no QR.
  static String? qrType(String? raw) {
    final e = raw?.trim().toLowerCase() ?? '';
    if (e.isEmpty || e == 'none') return 'nopass';
    if (e.startsWith('psk') || e.startsWith('sae')) return 'WPA';
    if (e.startsWith('wep')) return 'WEP';
    return null;
  }

  static String payload(GuestCredential c) {
    final type = c.qrType ?? 'nopass';
    final out = StringBuffer('WIFI:T:$type;');
    final hexLike = c.ssid.isNotEmpty && c.ssid.length.isEven && RegExp(r'^[0-9a-fA-F]+$').hasMatch(c.ssid);
    out.write('S:${hexLike ? '"${escape(c.ssid)}"' : escape(c.ssid)};');
    if (type != 'nopass' && (c.key?.isNotEmpty ?? false)) out.write('P:${escape(c.key!)};');
    if (c.hidden) out.write('H:true;');
    out.write(';');
    return out.toString();
  }

  /// Picks only the guest access points out of a `luci-rpc getWirelessDevices` reply and keeps
  /// their passwords; every other network's password is left behind.
  static List<GuestCredential> guestCredentials(JsonMap reply) {
    final guests = FeatureMappers.parseWireless(reply).$2.where((i) => i.mode == 'ap' && FeatureMappers.isGuest(i));
    return guests.map((g) {
      final cfg = _findConfig(reply, g.radio, g.section, g.ssid);
      return GuestCredential(
        ssid: g.ssid,
        band: g.band,
        qrType: qrType(contentOf(cfg?['encryption'])),
        key: contentOf(cfg?['key']),
        hidden: g.hidden,
      );
    }).toList();
  }

  static JsonMap? _findConfig(JsonMap reply, String radio, String? section, String ssid) {
    final ifaces = asArr(asObj(reply[radio])?['interfaces']);
    if (ifaces == null) return null;
    final objs = ifaces.mapNotNull(asObj);
    final match = objs.firstWhereOrNull((o) => section != null && contentOf(o['section']) == section) ??
        objs.firstWhereOrNull((o) => contentOf(asObj(o['config'])?['ssid']) == ssid);
    return asObj(match?['config']);
  }

  /// The single read for the QR screen: one allowlisted call, guest passwords only.
  static Future<List<GuestCredential>> load(RouterReader reader) async =>
      guestCredentials(await reader.required('luci-rpc', 'getWirelessDevices'));

  /// Offline demo (no router contacted).
  static const demo = [GuestCredential(ssid: 'ZashFi Guest', band: '2.4 GHz', qrType: 'WPA', key: 'welcome-guest', hidden: false)];
}
