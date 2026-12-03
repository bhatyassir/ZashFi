import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../ui/components/sf_components.dart';
import '../../../ui/theme/theme.dart';
import '../speed_test.dart';

/// A live internet speed test: a gauge that moves with the speed as it is measured.
class SpeedTestScreen extends StatefulWidget {
  const SpeedTestScreen({super.key, required this.newTest, this.demo = false});

  /// Builds a fresh test for each run (the real Cloudflare one, or a simulated one in the demo).
  final SpeedTest Function() newTest;
  final bool demo;

  @override
  State<SpeedTestScreen> createState() => _SpeedTestScreenState();
}

class _SpeedTestScreenState extends State<SpeedTestScreen> {
  SpeedSnapshot snap = const SpeedSnapshot();
  SpeedTest? _test;

  @override
  void dispose() {
    _test?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    final test = widget.newTest();
    _test = test;
    setState(() => snap = const SpeedSnapshot(phase: SpeedPhase.ping));
    await test.run((s) {
      if (mounted && identical(_test, test)) setState(() => snap = s);
    });
  }

  void _stop() {
    _test?.cancel();
    setState(() => snap = snap.copyWith(phase: SpeedPhase.failed, liveMbps: 0, error: 'Test stopped.'));
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final (downFg, _) = SfHue.steel.colors(c);
    final (upFg, _) = SfHue.violet.colors(c);
    final phaseColor = snap.phase == SpeedPhase.upload ? upFg : downFg;
    final down = snap.downloadMbps;
    return ColoredBox(
      color: c.bg,
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 28), children: [
        SfCard(spacing: 14, children: [
          Row(children: [
            Expanded(child: Eyebrow(snap.phase.label)),
            if (snap.running) Pill('Live', tone: PillTone.ok),
          ]),
          Center(
            child: SizedBox(
              width: 280,
              height: 220,
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: snap.running ? snap.liveMbps : (snap.phase == SpeedPhase.done ? (down ?? 0) : 0)),
                duration: const Duration(milliseconds: 380),
                curve: Curves.easeOutCubic,
                builder: (context, value, _) => CustomPaint(
                  painter: _GaugePainter(
                    value: value,
                    track: c.line,
                    fill: phaseColor,
                    tick: c.muted,
                    needle: c.ink,
                    progress: snap.running ? snap.progress : 0,
                  ),
                  child: Align(
                    alignment: const Alignment(0, 0.35),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      Text(mbpsText(value),
                          style: Theme.of(context).textTheme.displayLarge?.copyWith(color: c.ink, fontSize: 44, height: 1)),
                      Text('Mbps', style: SfText.sub.copyWith(color: c.muted)),
                    ]),
                  ),
                ),
              ),
            ),
          ),
          SizedBox(
            height: 56,
            child: CustomPaint(
              painter: _TracePainter(snap.downloadTrace, snap.uploadTrace, downFg, upFg, c.line),
              size: Size.infinite,
            ),
          ),
          if (snap.running)
            GhostButton('Stop', onPressed: _stop)
          else
            PrimaryButton(snap.phase == SpeedPhase.idle ? 'Start test' : 'Test again', onPressed: _start),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: _ResultTile('Download', snap.downloadMbps, 'Mbps', downFg)),
          const SizedBox(width: 10),
          Expanded(child: _ResultTile('Upload', snap.uploadMbps, 'Mbps', upFg)),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: _ResultTile('Ping', snap.pingMs, 'ms', c.ink, digits: 0)),
          const SizedBox(width: 10),
          Expanded(child: _ResultTile('Jitter', snap.jitterMs, 'ms', c.ink, digits: 1)),
        ]),
        if (snap.phase == SpeedPhase.done && down != null) ...[
          const SizedBox(height: 12),
          SfCard(spacing: 6, children: [
            Text('What this means', style: Theme.of(context).textTheme.titleMedium?.copyWith(color: c.ink)),
            Text(speedVerdict(down), style: SfText.sub.copyWith(color: c.ink)),
          ]),
        ],
        if (snap.phase == SpeedPhase.failed && snap.error != null) ...[
          const SizedBox(height: 12),
          SfCard(children: [Text(snap.error!, style: SfText.sub.copyWith(color: c.bad))]),
        ],
        const SizedBox(height: 12),
        Note(widget.demo
            ? 'Demo: the numbers are simulated and nothing leaves the phone.'
            : 'Measured on this phone through your router, so Wi-Fi signal counts too. For the full speed of '
                'your line, test near the router or over a cable. The test uses Cloudflare\'s public speed test '
                'servers and moves about 100 to 500 MB of data.'),
      ]),
    );
  }
}

class _ResultTile extends StatelessWidget {
  const _ResultTile(this.label, this.value, this.unit, this.color, {this.digits});
  final String label, unit;
  final double? value;
  final Color color;
  final int? digits;
  @override
  Widget build(BuildContext context) {
    final v = value;
    final text = v == null ? '—' : (digits != null ? v.toStringAsFixed(digits!) : mbpsText(v));
    return SfCard(spacing: 4, children: [
      Row(children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 6),
        Eyebrow(label),
      ]),
      BigNumber(text, unit: v == null ? null : unit),
    ]);
  }
}

