import 'package:flutter/services.dart';

/// Device maker by hardware-address prefix. Data: Wireshark's `manuf` list, built from the IEEE
/// registration authority's listings, converted by tools/make_makers.py into assets/oui/makers.tsv
/// (see CREDITS.md). Prefixes of 24, 28 and 36 bits; the longest wins.
class MakerTable {
  MakerTable(this._byPrefix);
  final Map<String, String> _byPrefix;
  int get size => _byPrefix.length;

  static final _hex = RegExp(r'^[0-9A-F]{12}$');

  String? lookup(String mac) {
    final hex = mac.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toUpperCase();
    if (!_hex.hasMatch(hex)) return null;
    if (Makers.isRandomized(mac)) return null;
    return _byPrefix[hex.substring(0, 9)] ?? _byPrefix[hex.substring(0, 7)] ?? _byPrefix[hex.substring(0, 6)];
  }
}

class Makers {
  Makers._();

  static MakerTable parse(String text) {
    final map = <String, String>{};
    for (final line in text.split('\n')) {
      if (line.trim().isEmpty || line.startsWith('#')) continue;
      final tab = line.indexOf('\t');
      if (tab <= 0) continue;
      map[line.substring(0, tab)] = line.substring(tab + 1).trimRight();
    }
    return MakerTable(map);
  }

  /// True for "locally administered" addresses (bit 0x02 of the first byte), which phones and
  /// laptops use as private random addresses: they have no maker.
  static bool isRandomized(String mac) {
    final clean = mac.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    if (clean.length < 2) return false;
    final first = int.tryParse(clean.substring(0, 2), radix: 16);
    return first != null && first & 0x02 != 0;
  }

  static String? label(MakerTable? table, String mac) => isRandomized(mac) ? 'Private address' : table?.lookup(mac);

  static final _place = RegExp(r'^(beijing|shenzhen|guangdong|guangzhou|hangzhou|shanghai|chongqing|qingdao|zhejiang|jiangsu|dongguan|xiamen|fujian|sichuan|wuhan|suzhou)\s+', caseSensitive: false);
  static const _known = {'tp-link': 'TP-Link', 'd-link': 'D-Link', 'lg': 'LG', 'hp': 'HP', 'zte': 'ZTE', 'tcl': 'TCL', 'asustek': 'Asus', 'hon': 'Foxconn'};

  /// A short brand from a maker's registered name: "Beijing Xiaomi Mobile Software" → "Xiaomi".
  static String brand(String maker) {
    final rest = maker.replaceFirst(_place, '').trim();
    final first = rest.split(RegExp(r'[\s,.()]+')).firstWhere((w) => w.isNotEmpty, orElse: () => rest);
    final known = _known[first.toLowerCase()];
    if (known != null) return known;
    if (first.length <= 2) return rest.split(RegExp(r'\s+')).take(2).join(' ');
    return first == first.toUpperCase() && first.length > 4 ? first[0] + first.substring(1).toLowerCase() : first;
  }

  static MakerTable? _cached;
  static Future<MakerTable>? _loading;

  /// Loads the bundled list once (about 1.5 MB of text).
  static Future<MakerTable> load([AssetBundle? bundle]) {
    final c = _cached;
    if (c != null) return Future.value(c);
    return _loading ??= (bundle ?? rootBundle).loadString('assets/oui/makers.tsv').then((t) => _cached = parse(t));
  }

  static MakerTable? get cached => _cached;
}

/// What to call a device on screen. The router's name when it has one; otherwise a description
/// from its hardware address ("Xiaomi device", "Phone with a private address"), never a bare IP.
String deviceLabel(String name, String ip, String mac, MakerTable? makers) {
  final named = name.trim().isNotEmpty && name != ip && name.toUpperCase() != mac.toUpperCase();
  if (named) return name;
  if (Makers.isRandomized(mac)) return 'Private address';
  final maker = makers?.lookup(mac);
  return maker == null ? 'Unknown device' : '${Makers.brand(maker)} device';
}
