import 'dart:math' as math;
import 'dart:ui' show PathMetric;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart' hide FormField;

import '../../../ui/common/common.dart';
import '../../../ui/components/sf_components.dart';
import '../../../ui/theme/theme.dart';
import '../../router/feature_models.dart';
import '../../router/phase3.dart';
import '../devices.dart';
import '../makers.dart';
import 'device_layouts.dart';
import 'devices_screens.dart';

/// The Devices page as a live family tree: internet, router, one branch per connection type and
/// the devices under it, with traffic running down each branch. The chosen device stays open in
/// a desk that waits at the bottom and pulls up for every control.
class DeviceTreeScreen extends StatelessWidget {
  const DeviceTreeScreen({
    super.key,
    required this.holder,
    required this.onSignInAgain,
    required this.filter,
    required this.onFilterChange,
    required this.kind,
    required this.onKindChange,
    required this.liveTraffic,
    required this.selectedMac,
    required this.onSelect,
    required this.desk,
    required this.layout,
    required this.onLayoutChange,
  });
  final LoadHolder<DeviceList> holder;
  final VoidCallback onSignInAgain;
  final String filter, kind;
  final ValueChanged<String> onFilterChange, onKindChange, onSelect;
  final FeatureView? liveTraffic;
  final String? selectedMac;

  /// The device page for [Device], laid out for the desk's scroll controller.
  final Widget Function(DeviceList list, Device device, ScrollController controller) desk;
  final DeviceLayout layout;
  final ValueChanged<DeviceLayout> onLayoutChange;

  @override
  Widget build(BuildContext context) => LoadStateView<DeviceList>(
        holder: holder,
        onSignInAgain: onSignInAgain,
        content: (context, list, _) => _content(context, list),
      );

  Widget _content(BuildContext context, DeviceList list) {
    final c = SfTheme.of(context);
    final base = list.devices;
    final active = activeMacs(list, liveTraffic);
    bool now(Device d) => isShownByDefault(d, active);
    final matching = filterDevices(base, filter, kind);
    final shown = matching.where(now).toList();
    final later = matching.where((d) => !now(d)).toList();
    double? rate(Device d) => d.online && !d.blocked ? matchDeviceRate(d, base, liveTraffic) : 0;
    final selected = base.where((d) => d.mac == selectedMac).firstOrNull ??
        (stableSorted(base.where((d) => d.online && d.hasName && now(d)).toList(), (a, b) => (rate(b) ?? 0).compareTo(rate(a) ?? 0)).firstOrNull ??
            shown.firstOrNull ??
            base.firstOrNull);
    final picture = liveTraffic?.bandwidth;
    final down = picture == null ? null : '↓ ${RealtimeStats.rateText(picture.totalDownBytesPerSec)}';
    final networks = <String, DeviceNetwork>{};
    for (final n in base.map((d) => d.network).whereType<DeviceNetwork>()) {
      networks.putIfAbsent(n.key, () => n);
    }
    final top = ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 0), shrinkWrap: true, physics: const NeverScrollableScrollPhysics(), children: [
      Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        Expanded(child: Text('Devices', style: SfText.big.copyWith(color: c.ink))),
      ]),
      Text(
          [
            active == null ? '${list.online} online' : '${base.where(now).length} active now',
            if (picture != null) '↓ ${RealtimeStats.rateText(picture.totalDownBytesPerSec)}  ↑ ${RealtimeStats.rateText(picture.totalUpBytesPerSec)}',
          ].join(' · '),
          style: SfText.mono.copyWith(color: c.muted)),
      const SizedBox(height: 10),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final l in DeviceLayout.values)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(selected: layout == l, onSelected: (_) => onLayoutChange(l), label: Text(l.label)),
            ),
        ]),
      ),
      const SizedBox(height: 8),
      if (base.isNotEmpty) ...[
        DeviceFilterField(value: filter, onChanged: onFilterChange),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            for (final (id, label) in [
              ('All devices', 'All'),
              ('Online', 'Online'),
              for (final n in networks.values) (n.key, n.label),
              ('Wi-Fi', 'Wi-Fi'),
              ('Wired', 'Wired'),
            ])
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: FilterChip(selected: kind == id, onSelected: (_) => onKindChange(id), label: Text(label)),
              ),
          ]),
        ),
      ],
    ]);
    return ColoredBox(
      color: c.bg,
      child: LayoutBuilder(builder: (context, box) {
        final peek = math.min(0.42, 200 / math.max(box.maxHeight, 1));
        return Stack(children: [
          Positioned.fill(
            child: SingleChildScrollView(
              key: const PageStorageKey('device-tree'),
              padding: EdgeInsets.only(bottom: box.maxHeight * peek + 24),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                top,
                const SizedBox(height: 14),
                if (shown.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Note(base.isEmpty
                        ? 'No devices found.'
                        : later.isNotEmpty && filter.isEmpty
                            ? 'Nothing is connected right now.'
                            : 'No device matches "$filter".'),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: switch (layout) {
                      DeviceLayout.sections => DeviceSections(devices: shown, rateOf: rate, selectedMac: selected?.mac, onSelect: onSelect, downText: down),
                      DeviceLayout.wrapped => DeviceChipTree(devices: shown, rateOf: rate, selectedMac: selected?.mac, onSelect: onSelect, downText: down),
                      DeviceLayout.named => DeviceNamedFirst(devices: shown, rateOf: rate, selectedMac: selected?.mac, onSelect: onSelect, downText: down),
                      _ => LiveDeviceTree(devices: shown, rateOf: rate, selectedMac: selected?.mac, onSelect: onSelect, downText: down),
                    },
                  ),
                if (later.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  InactiveDevices(devices: later, selectedMac: selected?.mac, onSelect: onSelect, forceOpen: filter.trim().isNotEmpty),
                ],
                if (active == null && base.isNotEmpty)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: Note('Checking which devices are connected right now. Until then every device the router remembers is shown.'),
                  ),
                if (!list.wifiKnown)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: Note('The router did not say which devices are on Wi-Fi, so they sit under "Not reported".'),
                  ),
              ]),
            ),
          ),
          if (selected != null)
            DraggableScrollableSheet(
              key: const ValueKey('device-desk'),
              initialChildSize: peek,
              minChildSize: peek,
              maxChildSize: 0.92,
              snap: true,
              builder: (context, controller) => _Desk(
                child: desk(list, selected, controller),
              ),
            ),
        ]);
      }),
    );
  }
}