/// Speed on a stretched scale (0, 5, 10, 25, 50, 100, 250, 500, 1000 evenly spaced), so both a
/// 10 Mbps line and a gigabit one move the needle a useful amount.
const _marks = [0.0, 5.0, 10.0, 25.0, 50.0, 100.0, 250.0, 500.0, 1000.0];

double gaugeFraction(double mbps) {
  if (mbps <= 0) return 0;
  for (var i = 1; i < _marks.length; i++) {
    if (mbps <= _marks[i]) {
      final within = (mbps - _marks[i - 1]) / (_marks[i] - _marks[i - 1]);
      return (i - 1 + within) / (_marks.length - 1);
    }
  }
  return 1;
}

class _GaugePainter extends CustomPainter {
  _GaugePainter({
    required this.value,
    required this.track,
    required this.fill,
    required this.tick,
    required this.needle,
    required this.progress,
  });
  final double value, progress;
  final Color track, fill, tick, needle;

  static const _start = math.pi * 0.75;
  static const _sweep = math.pi * 1.5;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height * 0.58);
    final r = math.min(size.width / 2, size.height * 0.58) - 14;
    final rect = Rect.fromCircle(center: center, radius: r);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 14
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(rect, _start, _sweep, false, stroke..color = track);
    final f = gaugeFraction(value);
    if (f > 0) canvas.drawArc(rect, _start, _sweep * f, false, stroke..color = fill);

    // Phase progress, a thin ring inside.
    if (progress > 0) {
      final inner = Rect.fromCircle(center: center, radius: r - 16);
      canvas.drawArc(
          inner,
          _start,
          _sweep * progress,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.5
            ..strokeCap = StrokeCap.round
            ..color = fill.withValues(alpha: 0.45));
    }

    // Scale labels.
    for (var i = 0; i < _marks.length; i++) {
      final a = _start + _sweep * i / (_marks.length - 1);
      final p = center + Offset(math.cos(a), math.sin(a)) * (r + 2 - 30);
      final label = _marks[i] >= 1000 ? '1G' : _marks[i].toStringAsFixed(0);
      final tp = TextPainter(
        text: TextSpan(text: label, style: TextStyle(color: tick, fontSize: 10, fontFamily: sfMonoFont)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, p - Offset(tp.width / 2, tp.height / 2));
    }

    // Needle.
    final a = _start + _sweep * f;
    final tip = center + Offset(math.cos(a), math.sin(a)) * (r - 6);
    final base = center + Offset(math.cos(a), math.sin(a)) * (r - 44);
    canvas.drawLine(
        base,
        tip,
        Paint()
          ..color = needle
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round);
  }

  @override
  bool shouldRepaint(_GaugePainter old) =>
      old.value != value || old.progress != progress || old.fill != fill || old.track != track;
}

/// Download (left half) and upload (right half) as they were measured.
class _TracePainter extends CustomPainter {
  _TracePainter(this.down, this.up, this.downColor, this.upColor, this.line);
  final List<double> down, up;
  final Color downColor, upColor, line;

  @override
  void paint(Canvas canvas, Size size) {
    final top = [...down, ...up].fold<double>(1, math.max);
    final half = size.width / 2 - 4;
    canvas.drawLine(Offset(0, size.height - 0.5), Offset(size.width, size.height - 0.5),
        Paint()
          ..color = line
          ..strokeWidth = 1);
    void trace(List<double> v, double x0, Color color) {
      if (v.length < 2) return;
      final path = Path();
      final fillPath = Path()..moveTo(x0, size.height);
      for (var i = 0; i < v.length; i++) {
        final x = x0 + half * i / (v.length - 1);
        final y = size.height - (v[i] / top) * (size.height - 4);
        if (i == 0) {
          path.moveTo(x, y);
        } else {
          path.lineTo(x, y);
        }
        fillPath.lineTo(x, y);
      }
      fillPath
        ..lineTo(x0 + half, size.height)
        ..close();
      canvas.drawPath(fillPath, Paint()..color = color.withValues(alpha: 0.14));
      canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..strokeJoin = StrokeJoin.round
            ..color = color);
    }

    trace(down, 0, downColor);
    trace(up, size.width / 2 + 4, upColor);
  }

  @override
  bool shouldRepaint(_TracePainter old) => old.down.length != down.length || old.up.length != up.length;
}

/// A simulated line for the demo: about 180 down and 40 up, with some wobble.
class DemoSpeedTransport implements SpeedTransport {
  final _rnd = math.Random();
  @override
  Future<double> ping() async {
    await Future<void>.delayed(const Duration(milliseconds: 120));
    return 14 + _rnd.nextDouble() * 6;
  }

  Future<void> _flow(double mbps, void Function(int) onBytes, Future<void> stop) async {
    var stopped = false;
    unawaited(stop.then((_) => stopped = true));
    while (!stopped) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final wobble = 0.85 + _rnd.nextDouble() * 0.3;
      onBytes((mbps * wobble * 1000 * 1000 / 8 * 0.05 / 4).round());
    }
  }

  @override
  Future<void> download(int bytes, void Function(int) onBytes, Future<void> stop) => _flow(180, onBytes, stop);

  @override
  Future<void> upload(int bytes, void Function(int) onBytes, Future<void> stop) => _flow(40, onBytes, stop);

  @override
  void close() {}
}
