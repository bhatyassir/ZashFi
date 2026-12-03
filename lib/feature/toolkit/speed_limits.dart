import '../router/router_changes.dart';
import '../router/router_reader.dart';

/*
 * Per-device speed limits, using OpenWrt's nft-qos package (luci-app-nft-qos).
 *
 * nft-qos keeps one `client` section per limited device in /etc/config/nft-qos:
 *
 *   config client
 *       option hostname 'Kids-tablet'
 *       option macaddr  'AA:BB:CC:DD:EE:FF'
 *       option drate    '625'        # download, in drunit per second
 *       option urate    '250'        # upload, in urunit per second
 *       option drunit   'kbytes'
 *       option urunit   'kbytes'
 *
 * and only enforces them while `default.limit_mac_enable` is 1. The app writes Mbps as
 * kilobytes per second (1 Mbps = 125 kB/s) and restarts nft-qos after the change.
 */

/// One device's limit, in megabits per second. Null means that direction is not limited.
class SpeedLimit {
  const SpeedLimit({required this.section, required this.mac, this.downMbps, this.upMbps});
  final String section, mac;
  final double? downMbps, upMbps;
}

/// What the router has for speed limits.
class SpeedLimitState {
  const SpeedLimitState({required this.installed, this.enabled = false, this.limits = const [], this.offloading = false});

  /// False when nft-qos is not on the router (the App Store can add it).
  final bool installed;

  /// `limit_mac_enable`: limits are only enforced when this is on.
  final bool enabled;
  final List<SpeedLimit> limits;

  /// Firewall flow offloading is on: traffic can skip the limiter, so limits may not hold.
  final bool offloading;

  static const notInstalled = SpeedLimitState(installed: false);

  SpeedLimit? forMac(String mac) => limits.where((l) => l.mac.toUpperCase() == mac.toUpperCase()).firstOrNull;
}

class SpeedLimits {
  SpeedLimits._();

  static const config = 'nft-qos';
  static const service = '/etc/init.d/nft-qos';

  /// The fastest limit the app offers; anything above is not really a limit on a home line.
  static const maxMbps = 1000.0;
  static const minMbps = 0.5;

  /// Choices shown as one-tap chips, in Mbps.
  static const presets = [2.0, 5.0, 10.0, 25.0, 50.0];

  static double? _toMbps(String? rate, String? unit) {
    final v = double.tryParse(rate ?? '');
    if (v == null || v <= 0) return null;
    final bytesPerSecond = switch ((unit ?? 'kbytes').toLowerCase()) {
      'bytes' => v,
      'kbytes' => v * 1000,
      'mbytes' => v * 1000 * 1000,
      'kbits' => v * 1000 / 8,
      'mbits' => v * 1000 * 1000 / 8,
      _ => v * 1000,
    };
    return bytesPerSecond * 8 / 1000 / 1000;
  }

  /// Mbps to the kilobytes per second nft-qos stores, never below 1.
  static String kbytes(double mbps) {
    final v = (mbps * 125).round();
    return '${v < 1 ? 1 : v}';
  }

  /// Reads `uci get nft-qos` (null: not installed) and `uci get firewall` (for offloading).
  static SpeedLimitState parse(UciConfig? qos, UciConfig? firewall) {
    if (qos == null) return SpeedLimitState.notInstalled;
    final defaults = qos.byId('default') ?? qos.ofType('default').firstOrNull;
    final limits = [
      for (final s in qos.ofType('client'))
        if (s.opt('macaddr') case final mac?)
          SpeedLimit(
            section: s.id,
            mac: mac.toUpperCase(),
            downMbps: _toMbps(s.opt('drate'), s.opt('drunit')),
            upMbps: _toMbps(s.opt('urate'), s.opt('urunit')),
          ),
    ];
    final fwDefaults = firewall?.ofType('defaults').firstOrNull;
    final offloading = (fwDefaults?.flag('flow_offloading') ?? false) || (fwDefaults?.flag('flow_offloading_hw') ?? false);
    return SpeedLimitState(
      installed: true,
      enabled: defaults?.flag('limit_mac_enable') ?? false,
      limits: limits,
      offloading: offloading,
    );
  }