class _Desk extends StatelessWidget {
  const _Desk({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.bg,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        boxShadow: const [BoxShadow(color: Color(0x1F191830), blurRadius: 16, offset: Offset(0, -2))],
      ),
      child: Column(children: [
        Semantics(
          label: 'Device desk. Drag up for every control.',
          child: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Container(width: 40, height: 5, decoration: BoxDecoration(color: c.line, borderRadius: BorderRadius.circular(3))),
          ),
        ),
        Expanded(child: ClipRect(child: child)),
      ]),
    );
  }
}

/// Internet → router → branches → devices, laid out on a fixed grid so the painter and the
/// boxes agree on every position. Dots run down each device's branch; how many and how fast
/// follows its live speed, and paused or offline branches stay still.
class LiveDeviceTree extends StatefulWidget {
  const LiveDeviceTree({
    super.key,
    required this.devices,
    required this.rateOf,
    required this.selectedMac,
    required this.onSelect,
    this.downText,
  });
  final List<Device> devices;
  /// Live speed in bytes a second; null when the router gave no reading for it.
  final double? Function(Device) rateOf;
  final String? selectedMac;
  final ValueChanged<String> onSelect;
  final String? downText;
  @override
  State<LiveDeviceTree> createState() => _LiveDeviceTreeState();
}

