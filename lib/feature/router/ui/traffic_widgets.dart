import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart' hide FormField;

import '../../../ui/components/sf_components.dart';
import '../../../ui/theme/theme.dart';
import '../bandwidth_meter.dart';
import '../phase3.dart';

/// Download (accent) and upload (warn) lines over the last [minutes].
class TrafficChart extends StatelessWidget {
  const TrafficChart({super.key, required this.samples, required this.minutes, this.height = 106});
  final List<TrafficSample> samples;
  final int minutes;
  final double height;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return SizedBox(
      height: height,
      width: double.infinity,
      child: CustomPaint(painter: _ChartPainter(samples, minutes, c.accent, c.warn, c.muted.withValues(alpha: 0.2))),
    );
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter(this.samples, this.minutes, this.down, this.up, this.grid);
  final List<TrafficSample> samples;
  final int minutes;
  final Color down, up, grid;

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (var i = 0; i <= 4; i++) {
      final y = i / 4 * size.height;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }
    if (samples.isEmpty) return;
    final period = minutes * 60000000000;
    final right = samples.last.timeNs;
    final visible = samples.where((s) => right - s.timeNs <= period).toList();
    if (visible.length < 2) return;
    final peak = math.max(1.0, visible.map((s) => math.max(s.downBytesPerSec, s.upBytesPerSec)).reduce(math.max));
    Offset point(TrafficSample s, double rate) =>
        Offset((period - (right - s.timeNs)) / period * size.width, size.height * (1 - rate / peak * 0.87));
    final dp = Paint()
      ..color = down
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final upP = Paint()
      ..color = up
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i + 1 < visible.length; i++) {
      final a = visible[i], b = visible[i + 1];
      if (b.timeNs - a.timeNs <= 10000000000) {
        canvas.drawLine(point(a, a.downBytesPerSec), point(b, b.downBytesPerSec), dp);
        canvas.drawLine(point(a, a.upBytesPerSec), point(b, b.upBytesPerSec), upP);
      }
    }
  }

  @override
  bool shouldRepaint(_ChartPainter old) => !identical(old.samples, samples) || old.minutes != minutes || old.down != down;
}

/// Current download and upload with a 1 or 5 minute chart.
class TrafficPanel extends StatefulWidget {
  const TrafficPanel({super.key, required this.title, required this.down, required this.up, required this.history});
  final String title;
  final double down, up;
  final List<TrafficSample> history;
  @override
  State<TrafficPanel> createState() => _TrafficPanelState();
}

class _TrafficPanelState extends State<TrafficPanel> {
  int _minutes = 1;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return SfCard(spacing: 12, children: [
      Row(children: [
        Expanded(child: SectionTitle(widget.title)),
        HistoryRange(minutes: _minutes, onRange: (m) => setState(() => _minutes = m)),
      ]),
      Row(children: [
        Expanded(child: TrafficReading('↓ Download', RealtimeStats.rateText(widget.down), c.accent)),
        const SizedBox(width: 10),
        Expanded(child: TrafficReading('↑ Upload', RealtimeStats.rateText(widget.up), c.warn)),
      ]),
      if (widget.history.length >= 2) ...[
        TrafficChart(samples: widget.history, minutes: _minutes),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Text(_minutes == 1 ? '60 sec ago' : '5 min ago', style: SfText.mono.copyWith(color: c.muted)),
          Text('Now', style: SfText.mono.copyWith(color: c.muted)),
        ]),
      ] else
        Text('Collecting traffic history…', style: SfText.sub.copyWith(color: c.muted)),
    ]);
  }
}

class RatePair extends StatelessWidget {
  const RatePair(this.down, this.up, {super.key});
  final double down, up;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisSize: MainAxisSize.min, children: [
      Text('↓ ${RealtimeStats.rateText(down)}', style: SfText.sub.copyWith(color: c.accent)),
      Text('↑ ${RealtimeStats.rateText(up)}', style: SfText.sub.copyWith(color: c.warn)),
    ]);
  }
}

class ShareBar extends StatelessWidget {
  const ShareBar(this.rate, this.total, {super.key});
  final double rate, total;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final fill = total > 0 ? (rate / total).clamp(0.0, 1.0) : 0.0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(58, 0, 12, 9),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: SizedBox(
          height: 4,
          child: Stack(children: [
            Container(color: c.line),
            FractionallySizedBox(widthFactor: fill, child: Container(color: c.accent)),
          ]),
        ),
      ),
    );
  }
}

/// A rate that glides to each new reading instead of jumping.
class LiveTrafficReading extends StatelessWidget {
  const LiveTrafficReading(this.label, this.bytesPerSec, this.color, {super.key});
  final String label;
  final double bytesPerSec;
  final Color color;
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(end: bytesPerSec),
        duration: const Duration(milliseconds: 850),
        curve: Curves.easeOutCubic,
        builder: (context, v, _) => TrafficReading(label, RealtimeStats.rateText(v), color),
      );
}

/// Download (accent) and upload (warn) over the last [window], redrawn every frame so the lines
/// slide left smoothly between the once-a-second readings. It draws a little behind the newest
/// reading and fills in the gap between readings, so the right edge never waits or jumps.
class LiveTrafficChart extends StatefulWidget {
  const LiveTrafficChart({super.key, required this.samples, this.window = const Duration(seconds: 60), this.height = 120});
  final List<TrafficSample> samples;
  final Duration window;
  final double height;
  @override
  State<LiveTrafficChart> createState() => _LiveTrafficChartState();
}

