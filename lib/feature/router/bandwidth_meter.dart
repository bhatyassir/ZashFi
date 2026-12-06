import 'dart:math' as math;

import '../../core/util/json.dart';

/*
 * "Who is using the internet" with live download AND upload per device.
 *
 * Source: openwrt/luci luci-base ucode sys.uc `conntrack_list` reads /proc/net/nf_conntrack.
 * Each line of that file holds the original direction first (src, dst, sport, dport, packets,
 * bytes) and then the reply direction, so reading the file itself keeps upload and download apart.
 */

class ConntrackFlow {
  const ConntrackFlow({
    required this.l3,
    required this.proto,
    required this.origSrc,
    required this.origDst,
    required this.origSport,
    required this.origDport,
    required this.origBytes,
    required this.replySrc,
    required this.replyDst,
    required this.replyBytes,
  });
  final String l3, proto, origSrc, origDst, origSport, origDport;
  final int origBytes;
  final String replySrc, replyDst;
  final int replyBytes;

  String get key => '$l3|$proto|$origSrc|$origSport|$origDst|$origDport';
}

class Conntrack {
  Conntrack._();

  static final _whitespace = RegExp(r'\s+');
  static final _source = RegExp(r'\bsrc=\S+');
  static final _fields = RegExp(r'(\w+)=(\S+)');

  /// Null means there is no trustworthy set of directional counters in this reading.
  static List<ConntrackFlow>? parse(String text) {
    final flows = <ConntrackFlow>[];
    for (final line in text.split('\n')) {
      final trimmed = line.trimLeft();
      final parts = trimmed.split(_whitespace);
      if (parts[0] != 'ipv4' && parts[0] != 'ipv6') continue;
      final starts = _source.allMatches(line).take(2).map((m) => m.start).toList();
      if (parts.length < 4 || starts.length != 2) return null;
      final original = _tuple(line.substring(starts[0], starts[1]));
      final reply = _tuple(line.substring(starts[1]));
      final origDst = original['dst'], replyDst = reply['dst'];
      final origBytes = _byteCount(original['bytes']), replyBytes = _byteCount(reply['bytes']);
      if (origDst == null || replyDst == null || origBytes == null || replyBytes == null) return null;
      flows.add(ConntrackFlow(
        l3: parts[0],
        proto: parts[2],
        origSrc: original['src']!,
        origDst: origDst,
        origSport: original['sport'] ?? '',
        origDport: original['dport'] ?? '',
        origBytes: origBytes,
        replySrc: reply['src']!,
        replyDst: replyDst,
        replyBytes: replyBytes,
      ));
    }
    return (flows.isNotEmpty || text.isBlank) ? flows : null;
  }

  static Map<String, String> _tuple(String text) {
    final out = <String, String>{};
    for (final m in _fields.allMatches(text)) {
      out[m.group(1)!] = m.group(2)!;
    }
    return out;
  }

  static int? _byteCount(String? s) {
    final v = s == null ? null : int.tryParse(s);
    return (v != null && v >= 0) ? v : null;
  }
}

class Host {
  const Host(this.mac, this.name, this.addresses);
  final String mac, name;
  final Set<String> addresses;
}

/// Which addresses are devices at home, and their names (from host hints and DHCP leases).
class HostIndex {
  HostIndex(this.devices, this.routerAddresses, this.homeNets)
      : _byAddress = {
          for (final h in devices)
            for (final a in h.addresses) a.toLowerCase(): h
        };

  final List<Host> devices;

  /// The router's own addresses (all interfaces): its own traffic is not a device's.
  final Set<String> routerAddresses;

  /// Home networks as "a.b.c.d/n" (IPv4).
  final List<String> homeNets;
  final Map<String, Host> _byAddress;

  Host? host(String address) => _byAddress[address.toLowerCase()];