class _LiveDeviceTreeState extends State<LiveDeviceTree> with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_onTick);
  final _frame = ValueNotifier<int>(0);
  final Map<String, double> _phase = {};
  Duration _last = Duration.zero;
  MakerTable? _makers = Makers.cached;

  /// Branches whose unnamed devices are unfolded.
  final Set<Connection> _open = {};

  @override
  void initState() {
    super.initState();
    if (_makers == null) {
      Makers.load().then((t) {
        if (mounted) setState(() => _makers = t);
      }, onError: (_) {});
    }
  }

  static const internetY = 0.0, routerY = 62.0, branchY = 122.0, firstY = 186.0, step = 60.0;
  static const internetH = 40.0, routerH = 34.0, branchH = 32.0, deviceH = 44.0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (still && _ticker.isActive) _ticker.stop();
    if (!still && !_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  void _onTick(Duration now) {
    final dt = _last == Duration.zero ? 0.0 : (now - _last).inMicroseconds / 1e6;
    _last = now;
    for (final d in widget.devices) {
      final speed = _speed(widget.rateOf(d) ?? 0);
      if (speed > 0) _phase[d.mac] = ((_phase[d.mac] ?? 0) + speed * dt * 0.36) % 1;
    }
    _frame.value++;
  }

  /// 0 when idle, rising to 1 at about 1 MB/s.
  static double _speed(double bytesPerSec) => bytesPerSec <= 0 ? 0 : (0.15 + bytesPerSec / 1000000).clamp(0.0, 1.0);

  @override
  void dispose() {
    _ticker.dispose();
    _frame.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final branches = [
      for (final (conn, label) in deviceBranches)
        if (widget.devices.any((d) => _branchOf(d) == conn)) (conn, label, widget.devices.where((d) => _branchOf(d) == conn).toList()),
    ];
    return LayoutBuilder(builder: (context, box) {
      final n = branches.length;
      final colW = math.max(box.maxWidth / n, 92.0);
      final width = colW * n;
      final cx = width / 2;
      final boxW = math.min(colW - 10, 160.0);
      final lines = <_Branch>[];
      final children = <Widget>[];
      var rowsUsed = 0;
      Widget node(double x, double y, double w, double h, String title, String? sub, Color border,
              {Color? fill, Color? ink, VoidCallback? onTap, String? semantics, bool faded = false}) =>
          Positioned(
            left: x - w / 2,
            top: y,
            width: w,
            height: h,
            child: Semantics(
              button: onTap != null,
              label: semantics,
              child: Material(
                color: fill ?? c.surface,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: BorderSide(color: border, width: 2)),
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: onTap,
                  child: Opacity(
                    opacity: faded ? 0.6 : 1,
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Text(title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontFamily: sfBodyFont, fontWeight: FontWeight.w600, fontSize: 12.5, color: ink ?? c.ink)),
                      ),
                      if (sub != null)
                        Text(sub, maxLines: 1, style: SfText.mono.copyWith(fontSize: 10.5, height: 1.3, color: (ink ?? c.muted).withValues(alpha: 0.85))),
                    ]),
                  ),
                ),
              ),
            ),
          );
      children.add(node(cx, internetY, 130, internetH, 'Internet', widget.downText, c.bad));
      children.add(node(cx, routerY, 140, routerH, 'ZashFi router', null, c.ink));
      for (var i = 0; i < n; i++) {
        final (_, label, devices) = branches[i];
        final bx = colW * (i + 0.5);
        children.add(node(bx, branchY, math.min(boxW, 110), branchH, label, null, c.accent));
        final named = devices.where((d) => d.hasName).toList();
        final unnamed = devices.where((d) => !d.hasName).toList()
          ..sort((a, b) => (a.onlyLinkLocal ? 1 : 0).compareTo(b.onlyLinkLocal ? 1 : 0));
        final grouped = unnamed.length >= 2;
        final conn = branches[i].$1;
        final open = !grouped || _open.contains(conn) || unnamed.any((d) => d.mac == widget.selectedMac);
        var k = 0;
        void leaf(Device d) {
          final y = firstY + k++ * step;
          final rate = widget.rateOf(d);
          final chosen = d.mac == widget.selectedMac;
          final state = !d.online
              ? 'Offline'
              : d.blocked
                  ? 'Paused'
                  : rate == null
                      ? (d.hasName ? 'Online' : (d.onlyLinkLocal ? 'IPv6 only' : d.ip))
                      : RealtimeStats.rateText(rate);
          final title = deviceLabel(d.name, d.ip, d.mac, _makers);
          lines.add(_Branch(d.mac, chosen, Offset(cx, internetY + internetH), Offset(bx, branchY + branchH), Offset(bx, y), cx, routerY, routerH, bx, branchY));
          children.add(node(bx, y, boxW, deviceH, title, state,
              chosen ? c.accent : d.blocked ? c.warn : d.online ? c.muted.withValues(alpha: 0.45) : c.line,
              fill: chosen ? c.accent : null,
              ink: chosen ? c.accentInk : (d.hasName ? null : c.muted),
              faded: !d.online && !chosen,
              onTap: () => widget.onSelect(d.mac),
              semantics: '$title, $state'));
        }

        named.forEach(leaf);
        if (grouped) {
          final y = firstY + k++ * step;
          lines.add(_Branch('group-$i', false, Offset(cx, internetY + internetH), Offset(bx, branchY + branchH), Offset(bx, y), cx, routerY, routerH, bx, branchY));
          children.add(node(bx, y, boxW, deviceH, '${unnamed.length} unnamed ${open ? '▾' : '▸'}', open ? 'Tap to fold' : 'Tap to show',
              c.line,
              fill: c.sunk,
              ink: c.muted,
              onTap: () => setState(() => _open.contains(conn) ? _open.remove(conn) : _open.add(conn)),
              semantics: '${unnamed.length} devices without a name. ${open ? 'Tap to fold them' : 'Tap to show them'}.'));
        }
        if (open) unnamed.forEach(leaf);
        rowsUsed = math.max(rowsUsed, k);
      }
      final rates = {for (final d in widget.devices) d.mac: _speed(widget.rateOf(d) ?? 0)};
      final tree = SizedBox(
        width: width,
        height: firstY + rowsUsed * step,
        child: Stack(children: [
          Positioned.fill(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _FlowPainter(
                  branches: lines,
                  phase: _phase,
                  speed: rates,
                  frame: _frame,
                  line: c.muted.withValues(alpha: 0.4),
                  accent: c.accent,
                  moving: _ticker.isActive,
                ),
              ),
            ),
          ),
          ...children,
        ]),
      );
      return width > box.maxWidth + 1 ? SingleChildScrollView(scrollDirection: Axis.horizontal, child: tree) : tree;
    });
  }
}

