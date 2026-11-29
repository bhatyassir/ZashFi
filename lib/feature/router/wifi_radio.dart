
import '../../core/util/json.dart';
import 'router_changes.dart';
import 'router_reader.dart';

/*
 * Wi-Fi radio settings, scan, join and leave. Adapted from LuCI's wireless page (openwrt/luci,
 * Apache License 2.0, see CREDITS.md). Differences from LuCI: the radio's width is left unchanged
 * when joining; WEP and enterprise networks are not offered; an existing client link on the
 * radio must be removed first.
 */

class RadioInfo {
  const RadioInfo({
    required this.id,
    required this.band,
    required this.channel,
    required this.htmode,
    required this.country,
    required this.txpower,
    required this.htmodes,
    required this.channels,
    required this.powers,
  });
  final String id, band, channel, htmode, country;
  final String? txpower;
  final List<String> htmodes;
  final List<int> channels, powers;
}

class ScanEntry {
  const ScanEntry(this.ssid, this.bssid, this.channel, this.signal, this.security, this.encryption);
  final String ssid, bssid;
  final int? channel, signal;
  final String security;

  /// OpenWrt `encryption` to use when joining; null when the app cannot join it (WEP, enterprise).
  final String? encryption;
}

/// A client (station) link: (section, radio, ssid).
typedef ClientLink = (String, String, String);

class WifiRadio {
  WifiRadio._();

  static const clientNetwork = 'wwan';

  static final _radio = RegExp(r'^radio[0-9]{1,2}$');
  static bool isRadioName(String s) => _radio.hasMatch(s);

  static List<RadioInfo> radioInfos(JsonMap wifi, Map<String, JsonMap?> freqlists, Map<String, JsonMap?> powerlists) =>
      wifi.entries.mapNotNull((e) {
        final r = asObj(e.value);
        if (r == null) return null;
        final id = e.key;
        final cfg = asObj(r['config']);
        final iw = asObj(r['iwinfo']);
        final band = contentOf(cfg?['band']) ?? '';
        final bandNumber = int.tryParse(band.removeSuffix('g'));
        return RadioInfo(
          id: id,
          band: band,
          channel: contentOf(cfg?['channel']) ?? 'auto',
          htmode: contentOf(cfg?['htmode']) ?? '',
          country: contentOf(cfg?['country']) ?? '',
          txpower: contentOf(cfg?['txpower']),
          htmodes: (asArr(iw?['htmodes']) ?? const []).mapNotNull(contentOf),
          // As LuCI: only this band, and not channels where transmitting is restricted (no_ir).
          channels: (asArr(freqlists[id]?['results']) ?? const [])
              .mapNotNull(asObj)
              .where((f) =>
                  (bandNumber == null || asIntOrNull(f['band']) == bandNumber) &&
                  !(f['restricted'] == true && (asArr(f['flags'])?.any((x) => x == 'no_ir') ?? false)))
              .mapNotNull((f) => asIntOrNull(f['channel']))
              .toSet()
              .toList(),
          powers: (asArr(powerlists[id]?['results']) ?? const [])
              .mapNotNull((p) => asIntOrNull(asObj(p)?['dbm']))
              .toSet()
              .toList(),
        );
      });

  static String _family(String htmode) => RegExp(r'^[A-Z]+').firstMatch(htmode)?.group(0) ?? '';
  static int _mhz(String htmode) => int.tryParse(RegExp(r'[0-9]+$').firstMatch(htmode)?.group(0) ?? '') ?? 0;

  /// Widths of the same kind as the current one (HE, VHT, HT, EHT), narrowest first.
  static List<String> widthChoices(RadioInfo r) {
    final fam = _family(r.htmode);
    final list = r.htmodes.where((h) => fam.isEmpty || _family(h) == fam).toList();
    return _stableSortBy(list, _mhz);
  }

  static String widthLabel(String htmode) => htmode.isBlank ? 'Driver default' : '${_mhz(htmode)} MHz ($htmode)';

