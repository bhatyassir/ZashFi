import 'dart:convert';

import '../../core/util/json.dart';
import '../../ui/theme/tokens.dart';
import '../home/home_models.dart';
import '../home/home_parsers.dart';
import '../toolkit/temperature.dart';
import 'bandwidth_meter.dart';
import 'feature_changes.dart';
import 'feature_models.dart';
import 'phase3.dart';
import 'phase4.dart';
import 'router_changes.dart';
import 'router_reader.dart';
import 'wifi_radio.dart';

// Lenient JSON readers, as the Kotlin mappers: numbers inside strings count, "1"/"true" are true.
String? _str(Object? v) => contentOf(v);
double _num(Object? v) => v is num ? v.toDouble() : (v is String ? double.tryParse(v) ?? 0.0 : 0.0);
double? _numOrNull(Object? v) => v is num ? v.toDouble() : (v is String ? double.tryParse(v) : null);
bool? _bool(Object? v) {
  if (v == null) return null;
  if (v is bool) return v;
  final c = contentOf(v);
  return c == '1' || c == 'true';
}

List<String> _strings(Object? v) {
  if (v is List) return v.mapNotNull(_str);
  final c = contentOf(v);
  return c == null ? const [] : [c];
}

JsonMap? _parseJson(String? s) {
  if (s == null) return null;
  try {
    return asObj(jsonDecode(s));
  } catch (_) {
    return null;
  }
}

/// A Wi-Fi network (access point or client link) from `luci-rpc getWirelessDevices`. The key is never read.
class WifiIface {
  const WifiIface({
    required this.radio,
    required this.band,
    required this.ssid,
    required this.mode,
    required this.encryption,
    required this.hidden,
    required this.disabled,
    required this.isolate,
    required this.networks,
    required this.ifname,
    required this.stations,
    this.section,
    this.macfilter,
    this.maclist = const [],
  });
  final String radio, band, ssid, mode, encryption;

  /// Who may join: 'allow', 'deny' or null / 'disable' (everyone), and the listed devices.
  final String? macfilter;
  final List<String> maclist;
  final bool hidden, disabled, isolate;
  final List<String> networks;
  final String? ifname;
  final int? stations;

  /// UCI section name of this network (for example "default_radio0"), used for on/off changes.
  final String? section;
}

class WifiRadioState {
  const WifiRadioState({
    required this.id,
    required this.band,
    required this.up,
    required this.disabled,
    required this.channel,
    required this.htmode,
    required this.country,
    required this.txpower,
  });
  final String id, band;
  final bool up, disabled;
  final String channel, htmode, country;
  final String? txpower;
}

class _DeviceUsage {
  const _DeviceUsage(this.mac, this.ip, this.rx, this.tx);
  final String mac, ip;
  final int rx, tx;
  int get total => rx + tx;
}

/// Pure functions that turn router replies into [FeatureView]s. READ-ONLY and secret-free:
/// Wi-Fi keys, VPN private keys and ISP/DDNS passwords are never put into a view.
class FeatureMappers {
  FeatureMappers._();

  static const _on = ViewPill('On', PillTone.ok);
  static const _off = ViewPill('Off', PillTone.off);
  static ViewPill _onOff(bool b) => b ? _on : _off;
  static String _yesNo(bool b) => b ? 'Yes' : 'No';
  static String _orNotSet(String? s) => (s == null || s.trim().isEmpty) ? 'Not set' : s;

  static String protoLabel(String? proto) => switch (proto?.toLowerCase()) {
        'dhcp' => 'Automatic (DHCP)',
        'static' => 'Static IP',
        'pppoe' => 'PPPoE',
        'dhcpv6' => 'Automatic (DHCPv6)',
        'wireguard' => 'WireGuard',
        'none' || null || '' => 'Not used',
        _ => proto!,
      };

  static String encryptionLabel(String? enc) {
    if (enc == null) return 'Not set';
    final base = enc.toLowerCase().substringBefore('+');
    return switch (base) {
      'none' => 'Open (no password)',
      'owe' => 'Enhanced open',
      'psk' => 'WPA',
      'psk2' => 'WPA2',
      'psk-mixed' => 'WPA/WPA2',
      'sae' => 'WPA3',
      'sae-mixed' => 'WPA2/WPA3',
      'wpa' || 'wpa2' || 'wpa3' || 'wpa-mixed' || 'wpa2-mixed' => 'Enterprise (${base.toUpperCase()})',
      _ => base.startsWith('wep') ? 'WEP (insecure)' : base,
    };
  }

  static String bandLabel(String? band) => switch (band?.toLowerCase()) {
        '2g' => '2.4 GHz',
        '5g' => '5 GHz',
        '6g' => '6 GHz',
        '60g' => '60 GHz',
        _ => 'Wi-Fi',
      };

  static String _bytes(int n) => HomeParsers.formatBytes(n);

  // ------------------------------------------------------------------ Wi-Fi

  static (List<WifiRadioState>, List<WifiIface>) parseWireless(JsonMap reply) {
    final radios = <WifiRadioState>[];
    final ifaces = <WifiIface>[];
    for (final MapEntry(key: id, value: element) in reply.entries) {
      final radio = asObj(element);
      if (radio == null) continue;
      final cfg = asObj(radio['config']);
      final band = bandLabel(_str(cfg?['band']));
      final firstIwinfo = asObj(asObj(asArr(radio['interfaces'])?.firstOrNull)?['iwinfo']);
      radios.add(WifiRadioState(
        id: id,
        band: band,
        up: _bool(radio['up']) == true,
        disabled: _bool(radio['disabled']) == true || _bool(cfg?['disabled']) == true,
        channel: _str(firstIwinfo?['channel']) ?? _str(cfg?['channel']) ?? 'auto',
        htmode: _str(cfg?['htmode']) ?? '',
        country: _str(cfg?['country']) ?? '',
        txpower: _str(firstIwinfo?['txpower']),
      ));
      for (final ie in asArr(radio['interfaces']) ?? const []) {
        final iface = asObj(ie);
        final ic = asObj(iface?['config']);
        if (iface == null || ic == null) continue;
        ifaces.add(WifiIface(
          radio: id,
          band: band,
          ssid: _str(ic['ssid']) ?? '',
          mode: _str(ic['mode']) ?? 'ap',
          encryption: encryptionLabel(_str(ic['encryption'])),
          hidden: _bool(ic['hidden']) == true,
          disabled: _bool(ic['disabled']) == true,
          isolate: _bool(ic['isolate']) == true,
          networks: _strings(ic['network']),
          ifname: _str(iface['ifname']),
          stations: asArr(iface['stations'])?.length,
          section: _str(iface['section']),
          macfilter: _str(ic['macfilter']),
          maclist: _strings(ic['maclist']),
        ));
      }
    }
    return (radios, ifaces);
  }

  static bool isGuest(WifiIface i) =>
      i.networks.any((n) => n.startsWith('guest')) || i.ssid.toLowerCase().contains('guest');

  /// [radioInfos]: channel / width / power choices per radio, from iwinfo freqlist and txpowerlist.
  static FeatureView wireless(JsonMap reply, [List<RadioInfo> radioInfos = const []]) {
    final (radios, ifaces) = parseWireless(reply);
    if (radios.isEmpty) {
      return const FeatureView(summary: 'This router has no Wi-Fi radios.', pill: ViewPill('Wired only', PillTone.off));
    }
    final main = ifaces.where((i) => i.mode == 'ap' && !isGuest(i)).toList();
    RadioInfo? infoFor(String id) => radioInfos.firstWhereOrNull((r) => r.id == id);
    final sections = radios.map((r) {
      final nets = main.where((n) => n.radio == r.id).toList();
      final radioOn = !r.disabled && r.up;
      // One editable network per band gets its change form inside the band's card.
      final editable = nets.singleWhereOrNull((n) => n.section != null);
      final info = infoFor(r.id);
      return ViewSection(
        r.band,
        [
          if (nets.isEmpty) ViewRow('No network on this band', pill: _onOff(radioOn)),
          for (final n in nets)
            ViewRow(
              n.ssid.nullIfBlank ?? 'Unnamed network',
              sub: [n.encryption.nullIfBlank, if (n.hidden) 'Hidden name'].whereType<String>().join(' · '),
              pill: _onOff(radioOn && !n.disabled),
            ),
          ViewRow('Channel', value: r.channel, mono: true, detail: true),
          if (r.htmode.isNotBlank) ViewRow('Channel width', value: r.htmode, mono: true, detail: true),
          if (r.country.isNotBlank) ViewRow('Country', value: r.country, mono: true, detail: true),
          if (r.txpower != null) ViewRow('Transmit power', value: '${r.txpower} dBm', mono: true, detail: true),
        ],
        form: editable == null ? null : _wifiForm(editable),
        moreForms: [if (info != null) _radioForm(info)],
      );
    }).toList();
    final on = radios.where((r) => !r.disabled && r.up).length;
    final networks = ifaces.where((i) => i.mode == 'ap').mapNotNull((net) {
      final key = WifiNetworkKey.from(net.radio, net.section, net.ifname);
      if (key == null) return null;
      final radio = radios.firstWhere((r) => r.id == net.radio);
      final name = net.ssid.nullIfBlank ?? 'Unnamed network';
      final info = infoFor(net.radio);
      return WifiNetworkDetail(
        key: key,
        name: name,
        band: net.band,
        view: FeatureView(
          summary: [net.band, net.encryption].where((s) => s.isNotBlank).join(' · '),
          pill: _onOff(!net.disabled && !radio.disabled && radio.up),
          sections: [
            ViewSection(
              'Network settings',
              [
                ViewRow('Channel', value: radio.channel, mono: true),
                if (radio.htmode.isNotBlank) ViewRow('Channel width', value: radio.htmode, mono: true),
                if (radio.country.isNotBlank) ViewRow('Country', value: radio.country, mono: true),
                if (radio.txpower != null) ViewRow('Transmit power', value: '${radio.txpower} dBm', mono: true),
              ],
              form: net.section == null ? null : _wifiForm(net),
              moreForms: [if (info != null) _radioForm(info)],
            )
          ],
        ),
        channel: radio.channel,
        security: net.encryption,
        enabled: !net.disabled,
        macfilter: net.macfilter,
        maclist: net.maclist,
      );
    });
    // A band with several networks (rare) keeps their forms in the folded "Changes" list.
    final leftover = main
        .where((n) => n.section != null && main.where((m) => m.radio == n.radio && m.section != null).length > 1)
        .toList();
    final ssids = <String>[];
    for (final m in main) {
      if (!ssids.contains(m.ssid)) ssids.add(m.ssid);
    }
    return FeatureView(
      summary: ssids.join(', ').nullIfBlank ?? 'No Wi-Fi network set up',
      pill: ViewPill('$on of ${radios.length} radios on', on > 0 ? PillTone.ok : PillTone.off),
      sections: sections,
      note: 'Wi-Fi passwords are never shown or kept by the app.',
      forms: [for (final l in leftover) _wifiForm(l, 'Change ${l.ssid} (${l.band})')],
      wifiNetworks: networks,
    );
  }

