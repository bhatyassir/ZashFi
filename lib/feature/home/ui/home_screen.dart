import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart' hide FormField;

import '../../../ui/common/common.dart';
import '../../../ui/components/sf_components.dart';
import '../../../ui/icons/sf_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../devices/devices.dart';
import '../../router/feature_models.dart';
import '../../router/phase3.dart';
import '../../toolkit/temperature.dart';
import '../home_models.dart';
import '../home_parsers.dart';
import '../home_state.dart';

/// Native Home dashboard (blueprint M7). Read-only. Refreshes only while it is on screen and
/// the app is in the foreground.
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.stateHolder,
    required this.routerHost,
    required this.onOpenRouterTab,
    required this.onSignInAgain,
    required this.onReconnect,
    this.onOpenFeature,
    this.onOpenWifi,
    this.onAllWifi,
    this.connectedDevices = const [],
    this.liveTraffic,
    this.onDevice,
  });
  final HomeStateHolder stateHolder;
  final String routerHost;
  final VoidCallback onOpenRouterTab, onSignInAgain, onReconnect;
  final ValueChanged<String>? onOpenFeature;
  final ValueChanged<WifiNetworkKey?>? onOpenWifi;
  final VoidCallback? onAllWifi;
  final List<Device> connectedDevices;
  final FeatureView? liveTraffic;
  final ValueChanged<String>? onDevice;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int minutes = 1;

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final h = widget.stateHolder;
    return ColoredBox(
      color: c.bg,
      child: Poll(
        run: h.pollWhileActive,
        keyValue: h,
        child: Watch<HomeUiState>(h.state, (context, s) => switch (s) {
              HomeLoading() => const LoadingView('Reading router status'),
              HomeLoaded(:final dashboard) || HomeDemoData(:final dashboard) => Watch<int?>(
                  h.cpuTemperature, (context, temp) => _dashboard(context, dashboard, temp)),
              HomeSessionExpired() => MessageView(
                  title: 'Signed out',
                  body: 'Your session on the router has ended. Sign in again to continue.',
                  action: 'Sign in again',
                  onAction: widget.onSignInAgain),
              HomeRouterUnreachable() => MessageView(
                  title: "Can't reach the router",
                  body: "Check that this phone is on the router's Wi-Fi or your VPN is connected.",
                  action: 'Reconnect',
                  onAction: widget.onReconnect),
              HomeNotPermitted() => MessageView(
                  title: 'Not allowed',
                  body: "This account is not allowed to read the router's status. The Router tab still works.",
                  action: 'Open Router tab',
                  onAction: widget.onOpenRouterTab),
              HomeFeatureNotInstalled() => MessageView(
                  title: 'Status not available',
                  body: 'This router does not offer the status information Home needs. The Router tab still works.',
                  action: 'Open Router tab',
                  onAction: widget.onOpenRouterTab),
            }),
      ),
    );
  }

  Widget _dashboard(BuildContext context, HomeDashboard d, int? cpuTemperature) {
    final c = SfTheme.of(context);
    final openFeature = widget.onOpenFeature ?? (_) {};
    final devices = widget.connectedDevices;
    final ranked = stableSorted(
      devices.where((it) => it.online).map((it) => (it, matchDeviceRate(it, devices, widget.liveTraffic))).toList(),
      (a, b) {
        final r = (b.$2 ?? -1.0).compareTo(a.$2 ?? -1.0);
        return r != 0 ? r : a.$1.name.toLowerCase().compareTo(b.$1.name.toLowerCase());
      },
    ).take(3).toList();
    final showTemp = cpuTemperature != null && !d.stale;
    final radios = d.radios;
    return PageScroll(spacing: 12, children: [
      PageHeading('Network overview',
          subtitle: '${d.routerName} · ${widget.routerHost}',
          status: d.stale ? 'Last known status' : (d.internetUp ? 'Internet online' : 'Internet offline'),
          tone: d.stale ? PillTone.warn : (d.internetUp ? PillTone.ok : PillTone.off)),
      if (d.stale) SfBanner('Showing the last values. The router did not answer.', background: c.warnSoft, foreground: c.warn),
      SfCard(spacing: 12, children: [
        Row(children: [
          const Expanded(child: SectionTitle('Internet traffic')),
          HistoryRange(minutes: minutes, onRange: (m) => setState(() => minutes = m)),
        ]),
        Row(children: [
          Expanded(child: TrafficReading('↓ Download', _graphRate(d.downloadBps), c.accent)),
          const SizedBox(width: 14),
          Expanded(child: TrafficReading('↑ Upload', _graphRate(d.uploadBps), c.warn)),
        ]),
        if (d.downloadHistoryBps.length >= 2 && d.downloadBps != null && d.uploadBps != null) ...[
          Semantics(
            label: 'Download and upload history over $minutes minutes',
            child: SizedBox(
                height: 133,
                child: TrafficGraph(
                    times: d.historyTimesMs, down: d.downloadHistoryBps, up: d.uploadHistoryBps, windowMs: minutes * 60000)),
          ),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text(minutes == 1 ? '60 sec ago' : '5 min ago', style: SfText.mono.copyWith(color: c.muted)),
            Text('Now', style: SfText.mono.copyWith(color: c.muted)),
          ]),
        ] else
          Text(
              d.downloadBps == null && d.downloadHistoryBps.isNotEmpty
                  ? 'Traffic data unavailable'
                  : 'Collecting traffic history…',
              style: SfText.sub.copyWith(color: c.muted)),
        const SfDivider(),
        Row(children: [
          Expanded(
              child: Text(
                  d.totalBytesSinceStart == null
                      ? ''
                      : '${HomeParsers.formatBytes(d.totalBytesSinceStart!)} since router start',
                  style: SfText.sub.copyWith(color: c.muted))),
          const SizedBox(width: 8),
          PageLink('Who is using it?', onTap: () => openFeature('bandwidth')),
        ]),
      ]),
      if (radios.isNotEmpty)
        SfCard(spacing: 8, children: [
          const SectionTitle('Wi-Fi networks'),
          for (var i = 0; i < radios.length; i += 2)
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              for (final r in radios.skip(i).take(2)) ...[
                if (r != radios[i]) const SizedBox(width: 8),
                Expanded(
                    child: WifiNetworkCard(
                        name: r.ssid,
                        band: r.band,
                        channel: r.channel,
                        enabled: r.up,
                        clients: r.clients,
                        onTap: () => widget.onOpenWifi?.call(r.key))),
              ],
              if (i + 1 >= radios.length) ...[const SizedBox(width: 8), const Expanded(child: SizedBox())],
            ]),
          PageLink('All Wi-Fi settings', onTap: widget.onAllWifi ?? () {}),
        ]),
      SfCard(spacing: 8, children: [
        Row(children: [
          const Expanded(child: SectionTitle('System health')),
          const SizedBox(width: 8),
          PageLink('Details', onTap: () => openFeature('health')),
        ]),
        Row(children: [
          Expanded(
              child: MetricTile('CPU', d.cpuUsedPct == null ? '—' : '${d.cpuUsedPct}%', percent: d.cpuUsedPct)),
          const SizedBox(width: 8),
          Expanded(child: MetricTile('Memory', '${d.memUsedPct}%', percent: d.memUsedPct, blue: true)),
          const SizedBox(width: 8),
          Expanded(
              child: showTemp
                  ? MetricTile('CPU temp', '${(cpuTemperature / 1000.0).toStringAsFixed(1)}°C')
                  : MetricTile('Uptime', d.uptimeText)),
        ]),
        if (showTemp) Text('Uptime ${d.uptimeText}', style: SfText.sub.copyWith(color: c.muted)),
        if (showTemp && cpuTemperature / 1000.0 >= RouterTemperature.warmAt)
          Builder(builder: (context) {
            final t = RouterTemperature([TempSensor('Processor', cpuTemperature / 1000.0)]);
            final hot = t.level == TempLevel.hot;
            return SfBanner(t.advice, background: hot ? c.badSoft : c.warnSoft, foreground: hot ? c.bad : c.warn);
          }),
      ]),
      SfCard(spacing: 4, children: [
        Row(children: [
          const Expanded(child: SectionTitle('Top connected devices')),
          const SizedBox(width: 8),
          PageLink(d.clients == null ? 'Devices' : '${d.clients!.total} devices', onTap: widget.onOpenRouterTab),
        ]),
        if (ranked.isEmpty) Text('No connected devices to show.', style: SfText.sub.copyWith(color: c.muted)),
        for (final (device, rate) in ranked)
          SfListRow(
            title: device.name,
            subtitle: device.connection.label,
            icon: SfIcons.devices,
            trailing: rate == null ? null : Text(RealtimeStats.rateText(rate), style: SfText.mono.copyWith(color: c.muted)),
            onTap: () => widget.onDevice?.call(device.mac),
          ),
      ]),
    ]);
  }
}

