import 'dart:io';
import 'dart:typed_data';

import '../../core/util/json.dart';
import '../home/home_parsers.dart';
import '../router/bandwidth_meter.dart';
import '../router/feature_changes.dart';
import '../router/feature_models.dart';
import '../router/router_changes.dart';
import '../router/router_reader.dart';
import 'internet_timer.dart';

enum Connection {
  wifi24('Wi-Fi 2.4 GHz'),
  wifi5('Wi-Fi 5 GHz'),
  wifi6('Wi-Fi 6 GHz'),
  wifi('Wi-Fi'),
  /// On a cable port of its own (the router's bridge table shows one device on that port).
  wired('Cable'),

  /// Behind another router, access point or switch: several devices share its cable port.
  viaAccessPoint('Another router or switch'),

  /// Not on this router's Wi-Fi; the router cannot tell a cable from another access point.
  cableOrAccessPoint('Cable or another router'),
  unknown('Unknown');

  const Connection(this.label);
  final String label;
}

class DeviceNetwork {
  const DeviceNetwork(this.name, this.subnet, this.sourceZone);
  final String name, subnet;
  final String? sourceZone;
  String get key => '$name:$subnet';
  String get label => name == 'lan' ? 'LAN' : name;

  @override
  bool operator ==(Object other) =>
      other is DeviceNetwork && other.name == name && other.subnet == subnet && other.sourceZone == sourceZone;
  @override
  int get hashCode => Object.hash(name, subnet, sourceZone);
}

/// One device on the network, merged from DHCP leases, host hints, Wi-Fi clients, fixed
/// addresses and block rules.
class Device {
  const Device(this.mac, this.name, this.ip, this.online, this.connection, this.fixedIp, this._blocked,
      {this.reserveId, this.blockId, this.network, this.timer});
  final String mac, name, ip;
  final bool online;
  final Connection connection;
  final String? fixedIp;
  final bool _blocked;
  final InternetTimer? timer;
  bool get blocked => _blocked || timer?.expired == true;

  /// dhcp `host` section holding the fixed address / name, if any.
  final String? reserveId;

  /// firewall `rule` section blocking this device, if any.
  final String? blockId;
  final DeviceNetwork? network;

  Device copyWith({String? ip, String? fixedIp, DeviceNetwork? network, bool clearNetwork = false,
      bool? blocked, String? name, InternetTimer? timer, bool clearTimer = false}) =>
      Device(mac, name ?? this.name, ip ?? this.ip, online, connection, fixedIp ?? this.fixedIp, blocked ?? _blocked,
          reserveId: reserveId, blockId: blockId, network: clearNetwork ? null : (network ?? this.network),
          timer: clearTimer ? null : timer ?? this.timer);

  /// False when the router knows no name for it, so the list would only show an address.
  bool get hasName => name.trim().isNotEmpty && name != ip && name.toUpperCase() != mac.toUpperCase();

  /// Known only by an IPv6 link-local address (fe80::), usually a phone's private address or a
  /// device on another network; the router has no IPv4 address or lease for it.
  bool get onlyLinkLocal => ip.toLowerCase().startsWith('fe80:');

  /// This device's address when no other online device shares it.
  String? uniqueOnlineIp(List<Device> devices) =>
      (online && ip.isNotBlank && devices.where((d) => d.ip == ip).length == 1) ? ip : null;

  DeviceRate? splitTraffic(List<Device> devices, FeatureView? view) {
    final rates = view?.bandwidth?.devices ?? const <DeviceRate>[];
    final byMac = rates.firstWhereOrNull((r) => r.mac != null && r.mac!.toUpperCase() == mac.toUpperCase());
    if (byMac != null) return byMac;
    final current = uniqueOnlineIp(devices);
    return current == null ? null : rates.firstWhereOrNull((r) => r.mac == null && r.address == current);
  }

  /// Combined (download plus upload) speed when separate readings are unavailable: counted by
  /// hardware address, so IPv4 and IPv6 traffic add up, else by this device's own address.
  double? combinedRate(List<Device> devices, FeatureView? view) {
    final combined = view?.combinedTraffic;
    if (combined == null) return null;
    final ip = uniqueOnlineIp(devices);
    return combined[mac.toUpperCase()] ?? (ip == null ? null : combined[ip]);
  }
}