  static PlanResult radioSettings(RadioInfo r, String channel, String width, String country, String power) {
    final ch = channel.trim().toLowerCase();
    final w = width.trim().toUpperCase();
    final cc = country.trim().toUpperCase();
    final pw = power.trim().toLowerCase();
    final chNum = int.tryParse(ch);
    if (ch != 'auto' && (chNum == null || (r.channels.isNotEmpty && !r.channels.contains(chNum)))) {
      return PlanInvalid('Choose a channel this radio offers: auto${r.channels.map((c) => ', $c').join()}.');
    }
    if (w != r.htmode && !widthChoices(r).contains(w)) {
      return PlanInvalid('Choose a width this radio offers: ${widthChoices(r).join(', ')}.');
    }
    if (cc.isNotEmpty && !RegExp(r'^[A-Z0-9]{2}$').hasMatch(cc)) {
      return const PlanInvalid('Use a two-letter country code, for example IN.');
    }
    final pwNum = int.tryParse(pw);
    if (pw != 'default' && (pwNum == null || (r.powers.isNotEmpty && !r.powers.contains(pwNum)))) {
      return PlanInvalid('Choose a power this radio offers: default${r.powers.map((p) => ', $p').join()} (dBm).');
    }
    final values = <String, Object>{};
    final lines = <ChangeLine>[];
    final ops = <UciOp>[];
    if (ch != r.channel.toLowerCase()) {
      values['channel'] = ch;
      lines.add(ChangeLine('Channel', r.channel, ch));
    }
    if (w != r.htmode) {
      values['htmode'] = w;
      lines.add(ChangeLine('Width', widthLabel(r.htmode), widthLabel(w)));
    }
    if (cc.isNotEmpty && cc != r.country) {
      values['country'] = cc;
      lines.add(ChangeLine('Country', r.country.nullIfBlank ?? 'Default', cc));
    }
    if (values.isNotEmpty) ops.add(UciSet('wireless', r.id, values));
    final currentPower = r.txpower ?? 'default';
    if (pw != currentPower) {
      ops.add(pw == 'default'
          ? UciDeleteOption('wireless', r.id, 'txpower')
          : UciSet('wireless', r.id, {'txpower': pw}));
      lines.add(ChangeLine('Transmit power', currentPower == 'default' ? 'Default' : '$currentPower dBm',
          pw == 'default' ? 'Default' : '$pw dBm'));
    }
    if (ops.isEmpty) return const PlanInvalid('Nothing changed.');
    return PlanReady(ChangePlan(
      title: 'Change the ${bandLabel(r.band)} radio?',
      lines: lines,
      ops: ops,
      longWait: true,
      note: 'Wi-Fi on this band restarts; phones and laptops reconnect by themselves. '
          '${values.containsKey('country') ? 'Use the country you are in: it sets which channels and power are legal. ' : ''}'
          'If the app cannot reach the router afterwards, the router undoes the change within 2 minutes.',
    ));
  }

  static String bandLabel(String band) => switch (band) {
        '2g' => '2.4 GHz',
        '5g' => '5 GHz',
        '6g' => '6 GHz',
        '60g' => '60 GHz',
        _ => band.nullIfBlank ?? 'Wi-Fi',
      };

  /// `iwinfo scan` results, strongest first.
  static List<ScanEntry> parseScan(JsonMap reply) {
    final entries = (asArr(reply['results']) ?? const []).mapNotNull(asObj).map((b) {
      final enc = asObj(b['encryption']);
      final auth = (asArr(enc?['authentication']) ?? const []).mapNotNull(contentOf);
      final wpa = (asArr(enc?['wpa']) ?? const []).mapNotNull(asIntOrNull);
      final wep = enc?['wep'] != null;
      final (String, String?) sec;
      if (enc == null || enc['enabled'] == false) {
        sec = ('Open', 'none');
      } else if (auth.any((a) => a == '802.1x' || a == '8021x')) {
        sec = ('Enterprise', null);
      } else if (wep) {
        sec = ('WEP', null);
      } else if (auth.contains('sae') && auth.contains('psk')) {
        sec = ('WPA2/WPA3', 'sae');
      } else if (auth.contains('sae')) {
        sec = ('WPA3', 'sae');
      } else if (auth.contains('psk') && wpa.contains(2)) {
        sec = ('WPA2', 'psk2');
      } else if (auth.contains('psk')) {
        sec = ('WPA', 'psk');
      } else {
        sec = ('Unknown', null);
      }
      return ScanEntry(contentOf(b['ssid']) ?? '', contentOf(b['bssid']) ?? '', asIntOrNull(b['channel']),
          asIntOrNull(b['signal']), sec.$1, sec.$2);
    }).distinctBy((e) => e.bssid + e.ssid);
    return _stableSortBy(entries, (e) => -(e.signal ?? -999));
  }