  static FeatureForm _radioForm(RadioInfo r) => FeatureForm(
        'Channel, width and power',
        [
          FormField('channel', 'Channel', initial: r.channel, hint: ['auto', ...r.channels.map((c) => '$c')].join(', ')),
          FormField('width', 'Width', initial: r.htmode, hint: WifiRadio.widthChoices(r).join(', ')),
          FormField('country', 'Country (two letters)', initial: r.country),
          FormField('power', 'Transmit power (dBm)',
              initial: r.txpower ?? 'default', hint: ['default', ...r.powers.map((p) => '$p')].join(', ')),
        ],
        'Save radio',
        (v) => WifiRadio.radioSettings(r, v['channel'] ?? '', v['width'] ?? '', v['country'] ?? '', v['power'] ?? ''),
      );

  static FeatureForm _wifiForm(WifiIface n, [String title = 'Change name or password']) => FeatureForm(
        title,
        [
          FormField('ssid', 'Network name', initial: n.ssid),
          const FormField('key', 'New password (leave empty to keep)', secret: true),
        ],
        'Save Wi-Fi',
        (v) => FeatureChanges.wifiNetwork(n.section!, n.ssid, v['ssid'] ?? '', v['key'] ?? '', n.encryption),
      );

  static FeatureView guest(JsonMap reply) {
    final guests = parseWireless(reply).$2.where((i) => i.mode == 'ap' && isGuest(i)).toList();
    if (guests.isEmpty) {
      return const FeatureView(
        summary: 'No guest network yet. Visitors can get internet without your main password once one is created.',
        pill: _off,
      );
    }
    final anyOn = guests.any((g) => !g.disabled);
    return FeatureView(
      summary: 'Internet for visitors, kept apart from your devices.',
      pill: _onOff(anyOn),
      sections: [
        for (final g in guests)
          ViewSection(g.band, [
            ViewRow(
              'Network name',
              value: g.ssid,
              pill: g.section == null ? _onOff(!g.disabled) : null,
              toggle: g.section != null ? !g.disabled : null,
              onToggle: g.section == null ? null : () => FeatureChanges.guestEnabled(g.section!, g.ssid, g.disabled),
            ),
            ViewRow('Security', value: g.encryption),
            ViewRow('Devices kept apart', value: _yesNo(g.isolate)),
          ])
      ],
    );
  }

  /// With [firewall] and [network] read, each client link gets a "Disconnect" action.
  static FeatureView extendWifi(JsonMap reply, [UciConfig? firewall, UciConfig? network]) {
    final sta = parseWireless(reply).$2.where((i) => i.mode == 'sta').toList();
    if (sta.isEmpty) {
      return const FeatureView(summary: 'This router is not connected to another Wi-Fi network.', pill: _off);
    }
    return FeatureView(
      summary: 'This router takes its internet from another Wi-Fi network.',
      pill: _on,
      sections: [
        ViewSection('Connected to', [
          for (final it in sta)
            ViewRow(
              it.ssid.nullIfBlank ?? 'Unknown network',
              value: it.band,
              sub: it.encryption,
              pill: _onOff(!it.disabled),
              extra: (firewall != null && network != null && it.section != null)
                  ? RowAction('Disconnect', () => WifiRadio.disconnect(it.section!, it.ssid, firewall, network))
                  : null,
            )
        ])
      ],
    );
  }

  /// `untangled.mesh` comes from UnTangled's own package; its reply shape is UNVERIFIED.
  static FeatureView mesh(JsonMap? info, JsonMap? status, JsonMap? nodes) {
    const keys = {'dawn', 'umdns', 'wpad_mesh', 'version', 'role', 'backhaul', 'mesh_id', 'roaming'};
    List<ViewRow> flat(JsonMap? o) => (o ?? const {}).entries.mapNotNull((e) {
          if (!keys.contains(e.key) || e.value is Map || e.value is List) return null;
          final s = contentOf(e.value) ?? (e.value == null ? 'null' : null);
          if (s == null) return null;
          return ViewRow(e.key.replaceAll('_', ' ').capitalize(), value: s, mono: true);
        });
    final nodeList = asArr(nodes?.values.firstWhereOrNull((v) => v is List));
    final nodeRows = (nodeList ?? const []).mapNotNull((n) {
      final o = asObj(n);
      if (o == null) return null;
      return ViewRow(_str(o['name']) ?? _str(o['hostname']) ?? 'Router',
          value: _str(o['role']) ?? '', sub: _str(o['ip']) ?? _str(o['addr']), mono: true);
    });
    return FeatureView(
      summary: 'One Wi-Fi name across several routers, with devices moving between them.',
      pill: nodeRows.isNotEmpty ? ViewPill('${nodeRows.length} routers', PillTone.ok) : null,
      sections: [
        ViewSection('This router', [...flat(info), ...flat(status)], emptyText: 'No mesh details reported.'),
        ViewSection('Routers in this mesh', nodeRows, emptyText: 'Only this router.'),
      ],
    );
  }

  // ------------------------------------------------------------- Internet and network

  static FeatureView wan(UciConfig network, JsonMap? dump) {
    final wan = network.byId('wan');
    final live = dump == null ? null : HomeParsers.parseWan(dump);
    final proto = wan?.opt('proto');
    final customDns = wan?.list('dns') ?? const <String>[];
    final rows = [
      ViewRow('Connection type', value: protoLabel(proto)),
      if (proto == 'static') ...[
        ViewRow('IP address', value: _orNotSet(wan?.opt('ipaddr')), mono: true),
        ViewRow('Subnet mask', value: _orNotSet(wan?.opt('netmask')), mono: true),
        ViewRow('Gateway', value: _orNotSet(wan?.opt('gateway')), mono: true),
      ],
      if (proto == 'pppoe')
        ViewRow('User name',
            value: (wan?.opt('username')).isNullOrBlank ? 'Not set' : 'Set', sub: 'Password never shown'),
      ViewRow('DNS servers',
          value: (wan?.flag('peerdns', true) != false && customDns.isEmpty)
              ? 'From your internet provider'
              : customDns.join(', '),
          mono: customDns.isNotEmpty),
    ];
    final status = live == null
        ? null
        : ViewSection('Right now', [
            ViewRow('Status',
                pill: live.up ? const ViewPill('Online', PillTone.ok) : const ViewPill('Offline', PillTone.bad)),
            if (live.ipv4 != null) ViewRow('Address', value: live.ipv4!, mono: true),
            if (live.gateway != null) ViewRow('Gateway', value: live.gateway!, mono: true),
            if (live.uptimeSec > 0) ViewRow('Connected for', value: HomeParsers.formatUptime(live.uptimeSec)),
          ]);
    final current = proto ?? 'dhcp';
    return FeatureView(
      summary: 'How the router connects to your internet provider.',
      pill: live == null
          ? null
          : (live.up ? const ViewPill('Online', PillTone.ok) : const ViewPill('Offline', PillTone.bad)),
      sections: [if (status != null) status, ViewSection('Settings', rows)],
      forms: wan == null
          ? const []
          : [
              FeatureForm(
                'Change the internet connection',
                [
                  FormField('proto', 'Type: dhcp, static or pppoe', initial: current),
                  FormField('ip', 'Address (static only)', initial: wan.opt('ipaddr') ?? ''),
                  FormField('mask', 'Subnet mask (static only)', initial: wan.opt('netmask') ?? '255.255.255.0'),
                  FormField('gw', 'Gateway (static only)', initial: wan.opt('gateway') ?? ''),
                  FormField('dns', 'DNS servers (empty = from provider)', initial: wan.list('dns').join(' ')),
                  FormField('user', 'PPPoE user name (pppoe only)', initial: wan.opt('username') ?? ''),
                  const FormField('pass', 'PPPoE password (pppoe only; empty keeps it)', secret: true),
                ],
                'Save internet settings',
                (v) => FeatureChanges.wan(current, v['proto'] ?? '', v['ip'] ?? '', v['mask'] ?? '', v['gw'] ?? '',
                    v['dns'] ?? '', v['user'] ?? '', v['pass'] ?? ''),
              )
            ],
    );
  }

  static UciSection? _lanPool(UciConfig? dhcp) =>
      dhcp?.sections.firstWhereOrNull((s) => s.type == 'dhcp' && (s.opt('interface') == 'lan' || s.id == 'lan'));

  static FeatureView lan(UciConfig network, UciConfig? dhcp) {
    final lan = network.byId('lan');
    final raw = lan?.opt('ipaddr') ?? '';
    final ip = raw.substringBefore('/');
    final prefix = int.tryParse(raw.substringAfter('/', ''));
    final mask = prefix != null ? prefixToMask(prefix) : (lan?.opt('netmask') ?? '255.255.255.0');
    final pool = _lanPool(dhcp);
    final dhcpOn = pool != null && !pool.flag('ignore');
    final start = pool?.opt('start') ?? '100';
    final limit = pool?.opt('limit') ?? '150';
    return FeatureView(
      summary: 'Your home network address and the addresses handed out to devices.',
      pill: ViewPill(ip.nullIfBlank ?? 'Not set', PillTone.off),
      sections: [
        ViewSection('Router on your network', [
          ViewRow('Router address', value: _orNotSet(ip), mono: true),
          ViewRow('Subnet mask', value: mask, mono: true),
        ]),
        ViewSection('Handing out addresses (DHCP)', [
          ViewRow('DHCP', pill: _onOff(dhcpOn)),
          if (dhcpOn) ...[
            ViewRow('First address', value: '.$start', mono: true),
            ViewRow('How many', value: limit),
            ViewRow('Lease time', value: pool.opt('leasetime') ?? '12h', mono: true),
          ],
          ViewRow('Devices with a fixed address', value: '${dhcp?.ofType('host').length ?? 0}'),
        ]),
      ],
      forms: (pool != null && dhcpOn)
          ? [
              FeatureForm(
                'Address pool',
                [
                  FormField('start', 'First address (.n)', initial: start, numeric: true),
                  FormField('limit', 'How many', initial: limit, numeric: true),
                  FormField('lease', 'Lease time (30m, 12h, 2d)', initial: pool.opt('leasetime') ?? '12h'),
                ],
                'Save pool',
                (v) => FeatureChanges.dhcpPool(pool.id, v['start'] ?? '', v['limit'] ?? '', v['lease'] ?? ''),
              )
            ]
          : const [],
    );
  }

