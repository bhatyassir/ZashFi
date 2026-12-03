import 'package:material_ui/material_ui.dart' hide FormField;

import '../../../ui/common/common.dart';
import '../../../ui/components/sf_components.dart';
import '../../../ui/theme/theme.dart';
import '../../router/router_changes.dart';
import '../speed_limits.dart';

/// The "Speed limit" card on a device's page: one tap on a speed, then the usual confirmation.
class SpeedLimitCard extends StatefulWidget {
  const SpeedLimitCard({
    super.key,
    required this.mac,
    required this.deviceName,
    required this.load,
    required this.changes,
    required this.onOpenStore,
  });
  final String mac, deviceName;

  /// Reads the router's limits (nft-qos and firewall settings).
  final Future<SpeedLimitState> Function() load;
  final ChangeController changes;
  final VoidCallback onOpenStore;

  @override
  State<SpeedLimitCard> createState() => _SpeedLimitCardState();
}

class _SpeedLimitCardState extends State<SpeedLimitCard> {
  SpeedLimitState? _state;
  bool _failed = false;
  double? _choice;
  String? _error;
  final _custom = TextEditingController();

  @override
  void initState() {
    super.initState();
    _reload();
    widget.changes.state.addListener(_onChange);
  }

  @override
  void dispose() {
    widget.changes.state.removeListener(_onChange);
    _custom.dispose();
    super.dispose();
  }

  void _onChange() {
    if (widget.changes.state.value case ChangeDone(outcome: ChangeKept())) _reload();
  }

  Future<void> _reload() async {
    try {
      final s = await widget.load();
      if (mounted) {
        setState(() {
          _state = s;
          _failed = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  void _apply(SpeedLimitState state) {
    final custom = double.tryParse(_custom.text.trim().replaceAll(',', '.'));
    final mbps = custom ?? _choice;
    if (mbps == null) {
      setState(() => _error = 'Pick a speed first.');
      return;
    }
    setState(() => _error = submitPlan(
        SpeedLimits.set(state, widget.mac, widget.deviceName, downMbps: mbps, upMbps: mbps), widget.changes));
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final state = _state;
    final current = state?.forMac(widget.mac);
    return SfCard(spacing: 10, children: [
      Row(children: [
        const Expanded(child: SectionTitle('Speed limit')),
        if (state != null && state.installed)
          Pill(SpeedLimits.describe(current), tone: current == null ? PillTone.off : PillTone.warn),
      ]),
      if (state == null && !_failed)
        Text('Checking…', style: SfText.sub.copyWith(color: c.muted))
      else if (_failed)
        Text("Couldn't read the speed limits.", style: SfText.sub.copyWith(color: c.muted))
      else if (!state!.installed) ...[
        Text('Slow this device down so everyone else stays fast. This needs the free Speed limits add-on on the router.',
            style: SfText.sub.copyWith(color: c.muted)),
        GhostButton('Get Speed limits in the App Store', onPressed: widget.onOpenStore),
      ] else ...[
        Text(
            current == null
                ? 'Pick the most this device may use. Other devices keep their full speed.'
                : 'This device is limited. Pick a new speed or remove the limit.',
            style: SfText.sub.copyWith(color: c.muted)),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final p in SpeedLimits.presets)
            ChoiceChip(
              label: Text(SpeedLimits.mbpsText(p)),
              selected: _choice == p,
              onSelected: (_) => setState(() {
                _choice = p;
                _custom.clear();
                _error = null;
              }),
            ),
        ]),
        SfField(controller: _custom, label: 'Or type a speed in Mbps', keyboardType: const TextInputType.numberWithOptions(decimal: true)),
        if (_error != null) Text(_error!, style: SfText.sub.copyWith(color: c.bad)),
        Row(children: [
          Expanded(child: PrimaryButton(current == null ? 'Set limit' : 'Change limit', onPressed: () => _apply(state))),
          if (current != null) ...[
            const SizedBox(width: 10),
            Expanded(
                child: GhostButton('Remove limit',
                    onPressed: () => setState(
                        () => _error = submitPlan(SpeedLimits.clear(state, widget.mac, widget.deviceName), widget.changes)))),
          ],
        ]),
        Text('The same speed applies to downloads and uploads.', style: SfText.sub.copyWith(color: c.muted, fontSize: 12)),
      ],
    ]);
  }
}