  /// Client (station) links already on the router, from `luci-rpc getWirelessDevices`.
  static List<ClientLink> clientLinks(JsonMap wifi) => [
        for (final MapEntry(key: radio, value: el) in wifi.entries)
          for (final i in (asArr(asObj(el)?['interfaces']) ?? const []).mapNotNull(asObj))
            if (asObj(i['config']) case final cfg?)
              if (contentOf(cfg['mode']) == 'sta')
                if (contentOf(i['section']) case final section?) (section, radio, contentOf(cfg['ssid']) ?? ''),
      ];

  static PlanResult join(
      String radio, ScanEntry bss, String password, JsonMap wifi, UciConfig firewall, UciConfig network) {
    if (!isRadioName(radio)) return const PlanInvalid('Unknown radio.');
    if (bss.ssid.isBlank) return const PlanInvalid('Hidden networks cannot be joined from the app yet.');
    final enc = bss.encryption;
    if (enc == null) {
      return PlanInvalid(bss.security == 'Enterprise'
          ? 'Enterprise networks need a user name; join them in LuCI.'
          : "This network's security (${bss.security}) is not supported.");
    }
    final links = clientLinks(wifi);
    if (links.any((l) => l.$2 == radio)) {
      return const PlanInvalid('This radio is already connected to another network. Disconnect it first.');
    }
    if (network.byId(clientNetwork) != null && links.isNotEmpty) {
      return const PlanInvalid('The router is already connected to another network. Disconnect it first.');
    }
    if (enc != 'none' &&
        (password.length < 8 || password.length > 63 || password.codeUnits.any((c) => c < 32 || c > 126))) {
      return const PlanInvalid('The password needs 8 to 63 letters, numbers or symbols.');
    }
    final wanZone = firewall.ofType('zone').firstWhereOrNull((z) => z.opt('name') == 'wan');
    if (wanZone == null) return const PlanInvalid('The router has no firewall zone named wan.');
    final ops = <UciOp>[
      if (bss.channel != null) UciSet('wireless', radio, {'channel': bss.channel.toString()}),
      UciAdd('wireless', 'wifi-iface', {
        'device': radio,
        'mode': 'sta',
        'network': clientNetwork,
        'ssid': bss.ssid,
        'encryption': enc,
        if (enc != 'none') 'key': password,
      }),
      if (network.byId(clientNetwork) == null) const UciAdd('network', 'interface', {'proto': 'dhcp'}, name: clientNetwork),
    ];
    final nets = wanZone.list('network');
    if (!nets.contains(clientNetwork)) ops.add(UciSet('firewall', wanZone.id, {'network': [...nets, clientNetwork]}));
    return PlanReady(ChangePlan(
      title: 'Join "${bss.ssid}"?',
      lines: [
        ChangeLine('Network', 'None', bss.ssid),
        ChangeLine('Security', '', bss.security),
        ChangeLine('Radio channel', '', bss.channel?.toString() ?? 'unchanged'),
      ],
      ops: ops,
      longWait: true,
      note:
          'The router connects to "${bss.ssid}" and uses it for internet. Its own Wi-Fi on this band moves to channel ${bss.channel ?? 'the same'}, '
          'so devices may drop off for a moment. If the app cannot reach the router afterwards, the router undoes this within 2 minutes.',
    ));
  }

  /// [section] identifies the link on screen; the delete itself removes client links only (mode sta).
  static PlanResult disconnect(String section, String ssid, UciConfig firewall, UciConfig network) {
    final ops = <UciOp>[
      const UciDeleteWhere('wireless', 'wifi-iface', {'mode': 'sta'}),
      if (network.byId(clientNetwork) != null) const UciDelete('network', clientNetwork),
    ];
    final z = firewall.ofType('zone').firstWhereOrNull((z) => z.list('network').contains(clientNetwork));
    if (z != null) {
      ops.add(UciSet('firewall', z.id, {'network': z.list('network').where((n) => n != clientNetwork).toList()}));
    }
    return PlanReady(ChangePlan(
      title: 'Disconnect from "$ssid"?',
      lines: [ChangeLine('Network', ssid, 'None')],
      ops: ops,
      longWait: true,
      note: 'The router stops using "$ssid". If that was its only internet, it has none until it is connected again.',
    ));
  }
}

List<T> _stableSortBy<T>(List<T> list, Comparable Function(T) key) {
  final indexed = [for (var i = 0; i < list.length; i++) (i, list[i])];
  indexed.sort((a, b) {
    final c = key(a.$2).compareTo(key(b.$2));
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) e.$2];
}

