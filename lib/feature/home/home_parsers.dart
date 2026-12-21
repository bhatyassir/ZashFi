
import '../../core/util/json.dart';
import 'home_models.dart';

/// Turns router replies into Home values. Every formula is copied from UnTangled's own source
/// (reference/untangled/src/lib/net.ts) so Home shows the same numbers as the Router tab.
class HomeParsers {
  HomeParsers._();

  static final _mac = RegExp(r'^([0-9a-f]{2}:){5}[0-9a-f]{2}$', caseSensitive: false);
  static final _ifname = RegExp(r'^[A-Za-z0-9_.-]{1,32}$');
  static final _ws = RegExp(r'\s+');

  // ---- system board ----

  static BoardInfo parseBoard(JsonMap board) {
    final release = asObj(board['release']);
    final description = asStrNe(release?['description']);
    final joined = [asStrNe(release?['distribution']), asStrNe(release?['version'])].whereType<String>().join(' ');
    final firmware = description ?? (joined.isEmpty ? null : joined) ?? asStrNe(board['kernel']) ?? 'OpenWRT';
    final model = asStrNe(board['model']) ?? asStrNe(board['board_name']) ?? 'Router';
    final hostname = asStrNe(board['hostname']) ?? 'openwrt';
    return BoardInfo(model: model, hostname: hostname, firmware: firmware);
  }

  // ---- system info ----

  static int parseUptimeSec(JsonMap info) => asNum(info['uptime']).toInt();

  /// round(((total - available) / total) * 100); uses `free` when `available` is absent.
  static int parseMemUsedPct(JsonMap info) {
    final mem = asObj(info['memory']);
    if (mem == null) return 0;
    final total = asNum(mem['total']);
    if (total == 0) return 0;
    final available = isJsonNumber(mem['available']) ? asNum(mem['available']) : asNum(mem['free']);
    return (((total - available) / total) * 100).round();
  }

  // ---- CPU from /proc/stat ----

  /// Reads the "cpu " line: user nice system idle iowait irq softirq steal.
  static CpuSample? parseCpuSample(String procStat) {
    final line = procStat.split('\n').firstWhereOrNull((l) => l.startsWith('cpu '));
    if (line == null) return null;
    final fields = line.trim().split(_ws).skip(1).take(8).toList();
    if (fields.length < 4) return null;
    final times = <int>[];
    for (final f in fields) {
      final v = int.tryParse(f);
      if (v == null) return null;
      times.add(v);
    }
    final total = times.fold<int>(0, (a, b) => a + b);
    final idle = times[3] + (times.getOrNull(4) ?? 0);
    return CpuSample(busy: total - idle, total: total);
  }

  /// Share of non-idle time between two samples. Null until two usable samples exist.
  static int? cpuUsedPct(CpuSample? previous, CpuSample? current) {
    if (previous == null || current == null) return null;
    if (current.total <= previous.total) return null;
    final pct = (current.busy - previous.busy) / (current.total - previous.total) * 100.0;
    return pct.clamp(0.0, 100.0).round();
  }

  // ---- WAN ----

  static WanStatus parseWan(JsonMap dump) {
    final list = (asArr(dump['interface']) ?? const []).mapNotNull(asObj);
    final wan = list.firstWhereOrNull((it) => asStr(it['interface']) == 'wan') ??
        list.firstWhereOrNull(_hasDefaultRoute) ??
        list.firstWhereOrNull((it) => asStr(it['interface']) != 'loopback' && isTrue(it['up']));
    if (wan == null) {
      return const WanStatus(up: false, proto: '?', device: '', ipv4: null, gateway: null, uptimeSec: 0);
    }
    final ipv4 = asStr(asObj(asArr(wan['ipv4-address'])?.firstOrNull)?['address']);
    final gateway = asStr((asArr(wan['route']) ?? const [])
        .mapNotNull(asObj)
        .firstWhereOrNull((r) => asStr(r['target']) == '0.0.0.0')?['nexthop']);
    return WanStatus(
      up: isTrue(wan['up']),
      proto: asStrNe(wan['proto']) ?? '?',
      device: asStrNe(wan['l3_device']) ?? asStrNe(wan['device']) ?? '',
      ipv4: ipv4,
      gateway: gateway,
      uptimeSec: asNum(wan['uptime']).toInt(),
    );
  }