  static String prefixToMask(int prefix) {
    final p = prefix.clamp(0, 32);
    final bits = p == 0 ? 0 : (0xFFFFFFFF << (32 - p)) & 0xFFFFFFFF;
    return [24, 16, 8, 0].map((s) => ((bits >> s) & 0xFF).toString()).join('.');
  }

  static FeatureView ipv6(UciConfig network, UciConfig? dhcp, JsonMap? dump) {
    final wan6 = network.byId('wan6');
    final wanOn = wan6 != null && !wan6.flag('disabled') && wan6.opt('proto') != 'none';
    final pool = _lanPool(dhcp);
    final mode = pool?.opt('ra') ?? pool?.opt('dhcpv6') ?? 'server';
    final p = asObj(asArr((asArr(dump?['interface']) ?? const [])
            .mapNotNull(asObj)
            .firstWhereOrNull((i) => _str(i['interface']) == 'wan6')?['ipv6-prefix'])
        ?.firstOrNull);
    final prefix = p == null ? null : '${_str(p['address'])}/${_str(p['mask'])}';
    return FeatureView(
      summary: 'The newer internet addresses, if your provider offers them.',
      pill: _onOff(wanOn),
      sections: [
        ViewSection('IPv6', [
          wan6 != null
              ? ViewRow('From your provider', toggle: wanOn, onToggle: () => FeatureChanges.ipv6Enabled(!wanOn))
              : ViewRow('From your provider', pill: _onOff(wanOn)),
          if (prefix != null) ViewRow('Prefix', value: prefix, mono: true),
          ViewRow('For your devices',
              value: switch (mode) {
                'server' => 'Router hands out addresses',
                'relay' => 'Passed through from provider',
                'disabled' => 'Off',
                _ => mode,
              }),
          ViewRow('Share size', value: _lan6Assign(network), mono: true),
        ])
      ],
    );
  }

  static String _lan6Assign(UciConfig network) {
    final a = network.byId('lan')?.opt('ip6assign');
    return a == null ? 'Not set' : '/$a';
  }

  static FeatureView dualWan(UciConfig mwan3, UciConfig? network) {
    final ifaces = mwan3.ofType('interface');
    final enabled = ifaces.where((s) => s.flag('enabled')).toList();
    final members = mwan3.ofType('member');
    final policies = mwan3.ofType('policy');
    return FeatureView(
      summary: 'Two internet connections: one takes over when the other fails, or both share the load.',
      pill: enabled.length >= 2 ? const ViewPill('Active', PillTone.ok) : const ViewPill('Not set up', PillTone.off),
      sections: [
        ViewSection(
            'Connections',
            [
              for (final s in ifaces)
                ViewRow(s.id, value: protoLabel(network?.byId(s.id)?.opt('proto')), pill: _onOff(s.flag('enabled')))
            ],
            emptyText: 'No connections set up.'),
        ViewSection(
            'Rules',
            [
              for (final m in members)
                ViewRow(m.id,
                    value:
                        '${m.opt('interface') ?? '?'} · priority ${m.opt('metric') ?? '1'} · weight ${m.opt('weight') ?? '1'}',
                    mono: true),
              for (final p in policies) ViewRow('Policy ${p.id}', value: p.list('use_member').join(', '), mono: true),
            ],
            emptyText: 'No rules.'),
      ],
    );
  }

  static FeatureView ddns(UciConfig ddns) {
    final services = ddns.ofType('service');
    return FeatureView(
      summary: 'A name that keeps pointing at your home even when your internet address changes.',
      pill: services.any((s) => s.flag('enabled')) ? _on : _off,
      sections: [
        ViewSection(
            'Names',
            [
              for (final s in services)
                () {
                  final host = _orNotSet(s.opt('lookup_host') ?? s.opt('domain'));
                  final enabled = s.flag('enabled');
                  return ViewRow(host,
                      value: s.opt('service_name') ?? 'Custom',
                      sub: 'Password never shown',
                      mono: true,
                      toggle: enabled,
                      onToggle: () => FeatureChanges.ddnsEnabled(s.id, host, !enabled));
                }()
            ],
            emptyText: 'No dynamic DNS name set up.')
      ],
    );
  }

  // ------------------------------------------------------------------ Protection

  static FeatureView firewall(UciConfig fw) {
    final zones = fw.ofType('zone');
    final forwards = fw.ofType('forwarding');
    final rules = fw.ofType('rule');
    final zoneForms = [
      for (final z in zones)
        FeatureForm(
          'Change zone ${z.opt('name') ?? z.id}',
          [
            FormField('input', 'Into the router (ACCEPT, REJECT, DROP)', initial: z.opt('input') ?? 'ACCEPT'),
            FormField('output', 'From the router', initial: z.opt('output') ?? 'ACCEPT'),
            FormField('forward', 'Through the router', initial: z.opt('forward') ?? 'REJECT'),
            FormField('masq', 'Masquerading (yes or no)', initial: z.flag('masq') ? 'yes' : 'no'),
          ],
          'Save zone',
          (v) => Phase4.zoneEdit(z, v['input'] ?? '', v['output'] ?? '', v['forward'] ?? '', v['masq'] ?? ''),
        )
    ];
    final zoneNames = zones.mapNotNull((z) => z.opt('name'));
    return FeatureView(
      summary: 'Which parts of your network may talk to each other and to the internet.',
      pill: ViewPill('${zones.length} zones', PillTone.off),
      sections: [
        ViewSection(
          'Zones',
          [
            for (final z in zones)
              ViewRow(
                z.opt('name') ?? z.id,
                value:
                    'in ${(z.opt('input') ?? 'ACCEPT').toLowerCase()} · out ${(z.opt('output') ?? 'ACCEPT').toLowerCase()} · forward ${(z.opt('forward') ?? 'REJECT').toLowerCase()}',
                sub: z.list('network').join(', ').nullIfBlank,
                pill: z.flag('masq') ? const ViewPill('NAT', PillTone.off) : null,
              )
          ],
          moreForms: zoneForms,
        ),
        ViewSection('Allowed paths',
            [for (final f in forwards) ViewRow('${f.opt('src') ?? '?'} → ${f.opt('dest') ?? '?'}', pill: _on)],
            emptyText: 'None.'),
        ViewSection(
            'Traffic rules',
            [
              for (final r in rules)
                () {
                  final name = r.opt('name') ?? 'Unnamed rule';
                  final enabled = r.flag('enabled', true);
                  return ViewRow(
                    name,
                    value:
                        '${r.opt('src') ?? 'router'} → ${r.opt('dest') ?? 'router'}: ${(r.opt('target') ?? '?').toLowerCase()}',
                    sub: [
                      r.list('proto').join('/').nullIfBlank,
                      if (r.opt('dest_port') != null) 'port ${r.opt('dest_port')}',
                    ].whereType<String>().join(' · ').nullIfBlank,
                    toggle: enabled,
                    onToggle: () => Phase4.ruleEnabled(r.id, name, !enabled),
                    extra: RowAction('Remove', () => Phase4.removeRule(r.id, name)),
                  );
                }()
            ],
            emptyText: 'No traffic rules.'),
      ],
      forms: [
        FeatureForm(
          'Add a traffic rule',
          [
            const FormField('name', 'Name'),
            FormField('src', 'From zone', hint: zoneNames.join(', ')),
            const FormField('dest', 'To zone (empty = the router itself)'),
            const FormField('proto', 'Protocol', initial: 'tcp udp', hint: 'tcp, udp, icmp, all'),
            const FormField('dest_port', 'Port (optional)', hint: '22 or 8000-8100'),
            const FormField('target', 'Action', initial: 'REJECT', hint: 'ACCEPT, REJECT, DROP'),
          ],
          'Add rule',
          (v) => Phase4.addRule(v, zoneNames.toSet()),
        )
      ],
    );
  }

  /// Static IPv4 routes (network `route` sections, as LuCI's routes page).
  static FeatureView routes(UciConfig network) {
    final routes = network.ofType('route');
    final ifaces = network.ofType('interface').map((i) => i.id).where((i) => i != 'loopback').toSet();
    return FeatureView(
      summary: 'Extra paths to networks reached through another router or VPN.',
      pill: ViewPill('${routes.length} routes', routes.isEmpty ? PillTone.off : PillTone.ok),
      sections: [
        ViewSection(
            'Routes',
            [
              for (final r in routes)
                () {
                  final target = r.opt('target') ?? '?';
                  final iface = r.opt('interface') ?? '?';
                  final on = !r.flag('disabled');
                  return ViewRow(target,
                      value: 'via ${r.opt('gateway') ?? 'interface'} on $iface',
                      mono: true,
                      sub: r.opt('metric') == null ? null : 'metric ${r.opt('metric')}',
                      toggle: on,
                      onToggle: () => Phase4.routeEnabled(r.id, target, !on),
                      extra: RowAction('Remove', () => Phase4.removeRoute(iface, target)));
                }()
            ],
            emptyText: 'No static routes.')
      ],
      forms: [
        FeatureForm(
          'Add a route',
          [
            FormField('interface', 'Interface', hint: ifaces.join(', ')),
            const FormField('target', 'Network (address/bits)', hint: '10.8.0.0/24'),
            const FormField('gateway', 'Gateway (optional)', hint: '192.168.1.2'),
            const FormField('metric', 'Metric (optional)', numeric: true),
          ],
          'Add route',
          (v) => Phase4.addRoute(v['interface'] ?? '', v['target'] ?? '', v['gateway'] ?? '', v['metric'] ?? '', ifaces),
        )
      ],
    );
  }

