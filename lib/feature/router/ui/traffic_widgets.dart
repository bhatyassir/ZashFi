import 'dart:math' as math;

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