double? matchDeviceRate(Device device, List<Device> devices, FeatureView? view) {
  final split = device.splitTraffic(devices, view);
  if (split != null) return split.downBytesPerSec + split.upBytesPerSec;
  return device.combinedRate(devices, view);
}

class DeviceList {
  const DeviceList(this.devices, this.wifiKnown,
      {this.accessRules, this.wifiClients = const {}, this.recentMacs = const {}, this.zone});
  final String? zone;
  final List<Device> devices;
  final bool wifiKnown;
  final List<AccessRule>? accessRules;
  final Map<String, Set<String>> wifiClients;

  /// Hardware addresses (upper case) that answered the router in the last half minute or so,
  /// from its neighbour table. Catches idle devices on another access point.
  final Set<String> recentMacs;
  int get online => devices.where((d) => d.online).length;

  DeviceList copyWith(
          {List<Device>? devices, Map<String, Set<String>>? wifiClients, List<AccessRule>? accessRules, Set<String>? recentMacs}) =>
      DeviceList(devices ?? this.devices, wifiKnown,
          zone: zone,
          accessRules: accessRules ?? this.accessRules,
          wifiClients: wifiClients ?? this.wifiClients,
          recentMacs: recentMacs ?? this.recentMacs);
}

// ------------------------------------------------------------------ family tags and access rules

class FamilyTag {
  const FamilyTag(this.profileId, this.kind, this.label);
  final String profileId, kind, label;
  bool get isSchedule => kind.startsWith('schedule-');
  String ruleName() => 'ShaaziFi family $profileId $kind $label';

  static final _format = RegExp(r'^ShaaziFi family ([0-9a-f]{16}) (member|override|schedule-[0-9a-f]{16}) (.{1,40})$');
  static FamilyTag? parse(String name) {
    final m = _format.firstMatch(name);
    return m == null ? null : FamilyTag(m.group(1)!, m.group(2)!, m.group(3)!);
  }

  @override
  bool operator ==(Object other) =>
      other is FamilyTag && other.profileId == profileId && other.kind == kind && other.label == label;
  @override
  int get hashCode => Object.hash(profileId, kind, label);
}

class AccessRule {
  const AccessRule(this.id, this.mac, this.enabled,
      {this.days = '', this.from = '', this.until = '', this.family, this.sourceZone = 'lan'});
  final String id, mac;
  final bool enabled;
  final String days, from, until;
  final FamilyTag? family;
  final String sourceZone;

  bool get scheduled => days.isNotBlank || from.isNotBlank || until.isNotBlank;

  AccessRule copyWith({String? days, String? from, String? until, bool? enabled}) => AccessRule(id, mac, enabled ?? this.enabled,
      days: days ?? this.days, from: from ?? this.from, until: until ?? this.until, family: family, sourceZone: sourceZone);

  static final _macPattern = RegExp(r'^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$');
  static final _zone = RegExp(r'^[A-Za-z0-9_]{1,32}$');

  static List<AccessRule> parse(UciConfig firewall) => firewall.ofType('rule').mapNotNull(parseRule);

  static AccessRule? parseRule(UciSection section) {
    final name = section.opt('name') ?? '';
    final family = FamilyTag.parse(name);
    if (family == null && !name.startsWith('Parental:') && !name.startsWith('Block:')) return null;
    final src = section.opt('src');
    if (src == null) return null;
    if (src == 'wan' ||
        !_zone.hasMatch(src) ||
        (family == null && src != 'lan') ||
        section.opt('dest') != 'wan' ||
        section.opt('target') != 'REJECT') {
      return null;
    }
    final macs = section.list('src_mac');
    if (macs.length != 1 || !_macPattern.hasMatch(macs.single)) return null;
    final rule = AccessRule(section.id, macs.single.toUpperCase(), section.flag('enabled', true),
        days: section.list('weekdays').join(' '),
        from: section.opt('start_time') ?? '',
        until: section.opt('stop_time') ?? '',
        family: family,
        sourceZone: src);
    if (family != null && (family.isSchedule != rule.scheduled || section.opt('proto') != 'all')) return null;
    return rule;
  }
}