  static bool _isDmzLike(UciSection s) {
    final name = s.opt('name');
    return name == 'DMZ' || name == 'dmz' || s.id == 'dmz' || (s.opt('proto') == 'all' && s.opt('src_dport') == null);
  }

  static FeatureView portForwarding(UciConfig fw, [String routerIp = '']) {
    final rules = fw
        .ofType('redirect')
        .where((r) =>
            (r.opt('target') ?? 'DNAT').toUpperCase() == 'DNAT' && !_isDmzLike(r) && r.opt('src_dport') != null)
        .toList();
    return FeatureView(
      summary: 'Lets something on the internet reach one device in your home on one port.',
      pill: ViewPill(
          '${rules.where((r) => r.flag('enabled', true)).length} on', rules.isEmpty ? PillTone.off : PillTone.warn),
      sections: [
        ViewSection(
            'Open ports',
            [
              for (final r in rules)
                () {
                  final name = r.opt('name') ?? 'Unnamed';
                  final enabled = r.flag('enabled', true);
                  return ViewRow(
                    name,
                    value:
                        '${r.list('proto').join('/').nullIfBlank ?? 'tcp/udp'} ${r.opt('src_dport')} → ${r.opt('dest_ip') ?? '?'}${r.opt('dest_port') == null ? '' : ':${r.opt('dest_port')}'}',
                    mono: true,
                    toggle: enabled,
                    onToggle: () => FeatureChanges.redirectEnabled(r.id, name, !enabled),
                    extra: RowAction('Remove', () => FeatureChanges.removeRedirect(r.id, name)),
                  );
                }()
            ],
            emptyText: 'No ports are open to the internet.')
      ],
      forms: [
        FeatureForm(
          'Open a port',
          const [
            FormField('name', 'Name', hint: 'Camera'),
            FormField('port', 'Outside port', hint: '8443 or 6000-6010'),
            FormField('ip', 'Device address', hint: '192.168.1.70', pick: PickKind.deviceIp),
            FormField('dport', 'Port on the device (optional)', hint: 'Same as outside port'),
            FormField('proto', 'Protocol: tcp, udp or both', initial: 'both', choices: ['tcp', 'udp', 'both']),
          ],
          'Open port',
          (v) => FeatureChanges.addPortForward(
              v['name'] ?? '', v['port'] ?? '', v['ip'] ?? '', v['dport'] ?? '', v['proto'] ?? '', routerIp),
        )
      ],
    );
  }

  static FeatureView dmz(UciConfig fw, [String routerIp = '']) {
    final rule = fw
        .ofType('redirect')
        .firstWhereOrNull((r) => r.opt('name') == 'DMZ' || r.opt('name') == 'dmz' || r.id == 'dmz');
    final on = rule != null && rule.flag('enabled', true);
    return FeatureView(
      summary: 'Sends everything from the internet to one device. Risky: that device is fully exposed.',
      pill: on ? const ViewPill('On', PillTone.bad) : _off,
      sections: [
        ViewSection('DMZ', [
          ViewRow('Exposed device',
              value: on ? _orNotSet(rule.opt('dest_ip')) : 'None',
              mono: on,
              extra: rule != null ? RowAction('Turn off', () => FeatureChanges.dmzOff(rule.id)) : null)
        ])
      ],
      forms: [
        FeatureForm(
          on ? 'Expose a different device' : 'Expose one device',
          [
            FormField('ip', 'Device address',
                initial: rule?.opt('dest_ip') ?? '', hint: '192.168.1.9', pick: PickKind.deviceIp)
          ],
          'Expose device',
          (v) => FeatureChanges.setDmz(rule?.id, v['ip'] ?? '', routerIp),
        )
      ],
    );
  }

  static FeatureView upnp(UciConfig upnpd) {
    final g = upnpd.ofType('upnpd').firstOrNull;
    final on = g != null && (g.flag('enabled') || g.flag('enable_upnp'));
    return FeatureView(
      summary: 'Lets games and apps open ports on their own.',
      pill: _onOff(on),
      sections: [
        ViewSection('UPnP', [
          g != null
              ? ViewRow('UPnP', toggle: on, onToggle: () => FeatureChanges.upnpEnabled(g.id, !on))
              : const ViewRow('UPnP', value: 'Not set up', pill: _off),
          ViewRow('Secure mode',
              value: _yesNo(g?.flag('secure_mode', true) ?? true), sub: 'Apps may only open ports to themselves'),
        ])
      ],
    );
  }

  static FeatureView parental(UciConfig fw, Map<String, String> nameByMac) {
    final rules = fw.ofType('rule').where((r) => (r.opt('name') ?? '').startsWith('Parental')).toList();
    return FeatureView(
      summary: 'Internet paused or limited to set hours for chosen devices.',
      pill: ViewPill('${rules.where((r) => r.flag('enabled', true)).length} active',
          rules.isEmpty ? PillTone.off : PillTone.ok),
      sections: [
        ViewSection(
            'Schedules',
            [
              for (final r in rules)
                () {
                  final mac = (r.opt('src_mac') ?? '').toUpperCase();
                  final scheduled =
                      r.opt('start_time') != null || r.opt('stop_time') != null || r.list('weekdays').isNotEmpty;
                  final enabled = r.flag('enabled', true);
                  final mode = !enabled
                      ? const ViewPill('Off', PillTone.off)
                      : scheduled
                          ? const ViewPill('Scheduled', PillTone.ok)
                          : const ViewPill('Paused', PillTone.warn);
                  final label = nameByMac[mac] ?? mac.nullIfBlank ?? 'Device';
                  return ViewRow(
                    label,
                    value: scheduled
                        ? '${r.list('weekdays').join(' ').nullIfBlank ?? 'Every day'} · ${r.opt('start_time') ?? '?'}–${r.opt('stop_time') ?? '?'}'
                        : 'No internet',
                    sub: [mode.text, mac].where((s) => s.isNotBlank).join(' · '),
                    toggle: enabled,
                    onToggle: () => FeatureChanges.parentalEnabled(r.id, label, !enabled),
                    extra: RowAction('Remove', () => FeatureChanges.removeParental(r.id, label)),
                  );
                }()
            ],
            emptyText: 'No device has a schedule.')
      ],
      forms: [
        FeatureForm(
          'Pause a device now',
          const [
            FormField('device', 'Device name or hardware address', hint: 'As shown in Devices', pick: PickKind.deviceMac)
          ],
          'Pause internet',
          (v) => FeatureChanges.parentalPause(v['device'] ?? '', nameByMac),
        ),
        FeatureForm(
          'Block on a schedule',
          const [
            FormField('device', 'Device name or hardware address', hint: 'As shown in Devices', pick: PickKind.deviceMac),
            FormField('days', 'Days (empty = every day)',
                hint: 'Mon Tue Wed Thu Fri', choices: FeatureChanges.days, multi: true),
            FormField('from', 'From', initial: '21:30'),
            FormField('to', 'To', initial: '06:30'),
          ],
          'Save schedule',
          (v) => FeatureChanges.parentalSchedule(v['device'] ?? '', v['days'] ?? '', v['from'] ?? '', v['to'] ?? '', nameByMac),
        ),
      ],
    );
  }

  /// adblock / banip packages: installed when their config can be read.
  static FeatureView protection(UciConfig? adblock, UciConfig? banip, bool adGuardConfigured) {
    ViewRow row(String label, UciConfig? cfg, String type, String option, PlanResult Function(String, bool) plan) {
      if (cfg == null) return ViewRow(label, value: 'Not installed', pill: const ViewPill('Not installed', PillTone.off));
      final g = cfg.ofType(type).firstOrNull;
      if (g == null) return ViewRow(label, value: 'Not set up', pill: _off);
      final enabled = g.flag(option);
      return ViewRow(label, toggle: enabled, onToggle: () => plan(g.id, !enabled));
    }

    return FeatureView(
      summary: 'Safety switches for everyone on your network.',
      sections: [
        ViewSection('Protection', [
          row('Block ads and trackers (adblock)', adblock, 'adblock', 'adb_enabled', FeatureChanges.adblockEnabled),
          row('Block dangerous sites (banIP)', banip, 'banip', 'ban_enabled', FeatureChanges.banipEnabled),
          ViewRow('AdGuard Home',
              value: adGuardConfigured ? 'Open it under More' : 'Set up under More',
              pill: const ViewPill('Separate', PillTone.off)),
        ])
      ],
    );
  }

  // ------------------------------------------------------------------------ VPN

  /// With [wg] (`luci.wireguard getWgInstances`) the screen also lists live peers.
  static FeatureView vpn(UciConfig network, UciConfig? openvpn, [JsonMap? wg, int nowSeconds = 0]) {
    final base = _vpnBase(network, openvpn);
    final peers = wg == null ? const <ViewRow>[] : WireGuardPeers.rows(wg, nowSeconds);
    return peers.isEmpty ? base : base.copyWith(sections: [...base.sections, ViewSection('WireGuard peers now', peers)]);
  }