Connection _branchOf(Device d) => d.connection;

class _Branch {
  _Branch(this.mac, this.chosen, Offset from, Offset branchBottom, Offset device, double cx, double routerY, double routerH, double bx, double branchY)
      : path = Path()
          ..moveTo(from.dx, from.dy)
          ..lineTo(cx, routerY + routerH)
          ..lineTo(bx, branchY)
          ..lineTo(branchBottom.dx, branchBottom.dy)
          ..lineTo(device.dx, device.dy);
  final String mac;
  final bool chosen;
  final Path path;
  late final PathMetric metric = path.computeMetrics().first;
}

class _FlowPainter extends CustomPainter {
  _FlowPainter({
    required this.branches,
    required this.phase,
    required this.speed,
    required this.frame,
    required this.line,
    required this.accent,
    required this.moving,
  }) : super(repaint: frame);
  final List<_Branch> branches;
  final Map<String, double> phase, speed;
  final ValueNotifier<int> frame;
  final Color line, accent;
  final bool moving;

  @override
  void paint(Canvas canvas, Size size) {
    final plain = Paint()
      ..color = line
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    final bold = Paint()
      ..color = accent
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke;
    for (final b in branches.where((b) => !b.chosen)) {
      canvas.drawPath(b.path, plain);
    }
    for (final b in branches.where((b) => b.chosen)) {
      canvas.drawPath(b.path, bold);
    }
    if (!moving) return;
    final dot = Paint()..color = accent;
    final soft = Paint()..color = accent.withValues(alpha: 0.55);
    for (final b in branches) {
      final s = speed[b.mac] ?? 0;
      if (s <= 0) continue;
      final count = b.chosen ? 6 : 4;
      final shown = math.min(1.0, 0.3 + s);
      final len = b.metric.length;
      for (var j = 0; j < count; j++) {
        final t = ((phase[b.mac] ?? 0) + j / count) % 1;
        if ((t * count) % 1 > shown) continue;
        final p = b.metric.getTangentForOffset(t * len)?.position;
        if (p != null) canvas.drawCircle(p, b.chosen ? 3.4 : 2.6, b.chosen ? dot : soft);
      }
    }
  }

  @override
  bool shouldRepaint(_FlowPainter old) => true;
}