String _graphRate(double? bps) {
  if (bps == null) return '—';
  final (v, u) = HomeParsers.formatRate(bps);
  return '$v $u';
}

/// The chart shows the line this far behind "now", so a new point is always ready before it shows.
const _graphDelayMs = 2000;

/// Download (filled) and upload (line) on one scale. Points sit at the time they were measured;
/// the chart moves with the phone's clock on every frame, so it glides at one steady speed.
class TrafficGraph extends StatefulWidget {
  const TrafficGraph({super.key, required this.times, required this.down, required this.up, required this.windowMs});
  final List<int> times;
  final List<double> down, up;
  final int windowMs;
  @override
  State<TrafficGraph> createState() => _TrafficGraphState();
}

class _TrafficGraphState extends State<TrafficGraph> with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final _clock = ValueNotifier<int>(DateTime.now().millisecondsSinceEpoch);

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((_) => _clock.value = DateTime.now().millisecondsSinceEpoch)..start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final times = widget.times;
    final last = times.isEmpty ? 0 : times.last;
    var first = times.indexWhere((t) => t >= last - widget.windowMs);
    if (first < 0) first = 0;
    final shown = [...widget.down.skip(first), ...widget.up.skip(first)];
    final target = math.max(shown.isEmpty ? 0.0 : shown.reduce(math.max), 1.0) * 1.15;
    return TweenAnimationBuilder<double>(
      tween: Tween(end: target),
      duration: const Duration(milliseconds: 800),
      builder: (context, max, _) => ClipRect(
        child: CustomPaint(
          size: Size.infinite,
          painter: _GraphPainter(widget.times, widget.down, widget.up, widget.windowMs, max, _clock, c),
        ),
      ),
    );
  }
}

