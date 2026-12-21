import 'dart:math' as math;

import '../../core/util/json.dart';
import '../../ui/theme/tokens.dart';
import 'bandwidth_meter.dart';
import 'feature_models.dart';

/*
 * Phase 3: interfaces, live traffic, WireGuard peers, kernel log, and the login's permissions.
 * Reply shapes from openwrt/luci master (Apache-2.0): rpcd-mod-luci getNetworkDevices, luci-base
 * getRealtimeStats (luci-bwc rows), status/bandwidth.js (rate maths), luci-proto-wireguard
 * getWgInstances, status/dmesg.js; openwrt/rpcd session.c (`session access`). See CREDITS.md.
 */

int? _long(Object? v) => v is num ? v.toInt() : (v is String ? int.tryParse(v) : null);

/// Bytes in decimal units with one decimal: 2.0 GB, 500.0 MB.
String bytesText(double b) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = b;
  var i = 0;
  while (v >= 1000 && i < units.length - 1) {
    v /= 1000;
    i++;
  }
  return i == 0 ? '${v.toInt()} B' : '${v.toStringAsFixed(1)} ${units[i]}';
}

String agoText(int seconds) {
  if (seconds < 60) return '$seconds s ago';
  if (seconds < 3600) return '${seconds ~/ 60} min ago';
  if (seconds < 86400) return '${seconds ~/ 3600} h ago';
  return '${seconds ~/ 86400} d ago';
}

// ------------------------------------------------------------------------------- live traffic

class Rates {
  const Rates(this.currentRx, this.currentTx, this.averageRx, this.averageTx, this.peakRx, this.peakTx,
      [this.history = const []]);
  final double currentRx, currentTx, averageRx, averageTx, peakRx, peakTx;
  final List<TrafficSample> history;
}

class RealtimeStats {
  RealtimeStats._();

  /// Bytes per second from luci-bwc rows [time, rx bytes, rx packets, tx bytes, tx packets].
  /// Null with fewer than two rows.
  static Rates? rates(JsonMap reply) {
    final rows = (asArr(reply['result']) ?? const []).mapNotNull((r) {
      final a = asArr(r)?.mapNotNull(asNumOrNull);
      return (a != null && a.length >= 5) ? a : null;
    });
    if (rows.length < 2) return null;
    final history = <TrafficSample>[];
    for (var i = 1; i < rows.length; i++) {
      final dt = rows[i][0] - rows[i - 1][0];
      if (dt <= 0) continue;
      final received = rows[i][1] - rows[i - 1][1];
      final sent = rows[i][3] - rows[i - 1][3];
      if (received < 0 || sent < 0) continue;
      history.add(TrafficSample((rows[i][0] * 1e9).toInt(), received / dt, sent / dt));
    }
    if (history.isEmpty) return null;
    final latest = history.last;
    final rx = history.map((h) => h.downBytesPerSec).toList();
    final tx = history.map((h) => h.upBytesPerSec).toList();
    double avg(List<double> l) => l.reduce((a, b) => a + b) / l.length;
    return Rates(latest.downBytesPerSec, latest.upBytesPerSec, avg(rx), avg(tx), rx.reduce(math.max),
        tx.reduce(math.max), history);
  }

  /// Bits per second, decimal units.
  static String rateText(double bytesPerSecond) {
    final bits = bytesPerSecond * 8;
    if (bits >= 1e9) return '${(bits / 1e9).toStringAsFixed(1)} Gbit/s';
    if (bits >= 1e6) return '${(bits / 1e6).toStringAsFixed(1)} Mbit/s';
    if (bits >= 1e3) return '${(bits / 1e3).toStringAsFixed(1)} kbit/s';
    return '${bits.toInt()} bit/s';
  }

  static FeatureView view(Map<String, Rates?> byDevice, [String? internetPort]) {
    final rows = [
      for (final MapEntry(key: dev, value: r) in byDevice.entries)
        r == null
            ? ViewRow(dev, value: 'No data yet')
            : ViewRow(dev,
                value: '↓ ${rateText(r.currentRx)}  ↑ ${rateText(r.currentTx)}',
                sub:
                    'Average ↓ ${rateText(r.averageRx)} ↑ ${rateText(r.averageTx)} · peak ↓ ${rateText(r.peakRx)} ↑ ${rateText(r.peakTx)}'),
    ];
    return FeatureView(
      summary: 'Traffic right now, measured by the router over the last few minutes. Updates every 3 seconds.',
      sections: [ViewSection('Now', rows, emptyText: 'No ports to measure.')],
      portTraffic: byDevice,
      internetPort: internetPort,
    );
  }
}