PlanResult allowInternetFor(Device device, List<AccessRule> rules, int minutes, String? zone, {DateTime? now}) {
  if (minutes < 1 || minutes > 10080) return const PlanInvalid('Choose between 1 minute and 7 days.');
  if (zone == null) return const PlanInvalid('Check the router time zone before setting a timer.');
  if ((device.network?.sourceZone ?? 'lan') != 'lan') return const PlanInvalid('Timers require the LAN zone.');
  final own = rules.where((r) => r.mac == device.mac && r.enabled && !r.scheduled);
  if (own.any((r) => r.family != null)) return const PlanInvalid('Resume the family profile first.');
  final end = (now ?? DateTime.now()).toUtc().add(Duration(minutes: minutes));
  final date = timerStamp(end, zone);
  if (date == null) return const PlanInvalid('Choose another cutoff. Check the router time zone and clock.');
  final values = timerValues(device.mac, date);
  if (!isTimerRule(values)) return const PlanInvalid('Check the device hardware address.');
  final timer = device.timer;
  return PlanReady(ChangePlan(
    title: 'Allow internet for ${device.name}?',
    lines: [
      if (own.isNotEmpty) const ChangeLine('Manual pause', 'On', 'Off'),
      ChangeLine('Automatic pause', timer == null ? '' : phoneCutoff(timer.end), phoneCutoff(end)),
    ],
    ops: [
      if (timer != null) UciDelete('firewall', timer.id),
      for (final rule in own) UciSet('firewall', rule.id, {'enabled': '0'}),
      UciAdd('firewall', 'rule', values),
    ],
    reloadFirewall: true,
    note: 'Requires OpenWrt firewall4 and accurate clocks. Schedules still apply. Existing connections may continue.',
  ));
}

PlanReady cancelInternetTimer(Device device, {bool resume = false}) => PlanReady(ChangePlan(
    title: resume ? 'Resume internet for ${device.name}?' : 'Remove internet timer for ${device.name}?',
    lines: [ChangeLine('Automatic pause', phoneCutoff(device.timer!.end), 'Removed')],
    ops: [UciDelete('firewall', device.timer!.id)],
    reloadFirewall: true,
    note: 'Other restrictions still apply.',
  ));

PlanResult changeInternet(Device device, List<AccessRule> rules, {DateTime? now}) {
  final immediate = rules.where((r) => r.mac == device.mac && !r.scheduled && r.family == null).toList();
  final active = immediate.where((r) => r.enabled).toList();
  final timer = device.timer;
  if (timer != null && active.isEmpty && !timer.end.isAfter(now ?? DateTime.now())) {
    return cancelInternetTimer(device, resume: true);
  }
  final ops = <UciOp>[];
  if (immediate.isEmpty) {
    final result = FeatureChanges.parentalPause(device.mac, {device.mac: device.name});
    if (result is! PlanReady || timer == null) return result;
    ops.addAll(result.plan.ops);
  }
  final pause = active.isEmpty;
  final targets = pause ? immediate.take(1).toList() : active;
  return PlanReady(ChangePlan(
    title: pause ? 'Pause internet for ${device.name}?' : 'Resume internet for ${device.name}?',
    lines: [ChangeLine(device.name, pause ? 'Allowed' : 'Paused', pause ? 'Paused' : 'Allowed')],
    ops: [
      ...ops,
      for (final t in targets) UciSet('firewall', t.id, {'enabled': pause ? '1' : '0'}),
      if (timer != null) UciDelete('firewall', timer.id),
    ],
    reloadFirewall: true,
    note: timer != null ? 'This also removes the timer. Other restrictions still apply.'
        : (!pause && rules.any((r) => r.mac == device.mac && r.scheduled && r.enabled)) ? 'Enabled schedules still apply.' : null,
  ));
}

// ------------------------------------------------------------------ networks

Uint8List? _literalAddress(String text) {
  if (text.contains(':')) {
    if (!RegExp(r'^[0-9a-fA-F:.]+$').hasMatch(text)) return null;
    return InternetAddress.tryParse(text)?.rawAddress;
  }
  final parts = text.split('.');
  if (parts.length != 4) return null;
  final out = Uint8List(4);
  for (var i = 0; i < 4; i++) {
    final n = int.tryParse(parts[i]);
    if (n == null || n < 0 || n > 255) return null;
    out[i] = n;
  }
  return out;
}