  static bool _hasDefaultRoute(JsonMap iface) {
    final routes = asArr(iface['route']);
    if (routes == null) return false;
    return routes.any((r) {
      final t = asStr(asObj(r)?['target']);
      return t == '0.0.0.0' || t == '::';
    });
  }

  // ---- traffic counters ----

  static TrafficCounters? parseDeviceCounters(JsonMap deviceStatus, String deviceName) {
    if (deviceName.isEmpty) return null;
    final stats = asObj(asObj(deviceStatus[deviceName])?['statistics']);
    if (stats == null) return null;
    return TrafficCounters(rxBytes: asNum(stats['rx_bytes']).toInt(), txBytes: asNum(stats['tx_bytes']).toInt());
  }

  // ---- Wi-Fi ----

  static WirelessPlan parseWirelessPlan(JsonMap status) {
    var accessPoints = 0;
    final ifnames = <String>[];
    for (final radio in status.values) {
      final interfaces = asArr(asObj(radio)?['interfaces']);
      if (interfaces == null) continue;
      for (final element in interfaces) {
        final iface = asObj(element);
        if (iface == null) continue;
        final config = asObj(iface['config']);
        final mode = asStr(config?['mode']) ?? 'ap';
        if (mode != 'ap') continue;
        accessPoints++;
        final ifname = asStrNe(iface['ifname']) ?? asStrNe(config?['ifname']) ?? asStrNe(iface['iface']);
        if (ifname != null && isSafeIfname(ifname)) ifnames.add(ifname);
      }
    }
    return WirelessPlan(wifiAbsent: status.isEmpty, accessPoints: accessPoints, ifnames: ifnames);
  }

  /// Each logical interface of `network.interface dump` with its `up` flag, without the loopback.
  static List<LinkUp> parseInterfaces(JsonMap dump) => (asArr(dump['interface']) ?? const []).mapNotNull((e) {
        final o = asObj(e);
        final name = asStrNe(o?['interface']);
        if (o == null || name == null || name == 'loopback') return null;
        return (name, isTrue(o['up']));
      });

  static String bandLabel(String? band) => switch (band) {
        '2g' => '2.4 GHz',
        '5g' => '5 GHz',
        '6g' => '6 GHz',
        '60g' => '60 GHz',
        _ => '',
      };

  /// One card per Wi-Fi access point, from `network.wireless status` or `luci-rpc getWirelessDevices`.
  static List<RadioSummary> parseRadios(JsonMap status, Map<String, int> clientsByIfname) {
    final out = <RadioSummary>[];
    for (final MapEntry(key: radioId, value: radio) in status.entries) {
      final r = asObj(radio);
      if (r == null) continue;
      final rc = asObj(r['config']);
      final band = bandLabel(asStr(rc?['band']));
      final radioUp = isTrue(r['up']) && !isTrue(r['disabled']);
      for (final element in asArr(r['interfaces']) ?? const []) {
        final iface = asObj(element);
        if (iface == null) continue;
        final config = asObj(iface['config']);
        if ((asStr(config?['mode']) ?? 'ap') != 'ap') continue;
        final iw = asObj(iface['iwinfo']);
        final ssid = asStrNe(config?['ssid']) ?? asStrNe(iw?['ssid']);
        if (ssid == null) continue;
        final ch = iw?['channel'];
        final channel = isJsonNumber(ch) ? asNum(ch).toInt().toString() : asStrNe(ch) ?? asStr(rc?['channel']) ?? '';
        final ifname = asStrNe(iface['ifname']);
        out.add(RadioSummary(
          ssid: ssid,
          band: band,
          channel: channel,
          up: radioUp && !isTrue(iface['disabled']) && !isTrue(config?['disabled']),
          clients: ifname == null ? null : clientsByIfname[ifname],
          key: WifiNetworkKey.from(radioId, asStrNe(iface['section']), ifname),
        ));
      }
    }
    return out;
  }

  /// The name becomes part of a ubus object name, so only plain interface names pass.
  static bool isSafeIfname(String ifname) => _ifname.hasMatch(ifname);

