import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide FormField;

import '../../../data/profile_repository.dart';
import '../../../ui/components/sf_components.dart';
import '../../../ui/theme/theme.dart';
import '../../routers/router_display.dart';
import '../reconnect_prober.dart';

/// Words and countdown maths for the reconnect screen.
class ReconnectCopy {
  const ReconnectCopy(this.title, this.body, this.pill, this.tone);
  final String title, body, pill;
  final PillTone tone;
}

class ReconnectDisplay {
  ReconnectDisplay._();

  /// Share of the safety window still left, for the countdown ring (1 = full, 0 = empty).
  static double ringFraction(int remainingSeconds, int totalSeconds) =>
      totalSeconds <= 0 ? 0 : (remainingSeconds / totalSeconds).clamp(0.0, 1.0);

  static ReconnectCopy copy(ReconnectState state, String routerName) => switch (state) {
        ReconnectProbing() => ReconnectCopy(
            'Reconnecting to $routerName',
            'Waiting for the router to answer. If a settings change cut the connection, '
                'the router puts the old settings back by itself after about two minutes.',
            'Waiting',
            PillTone.off),
        ReconnectedKept() => const ReconnectCopy(
            'Back in touch', 'The router answered at its new address with the same security certificate.', 'Connected', PillTone.ok),
        ReconnectedRolledBack() => const ReconnectCopy(
            'Old settings restored',
            'The router did not answer at the new address, so it went back to its previous settings. Nothing was lost.',
            'Rolled back',
            PillTone.warn),
        ReconnectCertificateChanged() => const ReconnectCopy(
            'Stopped: certificate changed',
            'The router showed a different security certificate from the one you approved. '
                'The app stopped so your password is not sent to a device it cannot trust.',
            'Stopped',
            PillTone.bad),
        ReconnectTimeoutUnreachable() => const ReconnectCopy(
            'Router not reachable',
            'The router did not answer within ${ReconnectProber.defaultDurationSeconds} seconds. '
                "Check that this phone is on the router's Wi-Fi or VPN, then try again.",
            'No answer',
            PillTone.bad),
      };
}

/// A countdown ring while the app waits for the router, then the outcome.
class ReconnectScreen extends StatefulWidget {
  const ReconnectScreen({super.key, required this.profile, this.candidateAddress, required this.onReconnected, required this.onCancel});
  final RouterProfile profile;
  final String? candidateAddress;
  final ValueChanged<String> onReconnected;
  final VoidCallback onCancel;
  @override
  State<ReconnectScreen> createState() => _ReconnectScreenState();
}

class _ReconnectScreenState extends State<ReconnectScreen> {
  ReconnectState _state = const ReconnectProbing(ReconnectProber.defaultDurationSeconds, 0);
  StreamSubscription<ReconnectState>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = ReconnectProber()
        .probe(widget.profile.address, widget.candidateAddress, widget.profile.certificateFingerprint)
        .listen((s) => setState(() => _state = s));
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final state = _state;
    final copy = ReconnectDisplay.copy(state, widget.profile.name);
    final p = widget.profile;
    return Material(
      color: c.bg,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Pill(copy.pill, tone: copy.tone),
              const SizedBox(height: 16),
              if (state is ReconnectProbing) ...[
                _CountdownRing(
                    remaining: state.remainingSeconds,
                    fraction: ReconnectDisplay.ringFraction(state.remainingSeconds, ReconnectProber.defaultDurationSeconds)),
                const SizedBox(height: 16),
              ],
              Text(copy.title,
                  textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineMedium?.copyWith(color: c.ink)),
              const SizedBox(height: 16),
              Text(copy.body, textAlign: TextAlign.center, style: SfText.sub.copyWith(color: c.muted)),
              const SizedBox(height: 16),
              ...switch (state) {
                ReconnectProbing() => [
                    SfCard(spacing: 4, children: [
                      const Eyebrow('Trying'),
                      Text(RouterDisplay.hostLabel(p.address), style: SfText.mono.copyWith(color: c.ink)),
                      if (widget.candidateAddress != null)
                        Text('then ${RouterDisplay.hostLabel(widget.candidateAddress!)}', style: SfText.mono.copyWith(color: c.ink)),
                    ]),
                    const SizedBox(height: 16),
                    GhostButton('Stop waiting', onPressed: widget.onCancel),
                  ],
                ReconnectedKept(:final newAddress) => [
                    Text(RouterDisplay.hostLabel(newAddress), style: SfText.mono.copyWith(color: c.ink)),
                    const SizedBox(height: 16),
                    PrimaryButton('Continue', onPressed: () => widget.onReconnected(newAddress)),
                  ],
                ReconnectedRolledBack(:final oldAddress) => [
                    Text(RouterDisplay.hostLabel(oldAddress), style: SfText.mono.copyWith(color: c.ink)),
                    const SizedBox(height: 16),
                    PrimaryButton('Continue with the old settings', onPressed: () => widget.onReconnected(oldAddress)),
                  ],
                ReconnectCertificateChanged(:final presentedFingerprint) => [
                    SfCard(spacing: 4, children: [
                      const Eyebrow('Approved certificate'),
                      for (final l in RouterDisplay.fingerprintLines(p.certificateFingerprint))
                        Text(l, style: SfText.mono.copyWith(color: c.muted)),
                      const Eyebrow('Certificate shown now'),
                      for (final l in RouterDisplay.fingerprintLines(presentedFingerprint))
                        Text(l, style: SfText.mono.copyWith(color: c.bad)),
                    ]),
                    const SizedBox(height: 16),
                    PrimaryButton('Back to safety', onPressed: widget.onCancel),
                  ],
                ReconnectTimeoutUnreachable() => [GhostButton('Back to routers', onPressed: widget.onCancel)],
              },
            ]),
          ),
        ),
      ),
    );
  }
}

class _CountdownRing extends StatelessWidget {
  const _CountdownRing({required this.remaining, required this.fraction});
  final int remaining;
  final double fraction;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return SizedBox(
      width: 132,
      height: 132,
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: fraction),
        duration: const Duration(milliseconds: 300),
        builder: (context, v, child) => CustomPaint(painter: _RingPainter(v, c.line, c.accent), child: child),
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('$remaining', style: SfText.big.copyWith(color: c.ink)),
            Text('seconds', style: SfText.sub.copyWith(color: c.muted)),
          ]),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.fraction, this.track, this.fill);
  final double fraction;
  final Color track, fill;
  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 8.0;
    final rect = Offset.zero & size;
    final r = rect.deflate(stroke / 2);
    canvas.drawArc(r, -math.pi / 2, 2 * math.pi, false, Paint()
      ..color = track
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke);
    canvas.drawArc(r, -math.pi / 2, 2 * math.pi * fraction, false, Paint()
      ..color = fill
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round);
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.fraction != fraction || old.track != track || old.fill != fill;
}