  static FeatureView _vpnBase(UciConfig network, UciConfig? openvpn) {
    final wg = network.ofType('interface').where((i) => i.opt('proto') == 'wireguard').toList();
    final wgSections = [
      for (final w in wg)
        () {
          final peers = network.ofType('wireguard_${w.id}');
          final on = !w.flag('disabled');
          return ViewSection('WireGuard · ${w.id}', [
            ViewRow('Status', toggle: on, onToggle: () => FeatureChanges.wireguardEnabled(w.id, !on)),
            ViewRow('Addresses', value: w.list('addresses').join(', ').nullIfBlank ?? 'Not set', mono: true),
            if (w.opt('listen_port') != null) ViewRow('Listens on port', value: w.opt('listen_port')!, mono: true),
            const ViewRow('Private key', value: 'Hidden', sub: 'Keys are never shown'),
            for (final p in peers)
              ViewRow(
                p.opt('description') ?? 'Peer',
                value: p.opt('endpoint_host') == null
                    ? 'Connects to this router'
                    : '${p.opt('endpoint_host')}:${p.opt('endpoint_port') ?? '51820'}',
                sub: p.list('allowed_ips').join(', ').nullIfBlank,
                mono: true,
              ),
          ]);
        }()
    ];
    final ovpn = openvpn?.sections.where((s) => s.type == 'openvpn').toList() ?? const <UciSection>[];
    final ovpnSection = ViewSection(
        'OpenVPN',
        [
          for (final o in ovpn)
            () {
              final role = (o.flag('client') || o.opt('config') != null)
                  ? 'Client'
                  : (o.opt('server') != null || o.opt('server_bridge') != null)
                      ? 'Server'
                      : 'Unknown';
              final enabled = o.flag('enabled', true);
              final name = o.opt('name') ?? o.id;
              return ViewRow(name,
                  value: role, toggle: enabled, onToggle: () => FeatureChanges.openvpnEnabled(o.id, name, !enabled));
            }()
        ],
        emptyText: openvpn == null ? 'OpenVPN is not installed.' : 'No OpenVPN profiles.');
    return FeatureView(
      summary: 'Private tunnels into your home network, or out to another network.',
      pill: ViewPill('${wg.length + ovpn.length} set up', (wg.isEmpty && ovpn.isEmpty) ? PillTone.off : PillTone.ok),
      sections: [
        ...(wgSections.isEmpty ? [const ViewSection('WireGuard', [], emptyText: 'No WireGuard tunnel.')] : wgSections),
        ovpnSection,
      ],
    );
  }

  /// `tailscale status --json` fields: BackendState, Self, Peer, CurrentTailnet.
  static FeatureView tailscale(String? stdout) {
    final json = _parseJson(stdout);
    if (json == null) {
      return const FeatureView(
          summary: 'Tailscale did not report a status.', pill: ViewPill('Unknown', PillTone.off));
    }
    final state = _str(json['BackendState']) ?? 'Unknown';
    final self = asObj(json['Self']);
    final peers = (asObj(json['Peer'])?.values ?? const []).mapNotNull(asObj);
    final connected = state.toLowerCase() == 'running';
    final tailnet = _str(asObj(json['CurrentTailnet'])?['Name']);
    return FeatureView(
      summary: 'A private network that reaches your home from anywhere.',
      pill: connected ? const ViewPill('Connected', PillTone.ok) : ViewPill(state, PillTone.warn),
      sections: [
        ViewSection('This router', [
          ViewRow('Name', value: _str(self?['HostName']) ?? 'Unknown'),
          ViewRow('Tailscale address', value: _strings(self?['TailscaleIPs']).firstOrNull ?? 'None', mono: true),
          if (tailnet != null) ViewRow('Network', value: tailnet),
        ]),
        ViewSection(
            'Machines',
            [
              for (final p in peers)
                ViewRow(
                  _str(p['HostName']) ?? 'Machine',
                  value: _strings(p['TailscaleIPs']).firstOrNull ?? '',
                  sub: _str(p['OS']),
                  mono: true,
                  pill: _bool(p['Online']) == true
                      ? const ViewPill('Online', PillTone.ok)
                      : const ViewPill('Offline', PillTone.off),
                )
            ],
            emptyText: 'No other machines.'),
      ],
    );
  }

  // ------------------------------------------------------------ Speed and usage

  static FeatureView qos(UciConfig sqm) {
    final queues = sqm.ofType('queue');
    String mbps(String? kbit) {
      final v = double.tryParse(kbit ?? '');
      return v == null ? 'Not set' : '${(v / 1000).toStringAsFixed(0)} Mbps';
    }

    String mbpsText(String? kbit) {
      final v = double.tryParse(kbit ?? '');
      return v == null ? '' : (v / 1000).toStringAsFixed(0);
    }

    final q0 = queues.firstOrNull;
    return FeatureView(
      summary: 'Keeps calls and games smooth when the line is busy.',
      pill: _onOff(queues.any((q) => q.flag('enabled'))),
      sections: queues.isEmpty
          ? const [ViewSection('Smart Queue', [], emptyText: 'No queue set up.')]
          : [
              for (final q in queues)
                () {
                  final enabled = q.flag('enabled');
                  return ViewSection('Smart Queue · ${q.opt('interface') ?? q.id}', [
                    ViewRow('Status', toggle: enabled, onToggle: () => FeatureChanges.qosEnabled(q.id, !enabled)),
                    ViewRow('Download limit', value: mbps(q.opt('download'))),
                    ViewRow('Upload limit', value: mbps(q.opt('upload'))),
                    ViewRow('Method', value: q.opt('script') ?? 'piece_of_cake.qos', mono: true),
                  ]);
                }()
            ],
      forms: q0 == null
          ? const []
          : [
              FeatureForm(
                'Speed limits',
                [
                  FormField('down', 'Download limit (Mbps)', initial: mbpsText(q0.opt('download')), numeric: true),
                  FormField('up', 'Upload limit (Mbps)', initial: mbpsText(q0.opt('upload')), numeric: true),
                ],
                'Save limits',
                (v) => FeatureChanges.qos(q0.id, true, v['down'] ?? '', v['up'] ?? ''),
              )
            ],
    );
  }

  /// Totals since boot per network device (`network.device status` → statistics).
  static FeatureView traffic(JsonMap deviceStatus, String? wanDevice) {
    final devs = deviceStatus.entries.mapNotNull((e) {
      final st = asObj(asObj(e.value)?['statistics']);
      if (st == null) return null;
      return (e.key, _num(st['rx_bytes']).toInt(), _num(st['tx_bytes']).toInt());
    }).where((d) => d.$2 + d.$3 > 0).toList();
    _stableSortDesc(devs, (d) => d.$2 + d.$3);
    final wan = devs.firstWhereOrNull((d) => d.$1 == wanDevice);
    return FeatureView(
      summary: 'Data through each network port since the router started.',
      pill: wan == null ? null : ViewPill(_bytes(wan.$2 + wan.$3), PillTone.off),
      sections: [
        ViewSection(
            'Interfaces',
            [
              for (final d in devs)
                ViewRow(d.$1,
                    value: _bytes(d.$2 + d.$3),
                    sub: '↓ ${_bytes(d.$2)} · ↑ ${_bytes(d.$3)}',
                    mono: true,
                    pill: d.$1 == wanDevice ? const ViewPill('Internet', PillTone.ok) : null)
            ],
            emptyText: 'No traffic counters reported.')
      ],
      note: 'Live speed is on Home.',
    );
  }

  /// A home-network IPv4 address (RFC 1918) or an IPv6 unique-local / link-local one.
  /// Two readings of the router's open connections, each with its byte count for both directions
  /// (LuCI's Realtime > Connections data). The growth of each connection, summed per home device,
  /// is that device's speed. A connection first seen in [second] counts in full.
  static FeatureView bandwidth(JsonMap first, JsonMap second, double seconds, HostIndex hosts) {
    Map<String, (String, int)>? conns(JsonMap o) {
      final entries = asArr(o['result']);
      if (entries == null) return null;
      final out = <String, (String, int)>{};
      for (final entry in entries) {
        final c = asObj(entry);
        if (c == null) return null;
        final src = _str(c['src']);
        if (src == null) return null;
        final b = c['bytes'];
        final bytes = b is num ? b.toInt() : (b is String ? int.tryParse(b) : null);
        if (bytes == null || bytes < 0) return null;
        final key = [c['layer3'], c['layer4'], src, c['sport'], c['dst'], c['dport']].map((x) => _str(x) ?? 'null').join('|');
        out[key] = (src, bytes);
      }
      return out;
    }

    final before = conns(first), after = conns(second);
    if (before == null || after == null) return bandwidthUnavailable();
    // LuCI starts at zero even when the router has no byte counters.
    if (!before.values.any((v) => v.$2 > 0) && !after.values.any((v) => v.$2 > 0)) return bandwidthUnavailable();
    // Counted per device: by its hardware address when the router knows it, so a device's IPv4
    // and IPv6 connections add up; else by its address.
    final perDevice = <String, int>{};
    final connCount = <String, int>{};
    final labels = <String, (String, String)>{}; // key -> (name, address shown)
    for (final MapEntry(:key, value: (src, bytes)) in after.entries) {
      if (!hosts.isDevice(src)) continue;
      final h = hosts.host(src);
      final id = h?.mac ?? h?.addresses.firstWhereOrNull((a) => a.contains('.')) ?? src;
      final shown = h?.addresses.firstWhereOrNull((a) => a.contains('.')) ?? src;
      labels.putIfAbsent(id, () => (h?.name ?? shown, shown));
      final grown = bytes - (before[key]?.$2 ?? 0);
      connCount[id] = (connCount[id] ?? 0) + 1;
      if (grown > 0) perDevice[id] = (perDevice[id] ?? 0) + grown;
    }
    final secs = seconds < 0.1 ? 0.1 : seconds;
    final list = [for (final id in connCount.keys) (id, (perDevice[id] ?? 0) / secs, connCount[id] ?? 0)];
    _stableSortDesc(list, (t) => t.$2);
    final rows = [
      for (final (id, rate, n) in list)
        ViewRow(labels[id]!.$1,
            value: RealtimeStats.rateText(rate),
            sub: [if (labels[id]!.$1 != labels[id]!.$2) labels[id]!.$2, n == 1 ? '1 connection' : '$n connections'].join(' · '),
            mono: true)
    ];
    final busy = rows.where((r) => r.value != RealtimeStats.rateText(0)).length;
    return FeatureView(
      summary: 'Combined speed of each device. Separate download and upload readings are unavailable.',
      pill: ViewPill(busy == 1 ? '1 busy' : '$busy busy', busy > 0 ? PillTone.ok : PillTone.off),
      sections: [ViewSection('Devices now', rows, emptyText: 'No device has an open internet connection right now.')],
      // Keyed by hardware address (upper case) when known, else by IPv4 or IPv6 address.
      combinedTraffic: {for (final id in connCount.keys) id: (perDevice[id] ?? 0) / secs},
    );
  }

  static FeatureView bandwidthUnavailable() => const FeatureView(
        summary: 'Traffic data unavailable',
        note: 'The router isn’t providing usable traffic counters. The app will keep checking.',
      );