/// Java-style text of an address: IPv4 dotted, IPv6 as eight groups without compression.
String _hostAddress(Uint8List b) {
  if (b.length == 4) return b.join('.');
  return [for (var i = 0; i < 16; i += 2) ((b[i] << 8) | b[i + 1]).toRadixString(16)].join(':');
}

String addressSortKey(String ip) {
  final bytes = _literalAddress(ip);
  if (bytes == null) return '2';
  return '${bytes.length == 4 ? 0 : 1}${bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
}

class _Prefix {
  _Prefix(this.network, this.bytes, this.length);
  final DeviceNetwork network;
  final Uint8List bytes;
  final int length;
  bool contains(Uint8List address) {
    if (address.length != bytes.length) return false;
    for (var i = 0; i < bytes.length; i++) {
      final bits = (length - i * 8).clamp(0, 8);
      final mask = (255 << (8 - bits)) & 255;
      if ((address[i] & mask) != (bytes[i] & mask)) return false;
    }
    return true;
  }
}

extension DeviceListNetworks on DeviceList {
  DeviceList withNetworks(JsonMap? dump, UciConfig? firewall) {
    final sections = firewall?.ofType('zone') ?? const <UciSection>[];
    final modeAvailable = sections.any((s) => s.opt('name') == 'wan');
    final zoneName = RegExp(r'^[A-Za-z0-9_]{1,32}$');
    final zones = <String, List<String>>{};
    for (final s in sections) {
      final zone = s.opt('name');
      if (zone == null || !zoneName.hasMatch(zone)) continue;
      for (final network in s.list('network').expand((n) => n.split(' '))) {
        zones.putIfAbsent(network, () => []).add(zone);
      }
    }
    final prefixes = <_Prefix>[];
    for (final entry in asArr(dump?['interface']) ?? const []) {
      final iface = asObj(entry);
      final name = contentOf(iface?['interface']);
      if (iface == null || name == null) continue;
      final zs = zones[name]?.toSet();
      final zone = (zs != null && zs.length == 1) ? zs.single : null;
      if (name == 'loopback' || name.startsWith('wan') || zone == 'wan') continue;
      for (final family in ['ipv4-address', 'ipv6-address']) {
        for (final raw in asArr(iface[family]) ?? const []) {
          final addr = asObj(raw);
          if (addr == null) continue;
          final bytes = _literalAddress(contentOf(addr['address']) ?? '');
          if (bytes == null) continue;
          final bits = asIntOrNull(addr['mask']);
          if (bits == null || bits < 1 || bits > bytes.length * 8) continue;
          final masked = Uint8List(bytes.length);
          for (var i = 0; i < bytes.length; i++) {
            final mask = (255 << (8 - (bits - i * 8).clamp(0, 8))) & 255;
            masked[i] = bytes[i] & mask;
          }
          prefixes.add(_Prefix(DeviceNetwork(name, '${_hostAddress(masked)}/$bits', modeAvailable ? zone : null), masked, bits));
        }
      }
    }
    // Longest prefix first, keeping the original order for ties.
    final ordered = [for (var i = 0; i < prefixes.length; i++) (i, prefixes[i])]
      ..sort((a, b) {
        final c = b.$2.length.compareTo(a.$2.length);
        return c != 0 ? c : a.$1.compareTo(b.$1);
      });
    final sorted = [for (final o in ordered) o.$2];
    return copyWith(
      devices: [
        for (final device in devices)
          () {
            final addr = _literalAddress(device.ip);
            final matches = addr == null ? const <_Prefix>[] : sorted.where((p) => p.contains(addr)).toList();
            if (matches.isEmpty) return device.copyWith(clearNetwork: true);
            final longest = matches.first.length;
            final nets = matches.takeWhile((p) => p.length == longest).map((p) => p.network).toSet();
            return nets.length == 1 ? device.copyWith(network: nets.single) : device.copyWith(clearNetwork: true);
          }()
      ],
    );
  }
}

// ------------------------------------------------------------------ parsing

/// Pure merge and sort, same rules as UnTangled's Devices screen. Blocked first, then fixed
/// address, then online, then by name.
class DevicesParsers {
  DevicesParsers._();

  static final _mac = RegExp(r'^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$');
  static String? _str(Object? v) {
    final c = contentOf(v);
    return (c == null || c.isEmpty || c == 'null') ? null : c;
  }