class _GraphPainter extends CustomPainter {
  _GraphPainter(this.times, this.down, this.up, this.windowMs, this.max, this.clock, this.c) : super(repaint: clock);
  final List<int> times;
  final List<double> down, up;
  final int windowMs;
  final double max;
  final ValueNotifier<int> clock;
  final SfColors c;

  @override
  void paint(Canvas canvas, Size size) {
    final n = math.min(times.length, down.length);
    if (n < 2) return;
    final w = size.width, h = size.height;
    final shownNow = clock.value - _graphDelayMs;
    double x(int t) => w - (shownNow - t) / windowMs * w;
    double y(double v) => h - 2 - (h - 6) * (v / max).clamp(0.0, 1.0);
    final grid = Paint()
      ..color = c.line
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, h / 3), Offset(w, h / 3), grid);
    canvas.drawLine(Offset(0, h * 2 / 3), Offset(w, h * 2 / 3), grid);

    Path smooth(List<double> values) {
      final p = Path();
      final m = math.min(values.length, n);
      for (var i = 0; i < m; i++) {
        final px = x(times[i]), py = y(values[i]);
        if (i == 0) {
          p.moveTo(px, py);
        } else {
          final qx = x(times[i - 1]), qy = y(values[i - 1]);
          final mx = (qx + px) / 2;
          p.cubicTo(mx, qy, mx, py, px, py);
        }
      }
      return p;
    }

    final line = smooth(down);
    final area = Path()
      ..addPath(line, Offset.zero)
      ..lineTo(x(times[n - 1]), h)
      ..lineTo(x(times[0]), h)
      ..close();
    canvas.drawPath(area, Paint()..color = c.accentSoft);
    Paint stroke(Color color, double width) => Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(line, stroke(c.accent, 2));
    if (up.length >= 2) canvas.drawPath(smooth(up), stroke(c.warn, 1.5));
  }

  @override
  bool shouldRepaint(_GraphPainter old) =>
      old.max != max || !identical(old.times, times) || !identical(old.down, down) || old.windowMs != windowMs || old.c != c;
}