  /// Live download and upload per device (see [BandwidthMeter]).
  static FeatureView liveUsage(Usage usage, Map<String, List<(double, double)>> history,
      [Map<String, List<TrafficSample>> timedHistory = const {}]) {
    final busy = usage.devices.where((d) => d.downBytesPerSec + d.upBytesPerSec >= 1000).length;
    return FeatureView(
      summary:
          "Live download and upload of every device, from the router's open connections. Updates every 2 seconds.",
      pill: ViewPill(busy == 1 ? '1 busy' : '$busy busy', busy > 0 ? PillTone.ok : PillTone.off),
      sections: [
        ViewSection(
            'Devices now',
            [
              for (final d in usage.devices)
                ViewRow(d.name,
                    value: '↓ ${RealtimeStats.rateText(d.downBytesPerSec)}  ↑ ${RealtimeStats.rateText(d.upBytesPerSec)}',
                    sub: d.address,
                    mono: true)
            ],
            emptyText: 'No device has an open internet connection right now.')
      ],
      bandwidth: BandwidthPicture(
          usage.devices, usage.totalDownBytesPerSec, usage.totalUpBytesPerSec, history, timedHistory),
    );
  }

  static String _two(int n) => n.toString().padLeft(2, '0');

  /// vnstat 2 JSON and nlbwmon JSON. Either may be missing: that part says "not installed".
  static FeatureView usage(String? vnstatOut, String? nlbwOut, String? wanDevice, Map<String, String> nameByMac) {
    final sections = <ViewSection>[];
    ViewPill? pill;
    final vn = _parseJson(vnstatOut);
    if (vn == null) {
      sections.add(const ViewSection('Internet usage', [], emptyText: 'Needs the vnstat package on the router.'));
    } else {
      final ifaces = (asArr(vn['interfaces']) ?? const []).mapNotNull(asObj);
      final pick = ifaces.firstWhereOrNull((i) => _str(i['name']) == wanDevice) ??
          ifaces.firstWhereOrNull((i) => _str(i['name']) != 'lo');
      final t = asObj(pick?['traffic']);
      final days = (asArr(t?['day'] ?? t?['days']) ?? const []).mapNotNull(asObj);
      final months = (asArr(t?['month'] ?? t?['months']) ?? const []).mapNotNull(asObj);
      String label(JsonMap o, bool withDay) {
        final d = asObj(o['date']) ?? o;
        final m = _num(d['month']).toInt();
        return withDay ? '${_two(_num(d['day']).toInt())}/${_two(m)}' : '${_num(d['year']).toInt()}-${_two(m)}';
      }

      int total(JsonMap o) => _num(o['rx']).toInt() + _num(o['tx']).toInt();
      final today = days.lastOrNull;
      final month = months.lastOrNull;
      if (today != null) pill = ViewPill('Today ${_bytes(total(today))}', PillTone.off);
      ViewRow line(String l, JsonMap it) => ViewRow(l,
          value: _bytes(total(it)),
          sub: '↓ ${_bytes(_num(it['rx']).toInt())} · ↑ ${_bytes(_num(it['tx']).toInt())}',
          mono: true);
      sections.add(ViewSection('Internet usage · ${_str(pick?['name']) ?? '?'}', [
        if (today != null) line('Today', today),
        if (month != null) line('This month', month),
      ]));
      sections.add(ViewSection(
          'Last days',
          [for (final d in days.takeLastN(7).reversed) ViewRow(label(d, true), value: _bytes(total(d)), mono: true)],
          emptyText: 'No daily history yet.'));
    }
    final data = _parseDeviceUsage(nlbwOut);
    if (data == null) {
      sections.add(const ViewSection('By device', [], emptyText: 'Needs the nlbwmon package on the router.'));
    } else {
      final rows = data.where((r) => r.total > 0).toList();
      _stableSortDesc(rows, (r) => r.total);
      sections.add(ViewSection(
          'By device',
          [
            for (final row in rows.take(15))
              ViewRow(nameByMac[row.mac] ?? row.ip.nullIfBlank ?? row.mac,
                  value: _bytes(row.total), sub: '${row.ip} · ↓ ${_bytes(row.rx)} · ↑ ${_bytes(row.tx)}', mono: true)
          ],
          emptyText: 'No per-device data yet.'));
    }
    final totals = <String, int>{};
    for (final row in data ?? const <_DeviceUsage>[]) {
      if (!_deviceMac.hasMatch(row.mac)) continue;
      totals[row.mac] = (totals[row.mac] ?? 0) + row.total;
    }
    return FeatureView(
        summary: 'How much data your internet and your devices have used.',
        pill: pill,
        sections: sections,
        deviceTotals: totals);
  }

  static final _deviceMac = RegExp(r'^[0-9A-F]{2}(:[0-9A-F]{2}){5}$');

  static List<_DeviceUsage>? _parseDeviceUsage(String? output) {
    final report = _parseJson(output);
    if (report == null) return null;
    final columns = _strings(report['columns']);
    final rx = columns.indexOf('rx_bytes'), tx = columns.indexOf('tx_bytes');
    if (rx < 0 || tx < 0) return null;
    final mac = columns.indexOf('mac'), ip = columns.indexOf('ip');
    int? n(Object? v) => v is num ? v.toInt() : (v is String ? int.tryParse(v) : null);
    return (asArr(report['data']) ?? const []).mapNotNull((entry) {
      final row = asArr(entry);
      if (row == null) return null;
      final received = n(row.getOrNull(rx)), sent = n(row.getOrNull(tx));
      if (received == null || received < 0 || sent == null || sent < 0) return null;
      return _DeviceUsage((_str(row.getOrNull(mac)) ?? '').toUpperCase(), _str(row.getOrNull(ip)) ?? '', received, sent);
    });
  }

  // --------------------------------------------------------------------- System

  /// [zones]: `luci getTimezones` (zone name to time-zone string) for the time zone form.
  static FeatureView admin(UciConfig system, UciConfig? uhttpd, [Map<String, String>? zones]) {
    final s = system.ofType('system').firstOrNull;
    final main = uhttpd?.byId('main');
    return FeatureView(
      summary: "The router's name, clock and how its web pages are served.",
      sections: [
        ViewSection('Router', [
          ViewRow('Name', value: s?.opt('hostname') ?? 'OpenWrt'),
          ViewRow('Time zone', value: s?.opt('zonename') ?? s?.opt('timezone') ?? 'UTC'),
          const ViewRow('Admin password', value: 'Hidden', sub: 'Never shown'),
        ]),
        ViewSection(
            'Web pages',
            [
              if (main != null) ...[
                ViewRow('HTTP', value: main.list('listen_http').join(', ').nullIfBlank ?? 'Off', mono: true),
                ViewRow('HTTPS', value: main.list('listen_https').join(', ').nullIfBlank ?? 'Off', mono: true),
                ViewRow('Send HTTP to HTTPS', value: _yesNo(main.flag('redirect_https'))),
              ]
            ],
            emptyText: 'Web server settings not readable.'),
      ],
      forms: [
        if (s != null) ...[
          FeatureForm(
            'Rename the router',
            [FormField('name', 'Router name', initial: s.opt('hostname') ?? 'OpenWrt')],
            'Save name',
            (v) => FeatureChanges.hostname(s.id, s.opt('hostname') ?? 'OpenWrt', v['name'] ?? ''),
          ),
          if (zones != null && zones.isNotEmpty)
            FeatureForm(
              'Change the time zone',
              [
                FormField('zone', 'Time zone',
                    initial: s.opt('zonename') ?? 'UTC', hint: 'Region/City, for example Asia/Kolkata')
              ],
              'Save time zone',
              (v) => Phase4.timeZone(s.id, s.opt('zonename'), v['zone'] ?? '', zones),
            ),
        ],
        FeatureForm(
          'Change the router password',
          const [
            FormField('new', 'New password', secret: true),
            FormField('repeat', 'New password again', secret: true),
            FormField('confirm', 'Type CHANGE to confirm'),
          ],
          'Change password',
          (v) => Phase4.password(v['new'] ?? '', v['repeat'] ?? '', v['confirm'] ?? ''),
        ),
        FeatureForm('Restart the router', const [FormField('confirm', 'Type RESTART to confirm')], 'Restart',
            (v) => Phase4.reboot(v['confirm'] ?? '')),
      ],
    );
  }

  static const _notable = [
    'luci', 'untangled', 'untangled-full', 'adguardhome', 'tailscale', 'vnstat', 'nlbwmon', 'sqm-scripts', 'mwan3', //
    'ddns-scripts', 'miniupnpd', 'etherwake', 'wireguard-tools', 'openvpn-openssl', 'adblock', 'banip', 'minidlna',
    'ksmbd-server',
  ];

  /// Package names from `apk list -I` or `opkg list-installed` ("name - 1.2").
  static List<String> parsePackages(String output) {
    final out = <String>[];
    for (final line in output.split('\n')) {
      final l = line.trim();
      if (l.isEmpty) continue;
      String name;
      if (l.contains(' - ')) {
        name = l.substringBefore(' - ').trim();
      } else {
        final token = l.substringBefore(' ');
        name = RegExp(r'^(.+?)-\d').firstMatch(token)?.group(1) ?? token;
      }
      if (!out.contains(name)) out.add(name);
    }
    return out;
  }

  static FeatureView software(String? output) {
    if (output == null) {
      return const FeatureView(
          summary: 'The router did not list its packages.', pill: ViewPill('Unknown', PillTone.off));
    }
    final names = parsePackages(output).toSet();
    return FeatureView(
      summary: 'Programs installed on the router.',
      pill: ViewPill('${names.length} packages', PillTone.off),
      sections: [
        ViewSection('Useful extras', [
          for (final n in _notable)
            ViewRow(n,
                pill: names.contains(n)
                    ? const ViewPill('Installed', PillTone.ok)
                    : const ViewPill('Not installed', PillTone.off))
        ])
      ],
    );
  }

  static const _levels = ['emerg', 'alert', 'crit', 'err', 'warning', 'notice', 'info', 'debug'];

  /// `system info` load values shown divided by 65536 (SI_LOAD_SHIFT 16).
  static String loadText(List<double> loads) => loads.take(3).map((l) => (l / 65536).toStringAsFixed(2)).join(' · ');