  static Connection bandFromFreq(double mhz) {
    if (mhz >= 5925) return Connection.wifi6;
    if (mhz >= 4900) return Connection.wifi5;
    if (mhz >= 2400) return Connection.wifi24;
    return Connection.wifi;
  }

  static DeviceList merge(JsonMap? hostHints, JsonMap? dhcpLeases, Map<String, Connection> wifiByMac, bool wifiKnown,
      UciConfig? dhcp, UciConfig? firewall, {Map<String, Connection>? cableByMac, String? zone}) {
    final byMac = <String, _Acc>{};
    _Acc acc(String mac) => byMac.putIfAbsent(mac.toUpperCase(), _Acc.new);

    // Which device each address was leased to. A Wi-Fi repeater makes the router see its own
    // hardware address for every device behind it; the leases still name each device.
    final leasedTo = <String, String>{};
    for (final el in asArr(dhcpLeases?['dhcp_leases']) ?? const []) {
      final lease = asObj(el);
      final mac = _str(lease?['macaddr']), ip = _str(lease?['ipaddr']);
      if (mac != null && ip != null) leasedTo[ip] = mac.toUpperCase();
    }
    bool ownIp(String mac, String? ip) => ip != null && (leasedTo[ip] == null || leasedTo[ip] == mac.toUpperCase());
    for (final MapEntry(key: mac, value: hint) in (hostHints ?? const {}).entries) {
      if (!_mac.hasMatch(mac)) continue;
      final h = asObj(hint);
      final v4 = [_str(h?['ipv4']), ...?asArr(h?['ipaddrs'])?.map(_str)].whereType<String>().where((ip) => ownIp(mac, ip));
      final ip = v4.firstOrNull ?? _str(asArr(h?['ip6addrs'])?.firstOrNull);
      if (ip == null) continue;
      final a = acc(mac);
      a.ip = ip;
      a.online = true;
      final name = _str(h?['name']);
      if (name != null && a.name.isEmpty) a.name = name;
    }
    for (final el in asArr(dhcpLeases?['dhcp_leases']) ?? const []) {
      final lease = asObj(el);
      final mac = _str(lease?['macaddr']);
      if (lease == null || mac == null || !_mac.hasMatch(mac)) continue;
      final ip = _str(lease['ipaddr']);
      final a = acc(mac);
      if (ip != null) {
        a.ip = ip;
        a.online = true;
      }
      final hn = _str(lease['hostname']);
      if (hn != null && hn != '*') a.name = hn;
    }
    for (final m in wifiByMac.keys.where(_mac.hasMatch)) {
      acc(m).online = true;
    }
    for (final s in dhcp?.ofType('host') ?? const <UciSection>[]) {
      final mac = s.opt('mac');
      if (mac == null || !_mac.hasMatch(mac)) continue;
      final a = acc(mac);
      a.fixedIp = s.opt('ip')?.nullIfBlank;
      a.reserveId = s.id;
      if (a.ip.isEmpty) a.ip = s.opt('ip') ?? '';
      if (a.name.isEmpty) a.name = s.opt('name') ?? '';
    }
    final rules = firewall == null ? null : AccessRule.parse(firewall);
    for (final rule in rules ?? const <AccessRule>[]) {
      final a = acc(rule.mac);
      if (!rule.scheduled) {
        a.blocked = a.blocked || rule.enabled;
        if (rule.family == null && (a.blockId == null || rule.enabled)) a.blockId = rule.id;
      }
    }

    for (final section in firewall?.ofType('rule') ?? const <UciSection>[]) {
      final timer = InternetTimer.read(section, zone);
      if (timer != null) acc(timer.mac).timer = timer;
    }
    final devices = [
      for (final MapEntry(key: mac, value: a) in byMac.entries)
        Device(
          mac,
          a.name.nullIfBlank ?? a.ip.nullIfBlank ?? mac,
          a.ip,
          a.online,
          wifiByMac[mac] ??
              (!a.online
                  ? Connection.unknown
                  : (wifiKnown ? (cableByMac?[mac] ?? Connection.cableOrAccessPoint) : Connection.unknown)),
          a.fixedIp,
          a.blocked,
          reserveId: a.reserveId,
          blockId: a.blockId,
          timer: a.timer,
        )
    ];
    final indexed = [for (var i = 0; i < devices.length; i++) (i, devices[i])];
    int b(bool v) => v ? 1 : 0;
    indexed.sort((x, y) {
      final p = x.$2, q = y.$2;
      var c = b(!p.blocked).compareTo(b(!q.blocked));
      if (c != 0) return c;
      c = b(p.fixedIp == null).compareTo(b(q.fixedIp == null));
      if (c != 0) return c;
      c = b(!p.online).compareTo(b(!q.online));
      if (c != 0) return c;
      c = p.name.toLowerCase().compareTo(q.name.toLowerCase());
      return c != 0 ? c : x.$1.compareTo(y.$1);
    });
    return DeviceList([for (final e in indexed) e.$2], wifiKnown, accessRules: rules, zone: zone);
  }