// ------------------------------------------------------------------------------- WireGuard

class WireGuardPeers {
  WireGuardPeers._();

  static List<ViewRow> rows(JsonMap instances, int nowSeconds) => [
        for (final inst in instances.values.mapNotNull(asObj))
          for (final p in (asArr(inst['peers']) ?? const []).mapNotNull(asObj))
            () {
              final key = contentOf(p['public_key']) ?? '';
              final name = (contentOf(p['name']) ?? '').nullIfBlank ?? 'Peer ${key.take(8)}…';
              final hs = _long(p['latest_handshake']) ?? 0;
              final ago = hs > 0 ? math.max(0, nowSeconds - hs) : null;
              final endpoint = contentOf(p['endpoint']);
              return ViewRow(
                name,
                value: ago == null ? 'Never' : agoText(ago),
                sub: [
                  contentOf(inst['name']),
                  if (endpoint != '(none)') endpoint,
                  '↓ ${bytesText((_long(p['transfer_rx']) ?? 0).toDouble())} ↑ ${bytesText((_long(p['transfer_tx']) ?? 0).toDouble())}',
                  if (ago != null) 'last handshake ${agoText(ago)}',
                ].whereType<String>().join(' · '),
                // WireGuard re-handshakes about every 2 minutes while traffic flows.
                pill: (ago != null && ago <= 180)
                    ? const ViewPill('Connected', PillTone.ok)
                    : const ViewPill('Idle', PillTone.off),
              );
            }(),
      ];
}

// ------------------------------------------------------------------------------- permissions

/// What the signed-in login may call (rpcd ACL). Patterns use * and ? as in rpcd.
class Capabilities {
  const Capabilities._(this._acl);
  final Map<String, Map<String, List<String>>>? _acl;

  static bool _glob(String pattern, String s) {
    final re = pattern.split('*').map((part) => part.split('?').map(RegExp.escape).join('.')).join('.*');
    return RegExp('^$re\$').hasMatch(s);
  }

  bool _allowed(String scope, String obj, String fn) {
    final table = _acl;
    if (table == null) return true;
    final entries = table[scope];
    if (entries == null) return false;
    return entries.entries.any((e) => _glob(e.key, obj) && e.value.any((f) => _glob(f, fn)));
  }

  bool ubus(String obj, String fn) => _allowed('ubus', obj, fn);
  bool uciRead(String config) => _allowed('uci', config, 'read');

  /// rpcd file permissions: [fn] is read, write or exec; for exec, [path] is the full command line.
  bool file(String path, String fn) => _allowed('file', path, fn);

  /// False only when the ACL is known and lacks what the feature needs.
  bool feature(String id) {
    final need = _needs[id];
    if (need == null) return true;
    return need.every((n) => ubus(n.$1, n.$2));
  }

  /// No answer from the router: hide nothing.
  static const unknown = Capabilities._(null);

  static const _needs = <String, List<(String, String)>>{
    'services': [('rc', 'list')],
    'interfaces': [('luci-rpc', 'getNetworkDevices')],
    'live': [('luci', 'getRealtimeStats')],
    'bandwidth': [('luci', 'getConntrackList')],
    'kernellog': [('file', 'exec')],
    'log': [('log', 'read')],
    'wireless': [('luci-rpc', 'getWirelessDevices')],
    'guest': [('luci-rpc', 'getWirelessDevices')],
    'extend': [('luci-rpc', 'getWirelessDevices')],
    'health': [('system', 'info')],
    'software': [('file', 'exec')],
    'usage': [('file', 'exec')],
    'traffic': [('file', 'exec')],
    'tailscale': [('file', 'exec')],
    'mesh': [('untangled.mesh', 'info')],
  };

  static Capabilities parse(JsonMap reply) {
    final map = <String, Map<String, List<String>>>{};
    for (final MapEntry(key: scope, value: v) in reply.entries) {
      final objs = asObj(v);
      if (objs == null) continue;
      map[scope] = {
        for (final MapEntry(:key, :value) in objs.entries) key: (asArr(value) ?? const []).mapNotNull(contentOf),
      };
    }
    return Capabilities._(map.isEmpty ? null : map);
  }
}