  static String uptimeText(int seconds) {
    final d = seconds ~/ 86400, h = (seconds % 86400) ~/ 3600, m = (seconds % 3600) ~/ 60;
    if (d > 0) return '$d d $h h';
    if (h > 0) return '$h h $m min';
    return '$m min';
  }

  static int _pct(double used, double total) => total <= 0 ? 0 : (used / total * 100).round();
  static int _mb(double bytes) => (bytes / 1048576).round();

  static ViewPill _tempPill(TempLevel l) => switch (l) {
        TempLevel.normal => const ViewPill('Normal', PillTone.ok),
        TempLevel.warm => const ViewPill('Warm', PillTone.warn),
        TempLevel.hot => const ViewPill('Hot', PillTone.bad),
      };

  static FeatureView health(JsonMap info, int? cpuPct, [RouterTemperature temp = RouterTemperature.none]) {
    final mem = asObj(info['memory']);
    final memTotal = _num(mem?['total']);
    final memAvail = _numOrNull(mem?['available']) ?? _num(mem?['free']);
    final memUsed = (memTotal - memAvail) < 0 ? 0.0 : memTotal - memAvail;
    final memPct = _pct(memUsed, memTotal);

    (int, String)? storage(String key) {
      final o = asObj(info[key]);
      if (o == null) return null;
      final total = _num(o['total']);
      if (total <= 0) return null;
      final used = _num(o['used']);
      return (_pct(used, total), '${_mb(used * 1024)} MB of ${_mb(total * 1024)} MB in use');
    }

    final root = storage('root');
    final tmp = storage('tmp');
    final swapObj = asObj(info['swap']);
    final swapTotal = _num(swapObj?['total']);
    final swap = (swapObj == null || swapTotal <= 0) ? null : _pct(swapTotal - _num(swapObj['free']), swapTotal);
    ViewPill? bar(int p) => p >= 90
        ? const ViewPill('High', PillTone.bad)
        : p >= 75
            ? const ViewPill('Busy', PillTone.warn)
            : null;
    final load = asArr(info['load']);
    final rows = [
      ViewRow('Processor',
          value: cpuPct == null ? 'Measuring...' : '$cpuPct%',
          sub: 'Share of time the processor is busy',
          pill: cpuPct == null ? null : bar(cpuPct)),
      ViewRow('Memory', value: '$memPct%', sub: '${_mb(memUsed)} MB of ${_mb(memTotal)} MB in use', pill: bar(memPct)),
      if (root != null) ViewRow('Storage', value: '${root.$1}%', sub: root.$2, pill: bar(root.$1)),
      ViewRow('Running for', value: uptimeText(_num(info['uptime']).toInt())),
      if (load != null)
        ViewRow('Load (1, 5, 15 min)', value: loadText(load.map(_num).toList()), mono: true, detail: true),
      if (tmp != null) ViewRow('Temporary files', value: '${tmp.$1}%', sub: tmp.$2, detail: true),
      if (swap != null) ViewRow('Swap', value: '$swap%', detail: true),
    ];
    final low = memPct >= 90 || (root?.$1 ?? 0) >= 90;
    final hottest = temp.hottest;
    final level = temp.level;
    final tempRows = [
      if (hottest != null && level != null)
        ViewRow('Temperature', value: Temperatures.text(hottest.celsius), sub: temp.advice, pill: _tempPill(level)),
      if (temp.sensors.length > 1)
        for (final s in temp.sensors) ViewRow(s.label, value: Temperatures.text(s.celsius), mono: true, detail: true),
    ];
    final hot = level == TempLevel.hot;
    return FeatureView(
      summary: 'How hard the router is working. Updates every few seconds while open.',
      pill: hot
          ? const ViewPill('Too hot', PillTone.bad)
          : low
              ? const ViewPill('Running low', PillTone.warn)
              : const ViewPill('Healthy', PillTone.ok),
      sections: [
        ViewSection('Now', rows),
        if (tempRows.isNotEmpty) ViewSection('Temperature', tempRows),
      ],
      note: low ? 'Memory or storage is nearly full. Restarting the router or removing unused packages frees space.' : null,
    );
  }

  // ---------------------------------------------------------------- services

  /// `rc list` (rpcd rc.c): start/stop order, enabled always, running only for procd scripts.
  static FeatureView servicesFromReply(JsonMap reply) {
    final list = reply.entries.mapNotNull((e) {
      final o = asObj(e.value);
      if (o == null) return null;
      return RouterService(
          e.key, o.containsKey('start') ? _num(o['start']).toInt() : 999, _bool(o['enabled']) == true, _bool(o['running']));
    });
    list.sort((a, b) {
      final c = a.start.compareTo(b.start);
      return c != 0 ? c : a.name.compareTo(b.name);
    });
    return services(list);
  }

  static FeatureView services(List<RouterService> list) {
    final stopped = list.where((s) => s.enabled && s.running == false).length;
    final rows = [
      for (final s in list)
        ViewRow(
          s.name,
          // start/stop (switch), restart (button); both confirmed, one-shot.
          toggle: s.running,
          onToggle: s.running == null ? null : () => Phase4.serviceAction(s.name, s.running! ? 'stop' : 'start'),
          extra: RowAction('Restart', () => Phase4.serviceAction(s.name, 'restart')),
          sub: s.enabled ? 'Starts at boot' : 'Does not start at boot',
          pill: switch (s.running) {
            true => const ViewPill('Running', PillTone.ok),
            false => s.enabled ? const ViewPill('Stopped', PillTone.bad) : const ViewPill('Stopped', PillTone.off),
            null => null,
          },
        )
    ];
    return FeatureView(
      summary: '${list.length} services${stopped > 0 ? ', $stopped stopped that should run.' : ', all that should run are running.'}',
      pill: stopped > 0 ? ViewPill('$stopped stopped', PillTone.warn) : const ViewPill('All running', PillTone.ok),
      sections: [ViewSection('Services', rows, emptyText: 'The router reported no services.')],
      note:
          'Services the app or your network depend on (web server, RPC, network, DNS/DHCP, firewall) can be restarted but not stopped here. Services without a switch do not report whether they run.',
      forms: [
        FeatureForm(
          'Start at boot',
          const [FormField('name', 'Service name'), FormField('boot', 'yes or no', initial: 'yes')],
          'Save',
          (v) => switch ((v['boot'] ?? '').trim().toLowerCase()) {
            'yes' => Phase4.serviceAction((v['name'] ?? '').trim(), 'enable'),
            'no' => Phase4.serviceAction((v['name'] ?? '').trim(), 'disable'),
            _ => const PlanInvalid('Type yes or no.'),
          },
        )
      ],
      services: list,
    );
  }

  // ---------------------------------------------------------------- interfaces, kernel log

  static String? _addr(JsonMap i) {
    final a = (asArr(i['ipv4-address']) ?? const []).mapNotNull(asObj).firstOrNull;
    return a == null ? null : '${_str(a['address'])}/${_str(a['mask'])}';
  }

  /// `luci-rpc getNetworkDevices` (stats, flags, link) + `network.interface dump`. Loopback hidden.
  static FeatureView interfaces(JsonMap devices, JsonMap? dump) {
    final list = (asArr(dump?['interface']) ?? const [])
        .mapNotNull(asObj)
        .where((i) => _str(i['interface']) != 'loopback')
        .toList();
    final logical = [
      for (final i in list)
        () {
          final dev = _str(i['l3_device']) ?? _str(i['device']);
          final st = dev == null ? null : asObj(asObj(devices[dev])?['stats']);
          return ViewRow(
            _str(i['interface']) ?? '',
            value: protoLabel(_str(i['proto']) ?? ''),
            sub: [
              dev,
              _addr(i),
              if (st != null) '↓ ${bytesText(_num(st['rx_bytes']))} ↑ ${bytesText(_num(st['tx_bytes']))}',
            ].whereType<String>().join(' · '),
            pill: _onOff(_bool(i['up']) == true),
          );
        }()
    ];
    final ports = devices.entries.mapNotNull((e) {
      final d = asObj(e.value);
      final link = asObj(d?['link']);
      if (d == null || link == null) return null;
      if (_bool(asObj(d['flags'])?['loopback']) == true) return null;
      final carrier = _bool(link['carrier']) == true;
      final st = asObj(d['stats']);
      return ViewRow(
        _str(d['name']) ?? e.key,
        value: carrier ? '${_num(link['speed']).toInt()} Mb/s ${_str(link['duplex']) ?? ''}'.trim() : 'Unplugged',
        sub: st == null ? null : '↓ ${bytesText(_num(st['rx_bytes']))} ↑ ${bytesText(_num(st['tx_bytes']))}',
        pill: carrier ? _on : _off,
      );
    })
      ..sort((a, b) => a.label.compareTo(b.label));
    // A picture of the ports and links (same data as the rows above).
    final wanDevices = {
      for (final i in list.where((i) => (_str(i['interface']) ?? '').startsWith('wan')))
        ...[_str(i['device']), _str(i['l3_device'])].whereType<String>()
    };
    final wireless = RegExp(r'^(phy\d+-|wlan\d|wl\d|ath\d|ra\d|rai\d|apcli)');
    final virtual = RegExp(r'^(tailscale|wg|tun|tap|ppp|gre|ip6|sit|veth|ifb|docker|bond|vlan)');
    final picPorts = devices.entries.mapNotNull((e) {
      final d = asObj(e.value);
      if (d == null) return null;
      if (_bool(asObj(d['flags'])?['loopback']) == true) return null;
      final name = _str(d['name']) ?? e.key;
      if (name == 'lo') return null;
      final link = asObj(d['link']);
      final st = asObj(d['stats']);
      final kind = wanDevices.contains(name)
          ? PortKind.internet
          : name.startsWith('br-')
              ? PortKind.bridge
              : wireless.hasMatch(name)
                  ? PortKind.wireless
                  : (virtual.hasMatch(name) || name.contains('.'))
                      ? PortKind.other
                      : PortKind.lan;
      final rawSpeed = _num(link?['speed']).toInt();
      final speed = (rawSpeed > 0 && (kind == PortKind.internet || kind == PortKind.lan)) ? rawSpeed : null;
      return NetPort(
        name: name,
        kind: kind,
        connected: _bool(link?['carrier']) == true,
        speedMbps: speed,
        duplex: speed == null ? null : _str(link?['duplex']),
        rxBytes: _num(st?['rx_bytes']).toInt(),
        txBytes: _num(st?['tx_bytes']).toInt(),
      );
    })
      ..sort((a, b) {
        final c = a.kind.index.compareTo(b.kind.index);
        return c != 0 ? c : a.name.compareTo(b.name);
      });
    final picLinks = [
      for (final i in list)
        () {
          final dev = _str(i['l3_device']) ?? _str(i['device']);
          final st = dev == null ? null : asObj(asObj(devices[dev])?['stats']);
          final up = _num(i['uptime']).toInt();
          return NetLink(
            name: _str(i['interface']) ?? '',
            protocol: protoLabel(_str(i['proto']) ?? ''),
            up: _bool(i['up']) == true,
            device: dev,
            address: _addr(i),
            rxBytes: st == null ? null : _num(st['rx_bytes']).toInt(),
            txBytes: st == null ? null : _num(st['tx_bytes']).toInt(),
            uptimeSec: (i.containsKey('uptime') && up > 0) ? up : null,
          );
        }()
    ];
    return FeatureView(
      summary: '${logical.where((r) => r.pill == _on).length} of ${logical.length} interfaces up.',
      sections: [
        ViewSection('Interfaces', logical, emptyText: 'No interfaces reported.'),
        ViewSection('Ports', ports, emptyText: 'No ports reported.'),
      ],
      network: NetworkPicture(picLinks, picPorts),
    );
  }