  static int? _ipv4(String a) {
    final p = a.split('.');
    if (p.length != 4) return null;
    var v = 0;
    for (final x in p) {
      final n = int.tryParse(x);
      if (n == null || n < 0 || n > 255) return null;
      v = v * 256 + n;
    }
    return v;
  }

  static bool _inNet(String address, String net) {
    final parts = net.split('/');
    final base = parts[0];
    final bits = parts.length > 1 ? (int.tryParse(parts[1]) ?? 32) : 32;
    final a = _ipv4(address), b = _ipv4(base);
    if (a == null || b == null || bits < 0 || bits > 32) return false;
    final mask = bits == 0 ? 0 : (0xFFFFFFFF << (32 - bits)) & 0xFFFFFFFF;
    return (a & mask) == (b & mask);
  }

  /// A device at home (not the router itself, not a link-local address).
  bool isDevice(String address) {
    final a = address.toLowerCase();
    if (routerAddresses.contains(a) || a.startsWith('fe80:')) return false;
    if (host(a) != null) return true;
    if (homeNets.any((n) => _inNet(a, n))) return true;
    return a.startsWith('fd') || a.startsWith('fc');
  }

  bool isLocal(String address) => routerAddresses.contains(address.toLowerCase()) || isDevice(address);
}

class Remote {
  const Remote(this.remote, this.port, this.proto, this.downBytesPerSec, this.upBytesPerSec);
  final String remote, port, proto;
  final double downBytesPerSec, upBytesPerSec;
}

class DeviceRate {
  const DeviceRate({
    required this.name,
    required this.mac,
    required this.address,
    required this.downBytesPerSec,
    required this.upBytesPerSec,
    required this.connections,
    required this.top,
  });
  final String name;
  final String? mac;
  final String address;
  final double downBytesPerSec, upBytesPerSec;
  final int connections;

  /// Busiest internet addresses this device talks to, largest first (at most 3).
  final List<Remote> top;

  /// Same device across readings: its hardware address, else its IP address.
  String get id => mac ?? address;
}

class Usage {
  const Usage(this.devices, this.totalDownBytesPerSec, this.totalUpBytesPerSec);
  final List<DeviceRate> devices;
  final double totalDownBytesPerSec, totalUpBytesPerSec;
}

class _Acc {
  _Acc(this.name, this.mac, this.address);
  final String name;
  final String? mac;
  String address;
  int down = 0, up = 0, connections = 0;
  final remotes = <String, List<int>>{};
}

class BandwidthMeter {
  BandwidthMeter._();

  static Usage usage(List<ConntrackFlow> before, List<ConntrackFlow> after, double seconds, HostIndex hosts) {
    final prev = {for (final f in before) f.key: f};
    final acc = <String, _Acc>{};
    for (final f in after) {
      final p = prev[f.key];
      // A connection first seen now counts in full; a counter that went down started again.
      final dOrig = (p != null && f.origBytes >= p.origBytes) ? f.origBytes - p.origBytes : f.origBytes;
      final dReply = (p != null && f.replyBytes >= p.replyBytes) ? f.replyBytes - p.replyBytes : f.replyBytes;
      final String device, remote;
      final int down, up;
      if (hosts.isDevice(f.origSrc) && !hosts.isLocal(f.origDst)) {
        device = f.origSrc;
        remote = f.origDst;
        up = dOrig;
        down = dReply;
      } else if (hosts.isDevice(f.replySrc) && !hosts.isLocal(f.origSrc)) {
        // Opened from outside (a port forward): the device sends the reply direction.
        device = f.replySrc;
        remote = f.origSrc;
        down = dOrig;
        up = dReply;
      } else {
        continue;
      }
      final h = hosts.host(device);
      final key = h?.mac ?? device;
      final a = acc.putIfAbsent(key, () => _Acc(h?.name ?? device, h?.mac, device));
      if (device.contains('.') && !a.address.contains('.')) a.address = device;
      a.down += down;
      a.up += up;
      a.connections++;
      final r = a.remotes.putIfAbsent('$remote|${f.origDport}|${f.proto}', () => [0, 0]);
      r[0] += down;
      r[1] += up;
    }
    final secs = math.max(seconds, 0.1);
    final devices = acc.values.map((a) {
      final remotes = a.remotes.entries.toList()
        ..sort((x, y) => (y.value[0] + y.value[1]).compareTo(x.value[0] + x.value[1]));
      return DeviceRate(
        name: a.name,
        mac: a.mac,
        address: a.address,
        downBytesPerSec: a.down / secs,
        upBytesPerSec: a.up / secs,
        connections: a.connections,
        top: remotes.take(3).map((e) {
          final parts = e.key.split('|');
          return Remote(parts[0], parts[1], parts[2], e.value[0] / secs, e.value[1] / secs);
        }).toList(),
      );
    }).toList()
      ..sort((x, y) {
        final c = (y.downBytesPerSec + y.upBytesPerSec).compareTo(x.downBytesPerSec + x.upBytesPerSec);
        return c != 0 ? c : x.name.compareTo(y.name);
      });
    return Usage(devices, devices.fold(0.0, (s, d) => s + d.downBytesPerSec),
        devices.fold(0.0, (s, d) => s + d.upBytesPerSec));
  }
}