  /// `bridge fdb show`: which cable port each hardware address was learned on. A port with
  /// several devices leads to another router, access point or switch. Null when it cannot tell,
  /// for example when every cable port shows up as one (older switch chips), or nothing is learned.
  static Map<String, Connection>? cableFromBridge(String text, Set<String> wifiPorts, Set<String> wifiMacs) {
    final byPort = <String, Set<String>>{};
    for (final line in text.split('\n')) {
      final parts = line.trim().split(RegExp(r'\s+'));
      if (parts.length < 3 || parts[1] != 'dev' || !_mac.hasMatch(parts[0])) continue;
      if (parts.contains('permanent') || parts.contains('self') || parts.contains('static')) continue;
      final mac = parts[0].toUpperCase();
      if ((int.parse(mac.substring(0, 2), radix: 16) & 1) == 1) continue; // group address
      final port = parts[2];
      if (wifiPorts.contains(port) || port.startsWith('br-')) continue;
      byPort.putIfAbsent(port, () => {}).add(mac);
    }
    // Ports that carry Wi-Fi clients of this router are its own radios, not cables.
    byPort.removeWhere((_, macs) => macs.any(wifiMacs.contains));
    if (byPort.length < 2) return null;
    return {
      for (final macs in byPort.values)
        for (final m in macs) m: macs.length > 1 ? Connection.viaAccessPoint : Connection.wired
    };
  }

  /// `hostapd.<if> get_clients` reply: `{"freq": 5745, "clients": {<mac>: {...}}}`.
  static Map<String, Connection>? wifiFromHostapd(JsonMap reply) {
    final clients = asObj(reply['clients']);
    if (clients == null) return null;
    final f = reply['freq'];
    final band = bandFromFreq(f is num ? f.toDouble() : (f is String ? double.tryParse(f) ?? 0 : 0));
    return {for (final m in clients.keys.where(_mac.hasMatch)) m.toUpperCase(): band};
  }
}

class _Acc {
  InternetTimer? timer;
  String name = '', ip = '';
  bool online = false, blocked = false;
  String? fixedIp, reserveId, blockId;
}

/// Reads the devices list. READ-ONLY, through [RouterReader].
Future<DeviceList> loadDevices(RouterReader reader) async {
  // First call doubles as the session check.
  final hints = await reader.required('luci-rpc', 'getHostHints', const {}, true);
  final leases = await reader.optional('luci-rpc', 'getDHCPLeases');
  final dhcp = await reader.uci('dhcp', required: false);
  final firewall = await reader.uci('firewall', required: false);
  final networks = await reader.optional('network.interface', 'dump');

  final wifi = <String, Connection>{};
  final clientsByInterface = <String, Set<String>>{};
  var wifiKnown = false;
  final status = await reader.optional('network.wireless', 'status') ?? await reader.optional('luci-rpc', 'getWirelessDevices');
  if (status != null) {
    final plan = HomeParsers.parseWirelessPlan(status);
    for (final ifname in plan.ifnames) {
      final hostapd = await reader.optional('hostapd.$ifname', 'get_clients');
      final fromHostapd = hostapd == null ? null : DevicesParsers.wifiFromHostapd(hostapd);
      if (fromHostapd != null) {
        wifi.addAll(fromHostapd);
        clientsByInterface[ifname] = fromHostapd.keys.toSet();
        continue;
      }
      final iw = await reader.optional('iwinfo', 'assoclist', {'device': ifname});
      if (iw != null && iw['results'] is List) {
        final clients = HomeParsers.parseIwinfoAssoc(iw);
        clientsByInterface[ifname] = clients;
        for (final c in clients) {
          wifi[c] = Connection.wifi;
        }
      }
    }
    wifiKnown = !plan.wifiAbsent && plan.accessPoints == clientsByInterface.length;
  }
  final fdb = (await reader.execFirst(RouterReader.bridgeReads))?.stdout;
  final cable = fdb == null ? null : DevicesParsers.cableFromBridge(fdb, clientsByInterface.keys.toSet(), wifi.keys.toSet());
  final neigh = (await reader.execFirst(RouterReader.neighbourReads))?.stdout;
  final recent = neigh == null ? const <String>{} : {for (final n in Neighbour.parse(neigh)) if (n.recent) n.mac};
  final system = await reader.uci('system', required: false);
  final zone = routerZone(system?.ofType('system').firstOrNull);
  return DevicesParsers.merge(hints, leases, wifi, wifiKnown, dhcp, firewall, cableByMac: cable, zone: zone)
      .copyWith(wifiClients: clientsByInterface, recentMacs: recent)
      .withNetworks(networks, firewall);
}