  /// `dmesg -r` lines: <priority>[seconds] text. Newest first, last 200.
  static FeatureView kernelLog(String out) {
    final re = RegExp(r'^<(\d+)>\[\s*([0-9.]+)\]\s?(.*)$');
    final entries = out
        .split('\n')
        .mapNotNull((l) => re.firstMatch(l.trimRight()))
        .map((m) => (int.parse(m.group(1)!) & 7, double.tryParse(m.group(2)!) ?? 0.0, m.group(3)!))
        .toList()
        .takeLastN(200)
        .reversed
        .toList();
    final errors = entries.where((e) => e.$1 <= 3).length;
    String since(double s) {
      if (s < 60) return '${s.toStringAsFixed(1)} s after start';
      if (s < 3600) return '${s ~/ 60} min after start';
      return '${s ~/ 3600} h after start';
    }

    return FeatureView(
      summary: "Messages from the router's system core (drivers, Wi-Fi chips, storage).",
      pill: errors > 0 ? ViewPill('$errors errors', PillTone.warn) : const ViewPill('No errors', PillTone.ok),
      sections: [
        ViewSection(
            'Messages',
            [
              for (final (lvl, t, msg) in entries)
                ViewRow(msg,
                    sub: since(t),
                    mono: true,
                    pill: lvl <= 3
                        ? const ViewPill('Error', PillTone.bad)
                        : lvl == 4
                            ? const ViewPill('Warning', PillTone.warn)
                            : null)
            ],
            emptyText: 'No messages.')
      ],
    );
  }

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  /// "dd MMM HH:mm:ss" in the phone's time zone.
  static String logTime(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${_two(d.day)} ${_months[d.month - 1]} ${_two(d.hour)}:${_two(d.minute)}:${_two(d.second)}';
  }

  static FeatureView log(JsonMap? reply) {
    final entries = (asArr(reply?['log']) ?? const []).mapNotNull(asObj);
    final errors = entries.where((e) => _num(e['priority']).toInt() <= 3).length;
    return FeatureView(
      summary: "The router's recent messages, newest first.",
      pill: errors > 0 ? ViewPill('$errors errors', PillTone.bad) : const ViewPill('No errors', PillTone.ok),
      sections: [
        ViewSection(
            'Messages',
            [
              for (final e in entries.takeLastN(100).reversed)
                () {
                  final p = _num(e['priority']).toInt();
                  final t = _num(e['time']);
                  final ms = t > 1e11 ? t.toInt() : (t * 1000).toInt();
                  return ViewRow(_str(e['msg']) ?? '',
                      sub: logTime(ms),
                      mono: true,
                      pill: p <= 3
                          ? ViewPill(_levels.getOrNull(p) ?? 'err', PillTone.bad)
                          : p == 4
                              ? const ViewPill('warning', PillTone.warn)
                              : null);
                }()
            ],
            emptyText: 'No messages.')
      ],
    );
  }

  /// Health checks in plain words, from data the other screens already read.
  static FeatureView doctor(JsonMap? dump, JsonMap? info, JsonMap? wifi, JsonMap? logReply,
      [RouterTemperature temp = RouterTemperature.none]) {
    final rows = <ViewRow>[];
    final wan = dump == null ? null : HomeParsers.parseWan(dump);
    rows.add(wan == null
        ? const ViewRow('Internet', value: 'Could not read the internet status.', pill: ViewPill('Check', PillTone.warn))
        : !wan.up
            ? const ViewRow('Internet', value: 'The internet connection is down.', pill: ViewPill('Problem', PillTone.bad))
            : wan.ipv4 == null
                ? const ViewRow('Internet', value: 'Connected but no address yet.', pill: ViewPill('Problem', PillTone.bad))
                : const ViewRow('Internet', value: 'Connected.', pill: ViewPill('OK', PillTone.ok)));
    final mem = info == null ? null : HomeParsers.parseMemUsedPct(info);
    rows.add(mem == null
        ? const ViewRow('Memory', value: 'Could not read memory use.', pill: ViewPill('Check', PillTone.warn))
        : mem >= 90
            ? ViewRow('Memory', value: '$mem% used. Services may restart when busy.', pill: const ViewPill('High', PillTone.warn))
            : ViewRow('Memory', value: '$mem% used.', pill: const ViewPill('OK', PillTone.ok)));
    if (wifi == null) {
      rows.add(const ViewRow('Wi-Fi', value: 'Could not read the Wi-Fi status.', pill: ViewPill('Check', PillTone.warn)));
    } else {
      final radios = parseWireless(wifi).$1;
      if (radios.isEmpty) {
        rows.add(const ViewRow('Wi-Fi', value: 'No Wi-Fi radios (wired only).', pill: ViewPill('OK', PillTone.ok)));
      } else {
        final ok = radios.every((r) => r.up || r.disabled);
        rows.add(ViewRow('Wi-Fi',
            value: '${radios.where((r) => r.up).length} of ${radios.length} radios answering.',
            pill: ViewPill(ok ? 'OK' : 'Check', ok ? PillTone.ok : PillTone.warn)));
      }
    }
    if (temp.level case final level? when temp.hottest != null) {
      rows.add(ViewRow('Temperature',
          value: '${Temperatures.text(temp.hottest!.celsius)}. ${temp.advice}',
          pill: switch (level) {
            TempLevel.normal => const ViewPill('OK', PillTone.ok),
            TempLevel.warm => const ViewPill('Warm', PillTone.warn),
            TempLevel.hot => const ViewPill('Too hot', PillTone.bad),
          }));
    }
    final logList = asArr(logReply?['log']);
    final errors = logList?.where((e) => _num(asObj(e)?['priority']).toInt() <= 3).length;
    rows.add(errors == null
        ? const ViewRow('System log', value: 'Could not read the log.', pill: ViewPill('Check', PillTone.warn))
        : errors > 0
            ? ViewRow('System log', value: '$errors error messages recently.', pill: const ViewPill('Look', PillTone.warn))
            : const ViewRow('System log', value: 'No error messages recently.', pill: ViewPill('OK', PillTone.ok)));
    final problems = rows.where((r) => r.pill?.tone == PillTone.bad).length;
    return FeatureView(
      summary: 'A quick health check of the router.',
      pill: problems > 0 ? ViewPill('$problems problems', PillTone.bad) : const ViewPill('Healthy', PillTone.ok),
      sections: [ViewSection('Checks', rows)],
    );
  }

  static FeatureView usb(String? mounts, UciConfig? minidlna, UciConfig? ksmbd, UciConfig? samba4) {
    final drives = (mounts ?? '').split('\n').mapNotNull((l) {
      final parts = l.split(' ');
      if (parts.length < 3) return null;
      final dev = parts[0], mp = parts[1], fs = parts[2];
      if (!dev.startsWith('/dev/sd') && !dev.startsWith('/dev/mmcblk') && !mp.startsWith('/mnt')) return null;
      if (mp == '/' || mp.startsWith('/rom') || mp.startsWith('/overlay')) return null;
      return ViewRow(mp, value: fs, sub: dev, mono: true);
    });
    final dlna = minidlna?.ofType('minidlna').firstOrNull;
    final smb = (ksmbd ?? samba4)?.sections.firstWhereOrNull((s) => s.type == 'share');
    return FeatureView(
      summary: 'Drives plugged into the router, and sharing them on your network.',
      pill: ViewPill('${drives.length} drives', drives.isEmpty ? PillTone.off : PillTone.ok),
      sections: [
        ViewSection('Drives', drives, emptyText: 'No USB drive found.'),
        ViewSection('Sharing', [
          ViewRow('File sharing',
              value: smb?.opt('path') ?? ((ksmbd == null && samba4 == null) ? 'Not installed' : 'Off'),
              pill: smb != null ? _on : _off,
              mono: smb != null),
          if (dlna != null)
            () {
              final enabled = dlna.flag('enabled');
              return ViewRow('Media for TVs (DLNA)',
                  value: dlna.list('media_dir').firstOrNull ?? 'No folder set',
                  mono: true,
                  toggle: enabled,
                  onToggle: () => FeatureChanges.dlnaEnabled(dlna.id, !enabled));
            }()
          else
            ViewRow('Media for TVs (DLNA)', value: minidlna == null ? 'Not installed' : 'Off', pill: _off),
        ]),
      ],
    );
  }
}

/// Sorts largest first, keeping the original order for ties (like Kotlin's sortedByDescending).
void _stableSortDesc<T>(List<T> list, num Function(T) key) {
  final indexed = [for (var i = 0; i < list.length; i++) (i, list[i])];
  indexed.sort((a, b) {
    final c = key(b.$2).compareTo(key(a.$2));
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  for (var i = 0; i < list.length; i++) {
    list[i] = indexed[i].$2;
  }
}