final _trafficClock = Stopwatch()..start();

/// The clock every [TrafficSample.timeNs] is read from, so live charts can place "now".
int trafficClockNs() => _trafficClock.elapsedMicroseconds * 1000;

/// One measured point: when, and the (down, up) rates in bytes per second.
class TrafficSample {
  const TrafficSample(this.timeNs, this.downBytesPerSec, this.upBytesPerSec);
  final int timeNs;
  final double downBytesPerSec, upBytesPerSec;
}

/// What the live usage screen draws: devices now, and each device's recent (down, up) rates.
class BandwidthPicture {
  const BandwidthPicture(this.devices, this.totalDownBytesPerSec, this.totalUpBytesPerSec, this.history,
      [this.timedHistory = const {}]);
  final List<DeviceRate> devices;
  final double totalDownBytesPerSec, totalUpBytesPerSec;
  final Map<String, List<(double, double)>> history;
  final Map<String, List<TrafficSample>> timedHistory;
}

class Measurement {
  const Measurement(this.usage, this.history, this.timedHistory);
  final Usage usage;
  final Map<String, List<(double, double)>> history;
  final Map<String, List<TrafficSample>> timedHistory;
}

/// The previous sample and graphs for one active router session.
class LiveUsageMeter {
  (int, List<ConntrackFlow>)? _last;
  final _history = <String, List<TrafficSample>>{};

  void clear() {
    _last = null;
    _history.clear();
  }

  Measurement? sample(int nowNs, List<ConntrackFlow> flows, HostIndex hosts) {
    final before = _last;
    _last = (nowNs, flows);
    final gap = before == null ? 0 : nowNs - before.$1;
    if (before == null || gap < 1 || gap > 15000000000) {
      _history.clear();
      return null;
    }
    final usage = BandwidthMeter.usage(before.$2, flows, gap / 1e9, hosts);
    for (final d in usage.devices) {
      _history.putIfAbsent(d.id, () => []).add(TrafficSample(nowNs, d.downBytesPerSec, d.upBytesPerSec));
    }
    for (final q in _history.values) {
      while (q.isNotEmpty && (nowNs - q.first.timeNs > 300000000000 || q.length > 300)) {
        q.removeAt(0);
      }
    }
    _history.removeWhere((_, q) => q.isEmpty);
    return Measurement(
      usage,
      {
        for (final d in usage.devices)
          d.id: (_history[d.id] ?? const <TrafficSample>[])
              .takeLastN(30)
              .map((s) => (s.downBytesPerSec, s.upBytesPerSec))
              .toList(),
      },
      {for (final e in _history.entries) e.key: List.of(e.value)},
    );
  }
}