  static String mbpsText(double mbps) =>
      mbps >= 10 || mbps == mbps.roundToDouble() ? '${mbps.round()} Mbps' : '${mbps.toStringAsFixed(1)} Mbps';

  static String describe(SpeedLimit? l) {
    if (l == null || (l.downMbps == null && l.upMbps == null)) return 'No limit';
    final parts = [
      if (l.downMbps != null) '${mbpsText(l.downMbps!)} down',
      if (l.upMbps != null) '${mbpsText(l.upMbps!)} up',
    ];
    return parts.join(', ');
  }

  static String? _check(double? mbps, String what) {
    if (mbps == null) return null;
    if (mbps.isNaN || mbps < minMbps) return '$what must be at least ${minMbps.toStringAsFixed(1)} Mbps.';
    if (mbps > maxMbps) return '$what can be at most ${maxMbps.round()} Mbps.';
    return null;
  }

  /// Sets (or changes) the limit of one device. [hostname] is only a label in the router's config.
  static PlanResult set(SpeedLimitState state, String mac, String deviceName, {double? downMbps, double? upMbps}) {
    if (!state.installed) return const PlanInvalid('Speed limits need the Speed limits add-on. Add it from the App Store first.');
    if (!_mac.hasMatch(mac)) return const PlanInvalid('This device has no usable hardware address.');
    if (downMbps == null && upMbps == null) return const PlanInvalid('Choose a download or upload limit.');
    final problem = _check(downMbps, 'Download') ?? _check(upMbps, 'Upload');
    if (problem != null) return PlanInvalid(problem);
    final existing = state.forMac(mac);
    final label = _label(deviceName, mac);
    final values = <String, Object>{
      'hostname': label,
      'macaddr': mac.toUpperCase(),
      // nft-qos needs both directions; an unlimited side gets the ceiling.
      'drate': kbytes(downMbps ?? maxMbps),
      'urate': kbytes(upMbps ?? maxMbps),
      'drunit': 'kbytes',
      'urunit': 'kbytes',
    };
    final next = SpeedLimit(section: '', mac: mac, downMbps: downMbps, upMbps: upMbps);
    return PlanReady(ChangePlan(
      title: 'Limit the speed of $deviceName?',
      lines: [ChangeLine('Speed limit', describe(existing), describe(next))],
      ops: [
        if (!state.enabled) const UciSet(config, 'default', {'limit_mac_enable': '1'}),
        if (existing != null) UciSet(config, existing.section, values) else UciAdd(config, 'client', values),
      ],
      extraServices: const [(service, ['restart'])],
      note: [
        'Other devices keep their full speed.',
        if (state.offloading)
          'Fast forwarding (flow offloading) is on in the firewall, which can let traffic skip the limit. '
              'If the limit does not hold, turn flow offloading off.',
      ].join(' '),
    ));
  }

  static PlanResult clear(SpeedLimitState state, String mac, String deviceName) {
    final existing = state.forMac(mac);
    if (existing == null) return PlanInvalid('$deviceName has no speed limit.');
    return PlanReady(ChangePlan(
      title: 'Remove the speed limit for $deviceName?',
      lines: [ChangeLine('Speed limit', describe(existing), 'No limit')],
      ops: [UciDelete(config, existing.section)],
      extraServices: const [(service, ['restart'])],
    ));
  }

  static final _mac = RegExp(r'^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$');

  static String _label(String name, String mac) {
    final s = name.trim().replaceAll(RegExp('[^A-Za-z0-9-]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
    if (s.isEmpty) return mac.replaceAll(':', '-');
    return s.length > 40 ? s.substring(0, 40) : s;
  }
}