  /// MACs (upper case) associated to one access point. Null when the reply has no clients object.
  static Set<String>? parseHostapdClients(JsonMap reply) {
    final clients = asObj(reply['clients']);
    if (clients == null) return null;
    final out = <String>{};
    for (final MapEntry(key: mac, value: client) in clients.entries) {
      final assoc = asObj(client)?['assoc'];
      if (assoc == false) continue;
      out.add(mac.toUpperCase());
    }
    return out;
  }

  /// MACs (upper case) from `iwinfo assoclist`, the fallback when hostapd does not answer.
  static Set<String> parseIwinfoAssoc(JsonMap reply) {
    final results = asArr(reply['results']);
    if (results == null) return {};
    return results.mapNotNull((it) => asStrNe(asObj(it)?['mac'])?.toUpperCase()).toSet();
  }

  static bool isMac(String s) => _mac.hasMatch(s);

  // ---- connected devices ----

  /// Counts devices as UnTangled's getClients does: merge host hints and DHCP leases by MAC
  /// address and keep the ones that have an IPv4 address.
  static ClientSummary summarizeClients(
      {required JsonMap hostHints, required JsonMap dhcpLeases, required Set<String> wifiMacs, required bool wifiOk}) {
    final ipByMac = <String, String>{};
    void put(String mac, String ip) {
      if (!_mac.hasMatch(mac)) return;
      final key = mac.toUpperCase();
      final current = ipByMac[key] ?? '';
      ipByMac[key] = ip.isNotEmpty ? ip : current;
    }

    for (final MapEntry(key: mac, value: hint) in hostHints.entries) {
      final h = asObj(hint);
      final ip = asStrNe(h?['ipv4']) ?? asStrNe(asArr(h?['ipaddrs'])?.firstOrNull) ?? '';
      put(mac, ip);
    }
    for (final element in asArr(dhcpLeases['dhcp_leases']) ?? const []) {
      final lease = asObj(element);
      final mac = asStrNe(lease?['macaddr']);
      if (lease == null || mac == null) continue;
      put(mac, asStr(lease['ipaddr']) ?? '');
    }
    final withIp = ipByMac.entries.where((e) => e.value.isNotEmpty).map((e) => e.key).toList();
    final wifi = withIp.where(wifiMacs.contains).length;
    return ClientSummary(total: withIp.length, wifi: wifi, wired: wifiOk ? withIp.length - wifi : 0, wifiKnown: wifiOk);
  }

  // ---- text ----

  /// "2d 3h 4m", "3h 4m", "4m", or a dash for zero.
  static String formatUptime(int sec) {
    if (sec <= 0) return '—';
    final d = sec ~/ 86400, h = (sec % 86400) ~/ 3600, m = (sec % 3600) ~/ 60;
    if (d > 0) return '${d}d ${h}h ${m}m';
    if (h > 0) return '${h}h ${m}m';
    return '${m}m';
  }

  /// Same text as UnTangled's formatBytes (decimal units).
  static String formatBytes(int bytes) {
    final b = bytes.toDouble();
    if (b >= 1e12) return '${(b / 1e12).toStringAsFixed(2)} TB';
    if (b >= 1e9) return '${(b / 1e9).toStringAsFixed(2)} GB';
    if (b >= 1e6) return '${(b / 1e6).toStringAsFixed(1)} MB';
    if (b >= 1e3) return '${(b / 1e3).toStringAsFixed(0)} KB';
    return '$bytes B';
  }

  /// Speed as a number and a unit, for example ("42.6", "Mbps").
  static (String, String) formatRate(double bps) {
    if (bps >= 1e9) return ((bps / 1e9).toStringAsFixed(2), 'Gbps');
    if (bps >= 1e6) return ((bps / 1e6).toStringAsFixed(1), 'Mbps');
    if (bps >= 1e3) return ((bps / 1e3).toStringAsFixed(0), 'Kbps');
    return (bps.toStringAsFixed(0), 'bps');
  }
}

/// What `network.wireless status` says about access points.
class WirelessPlan {
  const WirelessPlan({required this.wifiAbsent, required this.accessPoints, required this.ifnames});
  final bool wifiAbsent;
  final int accessPoints;
  final List<String> ifnames;
}
