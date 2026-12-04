import '../router/phase3.dart';
import '../router/router_changes.dart';
import '../router/router_reader.dart';

/*
 * Per-device speed limits with the router's own firewall (nftables), no add-on needed.
 *
 * The app keeps one file, /etc/nftables.d/50-zashfi-limits.nft. OpenWrt's firewall (fw4)
 * includes every *.nft file there inside its `table inet fw4` on each start and reload, so the
 * limits survive reboots. The file is written only by the app, always from [SpeedLimits.render],
 * and every limited device gets:
 *
 *   - one comment line the app reads back:
 *       # zashfi-limit mac=AA:BB:CC:DD:EE:FF ip=192.168.1.20 down=1250 up=625 name=Smart-TV
 *     (down and up in kilobytes per second, 0 = that direction is not limited)
 *   - two address sets (IPv4, IPv6) that fill themselves from the device's own traffic, keyed
 *     by its hardware address, so the limit follows the device when its address changes and
 *     covers IPv6 too (Jio and many ISPs carry most traffic over IPv6)
 *   - a named download and upload limit, shared by IPv4 and IPv6
 *
 * Everything lives in one forwarding chain: it only touches traffic between the device and
 * the internet (or other devices), never the phone talking to the router, so a limit can't
 * lock anyone out of the router.
 *
 * Writing: the file is replaced through rpcd `file write`, checked with `fw4 check` (the
 * previous file is put back if it fails), then the firewall reloads.
 */

/// One device's limit, in megabits per second. Null means that direction is not limited.
class SpeedLimit {
  const SpeedLimit({required this.mac, this.ip, this.name = '', this.downMbps, this.upMbps});
  final String mac;

  /// The device's IPv4 address when the limit was set; only a head start, the sets learn the rest.
  final String? ip;
  final String name;
  final double? downMbps, upMbps;
}

/// What the router has for speed limits.
class SpeedLimitState {
  const SpeedLimitState(
      {required this.supported,
      this.limits = const [],
      this.offloading = false,
      this.fileText,
      this.firewallDefaults,
      this.needsPermission = false});

  /// The router's permission list (rpcd ACL) doesn't let this login write the rules file or
  /// run `fw4 check` yet: the updated permission file has to be installed once.
  final bool needsPermission;

  /// False when the router has no fw4 firewall (very old OpenWrt), so limits can't work.
  final bool supported;
  final List<SpeedLimit> limits;

  /// Firewall flow offloading is on: traffic skips the limiter, so limits don't hold.
  final bool offloading;

  /// The file as it is now (null: none yet), so a failed change can put it back.
  final String? fileText;

  /// The firewall `defaults` section, to turn offloading off.
  final String? firewallDefaults;

  static const unsupported = SpeedLimitState(supported: false);

  SpeedLimit? forMac(String mac) => limits.where((l) => l.mac == mac.toUpperCase()).firstOrNull;
}

class SpeedLimits {
  SpeedLimits._();

  static const path = '/etc/nftables.d/50-zashfi-limits.nft';

  /// `fw4 check` validates the whole firewall, including this file, without changing anything.
  static const check = ('/sbin/fw4', ['check']);

  /// The fastest limit the app offers; anything above is not really a limit on a home line.
  static const maxMbps = 1000.0;
  static const minMbps = 0.5;

  /// Choices shown as one-tap chips, in Mbps.
  static const presets = [2.0, 5.0, 10.0, 25.0, 50.0];

  static final _mac = RegExp(r'^[0-9A-F]{2}(:[0-9A-F]{2}){5}$');
  static final _ipv4 = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$');
  static final _line = RegExp(
      r'^# zashfi-limit mac=([0-9A-F:]{17}) ip=(\S+) down=(\d{1,7}) up=(\d{1,7}) name=([A-Za-z0-9-]{1,40})$');

  static bool _privateIpv4(String ip) {
    final m = _ipv4.firstMatch(ip);
    if (m == null) return false;
    final n = [for (var i = 1; i <= 4; i++) int.parse(m.group(i)!)];
    if (n.any((x) => x > 255)) return false;
    return n[0] == 10 || (n[0] == 172 && n[1] >= 16 && n[1] <= 31) || (n[0] == 192 && n[1] == 168);
  }

  /// Mbps to kilobytes per second, never below 1. 1 Mbps = 125 kB/s.
  static int kbytes(double mbps) {
    final v = (mbps * 125).round();
    return v < 1 ? 1 : v;
  }

  static double? _mbps(int kbytes) => kbytes <= 0 ? null : kbytes / 125;