/// Offline sample matching the mock's device list. Example addresses only.
final DeviceList demoDevices = () {
  final base = [
    const Device('02:00:00:00:00:04', "Kid's tablet", '192.168.1.57', true, Connection.wifi24, null, true),
    const Device('02:00:00:00:00:01', 'Smart TV', '192.168.1.20', true, Connection.wifi5, '192.168.1.20', false),
    const Device('02:00:00:00:00:02', 'Office laptop', '192.168.1.31', true, Connection.wired, null, false),
    const Device('02:00:00:00:00:03', 'Pixel 8', '192.168.1.42', true, Connection.wifi5, null, false),
    const Device('02:00:00:00:00:05', 'Printer', '192.168.1.60', true, Connection.wired, '192.168.1.60', false),
    const Device('02:00:00:00:00:06', 'Desktop PC', '192.168.1.12', false, Connection.unknown, null, false),
    // Devices the router knows no name for, as on most real networks.
    const Device('00:9E:C8:41:22:07', '192.168.1.105', '192.168.1.105', true, Connection.wifi24, null, false),
    const Device('9E:41:0B:77:D2:18', '192.168.1.103', '192.168.1.103', true, Connection.wifi24, null, false),
    const Device('00:0A:EB:5C:10:3A', '192.168.1.163', '192.168.1.163', true, Connection.wired, null, false),
    const Device('EE:E3:E3:7D:B0:E2', 'fe80::ece3:e3ff:fe7d:b0e2', 'fe80::ece3:e3ff:fe7d:b0e2', true, Connection.wired, null, false),
  ];
  const kids = FamilyTag('f123456789abcdef', 'member', "Kids' devices");
  const bedtime = FamilyTag('f123456789abcdef', 'schedule-123456789abcdef0', "Kids' devices");
  return DeviceList(
    [
      for (final d in base)
        d.name == 'Printer'
            ? d.copyWith(ip: '192.0.2.60', fixedIp: '192.0.2.60', network: const DeviceNetwork('studio', '192.0.2.0/24', 'studio'))
            : d.copyWith(network: const DeviceNetwork('lan', '192.168.1.0/24', 'lan'))
    ],
    true,
    zone: 'Asia/Kolkata',
    accessRules: const [
      AccessRule('tablet', '02:00:00:00:00:04', true),
      AccessRule('family_tablet', '02:00:00:00:00:04', false, family: kids),
      AccessRule('family_tv', '02:00:00:00:00:01', false, family: kids),
      AccessRule('family_bedtime_tab', '02:00:00:00:00:04', true,
          days: 'Mon Tue Wed Thu Fri', from: '21:00', until: '07:00', family: bedtime),
      AccessRule('family_bedtime_tv', '02:00:00:00:00:01', true,
          days: 'Mon Tue Wed Thu Fri', from: '21:00', until: '07:00', family: bedtime),
    ],
    wifiClients: const {
      'wlan0': {'02:00:00:00:00:04', '00:9E:C8:41:22:07', '9E:41:0B:77:D2:18'},
      'wlan1': {'02:00:00:00:00:01', '02:00:00:00:00:03'},
    },
  );
}();