class _LiveTrafficChartState extends State<LiveTrafficChart> with SingleTickerProviderStateMixin {
  final _now = ValueNotifier<int>(trafficClockNs());
  final _scale = _EasedScale();
  late final Ticker _ticker = createTicker((_) => _now.value = trafficClockNs());

  @override
  void initState() {
    super.initState();
    _ticker.start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _now.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    // Respect "remove animations": then the chart just redraws on each reading.
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (still && _ticker.isActive) _ticker.stop();
    if (!still && !_ticker.isActive) _ticker.start();
    return SizedBox(
      height: widget.height,
      width: double.infinity,
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _LivePainter(
            samples: widget.samples,
            windowNs: widget.window.inMicroseconds * 1000,
            now: _now,
            still: still,
            scale: _scale,
            down: c.accent,
            up: c.warn,
            grid: c.muted.withValues(alpha: 0.16),
          ),
        ),
      ),
    );
  }
}

class _EasedScale {
  double value = 0;
}

class _LivePainter extends CustomPainter {
  _LivePainter({
    required this.samples,
    required this.windowNs,
    required this.now,
    required this.still,
    required this.scale,
    required this.down,
    required this.up,
    required this.grid,
  }) : super(repaint: now);
  final List<TrafficSample> samples;
  final int windowNs;
  final ValueNotifier<int> now;
  final bool still;
  final _EasedScale scale;
  final Color down, up, grid;

  /// How far behind "now" the right edge sits: a bit more than one reading apart.
  static const _lagNs = 1400000000;

  /// A break longer than this is drawn as a gap, not a line.
  static const _gapNs = 10000000000;

  @override
  void paint(Canvas canvas, Size size) {
    final gridPaint = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (var i = 1; i <= 3; i++) {
      final y = i / 4 * size.height;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }
    canvas.drawLine(Offset(0, size.height - 0.5), Offset(size.width, size.height - 0.5), gridPaint);
    if (samples.length < 2) return;
    // The right edge: just behind now, but never past the newest reading.
    final right = still ? samples.last.timeNs : math.min(now.value - _lagNs, samples.last.timeNs);
    final left = right - windowNs;
    final visible = <TrafficSample>[];
    for (var i = 0; i < samples.length; i++) {
      final s = samples[i];
      if (s.timeNs > right) {
        // Fill in between the last reading shown and this one, at the right edge.
        final p = i > 0 ? samples[i - 1] : null;
        if (p != null && s.timeNs - p.timeNs <= _gapNs) {
          final f = (right - p.timeNs) / (s.timeNs - p.timeNs);
          visible.add(TrafficSample(right, _lerp(p.downBytesPerSec, s.downBytesPerSec, f), _lerp(p.upBytesPerSec, s.upBytesPerSec, f)));
        }
        break;
      }
      if (s.timeNs >= left - 2000000000) visible.add(s);
    }
    if (visible.length < 2) return;
    final target = math.max(1.0, visible.map((s) => math.max(s.downBytesPerSec, s.upBytesPerSec)).reduce(math.max)) * 1.15;
    // Ease the vertical scale so a burst does not make the whole chart jump.
    scale.value = (scale.value <= 0 || still) ? target : scale.value + (target - scale.value) * 0.08;
    final peak = math.max(scale.value, 1.0);
    double x(int t) => (t - left) / windowNs * size.width;
    double y(double rate) => size.height * (1 - (rate / peak).clamp(0.0, 1.0)) - 1;

    canvas.save();
    canvas.clipRect(Offset.zero & size);
    for (final (rate, color, fill) in [
      ((TrafficSample s) => s.downBytesPerSec, down, true),
      ((TrafficSample s) => s.upBytesPerSec, up, false),
    ]) {
      final line = Path();
      final area = Path();
      var open = false;
      Offset? last;
      for (var i = 0; i < visible.length; i++) {
        final s = visible[i];
        final p = Offset(x(s.timeNs), y(rate(s)));
        final broken = i > 0 && s.timeNs - visible[i - 1].timeNs > _gapNs;
        if (!open || broken) {
          if (open && last != null) {
            area
              ..lineTo(last.dx, size.height)
              ..close();
          }
          line.moveTo(p.dx, p.dy);
          area
            ..moveTo(p.dx, size.height)
            ..lineTo(p.dx, p.dy);
          open = true;
        } else {
          // A soft curve through the midpoints keeps once-a-second steps from looking jagged.
          final mid = Offset((last!.dx + p.dx) / 2, (last.dy + p.dy) / 2);
          line.quadraticBezierTo(last.dx, last.dy, mid.dx, mid.dy);
          area.quadraticBezierTo(last.dx, last.dy, mid.dx, mid.dy);
        }
        last = p;
      }
      if (last == null) continue;
      line.lineTo(last.dx, last.dy);
      area
        ..lineTo(last.dx, last.dy)
        ..lineTo(last.dx, size.height)
        ..close();
      if (fill) {
        canvas.drawPath(
            area,
            Paint()
              ..shader = LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [color.withValues(alpha: 0.18), color.withValues(alpha: 0.0)],
              ).createShader(Offset.zero & size));
      }
      canvas.drawPath(
          line,
          Paint()
            ..color = color
            ..strokeWidth = 2
            ..style = PaintingStyle.stroke
            ..strokeJoin = StrokeJoin.round
            ..strokeCap = StrokeCap.round);
      canvas.drawCircle(last, 3.2, Paint()..color = color);
    }
    canvas.restore();
  }

  static double _lerp(double a, double b, double f) => a + (b - a) * f.clamp(0.0, 1.0);

  @override
  bool shouldRepaint(_LivePainter old) =>
      !identical(old.samples, samples) || old.down != down || old.up != up || old.still != still || old.windowNs != windowNs;
}