  /// A label safe for the file: letters, digits and dashes.
  static String label(String name, String mac) {
    final s = name.trim().replaceAll(RegExp('[^A-Za-z0-9-]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
    if (s.isEmpty) return mac.replaceAll(':', '-');
    return s.length > 40 ? s.substring(0, 40) : s;
  }

  /// The limits written in the file. Anything the app didn't write is ignored.
  static List<SpeedLimit> parseFile(String? text) => [
        for (final raw in (text ?? '').split('\n'))
          if (_line.firstMatch(raw.trim()) case final m?)
            if (_mac.hasMatch(m.group(1)!))
              SpeedLimit(
                mac: m.group(1)!,
                ip: _privateIpv4(m.group(2)!) ? m.group(2) : null,
                downMbps: _mbps(int.parse(m.group(3)!)),
                upMbps: _mbps(int.parse(m.group(4)!)),
                name: m.group(5)!,
              ),
      ];

  /// The whole file for [limits]. The only way the app makes this file.
  static String render(List<SpeedLimit> limits) {
    final list = [...limits]..sort((a, b) => a.mac.compareTo(b.mac));
    final b = StringBuffer()
      ..writeln('# ZashFi speed limits. Made by the ZashFi app; change them in the app.')
      ..writeln('# Included by the firewall (fw4) inside table inet fw4.');
    for (final l in list) {
      final down = l.downMbps == null ? 0 : kbytes(l.downMbps!);
      final up = l.upMbps == null ? 0 : kbytes(l.upMbps!);
      b.writeln('# zashfi-limit mac=${l.mac} ip=${l.ip ?? '-'} down=$down up=$up name=${label(l.name, l.mac)}');
    }
    if (list.isEmpty) return b.toString();
    final rules = StringBuffer();
    for (final (i, l) in list.indexed) {
      final n = i + 1;
      final mac = l.mac.toLowerCase();
      b
        ..writeln()
        ..writeln('set zashfi_d${n}_v4 {')
        ..writeln('\ttype ipv4_addr')
        ..writeln('\tsize 64')
        ..writeln('\tflags dynamic, timeout')
        ..writeln('\ttimeout 1h');
      if (l.ip != null) b.writeln('\telements = { ${l.ip} }');
      b
        ..writeln('}')
        ..writeln()
        ..writeln('set zashfi_d${n}_v6 {')
        ..writeln('\ttype ipv6_addr')
        ..writeln('\tsize 64')
        ..writeln('\tflags dynamic, timeout')
        ..writeln('\ttimeout 1h')
        ..writeln('}');
      for (final (dir, mbps) in [('down', l.downMbps), ('up', l.upMbps)]) {
        if (mbps == null) continue;
        final k = kbytes(mbps);
        b
          ..writeln()
          ..writeln('limit zashfi_d${n}_$dir {')
          ..writeln('\trate over $k kbytes/second burst $k kbytes')
          ..writeln('}');
      }
      // Learn the device's addresses from what it sends; police its upload on the way.
      final up = l.upMbps == null ? '' : ' limit name "zashfi_d${n}_up" drop';
      rules
        ..writeln('\tether saddr $mac update @zashfi_d${n}_v4 { ip saddr }$up')
        ..writeln('\tether saddr $mac update @zashfi_d${n}_v6 { ip6 saddr }$up');
      if (l.downMbps != null) {
        rules
          ..writeln('\tip daddr @zashfi_d${n}_v4 limit name "zashfi_d${n}_down" drop')
          ..writeln('\tip6 daddr @zashfi_d${n}_v6 limit name "zashfi_d${n}_down" drop');
      }
    }
    b
      ..writeln()
      ..writeln('chain zashfi_limits {')
      ..writeln('\ttype filter hook forward priority filter - 5; policy accept;')
      ..write(rules)
      ..writeln('}');
    return b.toString();
  }

  /// True only for a file the app itself would write: what the router writer accepts.
  static bool isOwnFile(String text) => render(parseFile(text)) == text;

  /// Reads the file (null when there is none) and the firewall settings.
  static Future<SpeedLimitState> load(RouterReader reader) async {
    final acl = await reader.optional('session', 'access');
    final caps = acl == null ? null : Capabilities.parse(acl);
    final allowed = caps == null ||
        (caps.file(path, 'write') && caps.file(path, 'read') && caps.file('${check.$1} ${check.$2.join(' ')}', 'exec'));
    final text = allowed ? await reader.readFile(path) : null;
    final fw = await reader.uci('firewall', required: false);
    return parse(text, fw, supported: true, needsPermission: !allowed);
  }

  static SpeedLimitState parse(String? text, UciConfig? firewall, {bool supported = true, bool needsPermission = false}) {
    final fwDefaults = firewall?.ofType('defaults').firstOrNull;
    final offloading = (fwDefaults?.flag('flow_offloading') ?? false) || (fwDefaults?.flag('flow_offloading_hw') ?? false);
    return SpeedLimitState(
        supported: supported,
        limits: parseFile(text),
        offloading: offloading,
        fileText: text,
        firewallDefaults: fwDefaults?.id,
        needsPermission: needsPermission);
  }

  static String mbpsText(double mbps) =>
      mbps >= 10 || mbps == mbps.roundToDouble() ? '${mbps.round()} Mbps' : '${mbps.toStringAsFixed(1)} Mbps';

  static String describe(SpeedLimit? l) {
    if (l == null || (l.downMbps == null && l.upMbps == null)) return 'No limit';
    if (l.downMbps != null && l.downMbps == l.upMbps) return mbpsText(l.downMbps!);
    return [
      if (l.downMbps != null) '${mbpsText(l.downMbps!)} down',
      if (l.upMbps != null) '${mbpsText(l.upMbps!)} up',
    ].join(', ');
  }

  static String? _check(double? mbps, String what) {
    if (mbps == null) return null;
    if (mbps.isNaN || mbps < minMbps) return '$what must be at least ${minMbps.toStringAsFixed(1)} Mbps.';
    if (mbps > maxMbps) return '$what can be at most ${maxMbps.round()} Mbps.';
    return null;
  }

  static const _offloadingNote = 'Fast forwarding (flow offloading) is on in the firewall, so traffic skips the limit '
      'and it will not hold. Turn flow offloading off in the firewall settings first.';

  static ChangePlan _plan(SpeedLimitState state, List<SpeedLimit> next, String title, ChangeLine line, List<String> notes) =>
      ChangePlan(
        title: title,
        lines: [line],
        ops: const [],
        fileWrite: FileWrite(path, render(next), previous: state.fileText),
        note: notes.join(' '),
      );

  /// Sets (or changes) the limit of one device.
  static PlanResult set(SpeedLimitState state, String mac, String deviceName,
      {String? ip, double? downMbps, double? upMbps}) {
    final m = mac.trim().toUpperCase();
    if (!state.supported) return const PlanInvalid("This router's firewall is too old for speed limits.");
    if (!_mac.hasMatch(m)) return const PlanInvalid('This device has no usable hardware address.');
    if (downMbps == null && upMbps == null) return const PlanInvalid('Choose a download or upload limit.');
    final problem = _check(downMbps, 'Download') ?? _check(upMbps, 'Upload');
    if (problem != null) return PlanInvalid(problem);
    final existing = state.forMac(m);
    final next = SpeedLimit(
        mac: m, ip: ip != null && _privateIpv4(ip.trim()) ? ip.trim() : null, name: deviceName, downMbps: downMbps, upMbps: upMbps);
    return PlanReady(_plan(
      state,
      [...state.limits.where((l) => l.mac != m), next],
      'Limit the speed of $deviceName?',
      ChangeLine('Speed limit', describe(existing), describe(next)),
      [
        'Other devices keep their full speed. The limit stays after a restart.',
        if (state.offloading) _offloadingNote,
      ],
    ));
  }

  static PlanResult clear(SpeedLimitState state, String mac, String deviceName) {
    final existing = state.forMac(mac);
    if (existing == null) return PlanInvalid('$deviceName has no speed limit.');
    return PlanReady(_plan(
      state,
      state.limits.where((l) => l.mac != existing.mac).toList(),
      'Remove the speed limit for $deviceName?',
      ChangeLine('Speed limit', describe(existing), 'No limit'),
      const [],
    ));
  }

  /// Turns firewall flow offloading off so limits hold. Kept only if the router still answers.
  static PlanResult turnOffOffloading(SpeedLimitState state) {
    final section = state.firewallDefaults;
    if (!state.offloading || section == null) return const PlanInvalid('Fast forwarding is already off.');
    return PlanReady(ChangePlan(
      title: 'Turn off fast forwarding?',
      lines: const [ChangeLine('Fast forwarding (flow offloading)', 'On', 'Off')],
      ops: [UciSet('firewall', section, const {'flow_offloading': '0', 'flow_offloading_hw': '0'})],
      reloadFirewall: true,
      note: 'Speed limits only work with this off. On most home lines you will not notice a difference; '
          'on very fast fibre the router may work a little harder.',
    ));
  }
}
