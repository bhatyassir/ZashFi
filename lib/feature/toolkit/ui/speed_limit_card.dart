import 'package:material_ui/material_ui.dart' hide FormField;

import '../../../ui/common/common.dart';
import '../../../ui/components/sf_components.dart';
import '../../../ui/theme/theme.dart';
import '../../router/router_changes.dart';
import '../../routers/router_setup.dart';
import '../speed_limits.dart';

/// The "Speed limit" card on a device's page: one tap on a speed, then the usual confirmation.
class SpeedLimitCard extends StatefulWidget {
  const SpeedLimitCard({
    super.key,
    required this.mac,
    required this.deviceName,
    required this.ip,
    required this.load,
    required this.changes,
    this.onSetup,
    this.onReconnect,
    this.onForgetRouterIdentity,
  });
  final String mac, deviceName, ip;

  /// One-time router setup over SSH with the router password; null in demo mode.
  final Future<SetupResult> Function(String password)? onSetup;

  /// Signs in again so the router's new permissions apply.
  final VoidCallback? onReconnect;

  /// Forgets the router's remembered SSH identity, after the person replaced or reset it.
  final VoidCallback? onForgetRouterIdentity;

  /// Reads the router's limits file and firewall settings.
  final Future<SpeedLimitState> Function() load;
  final ChangeController changes;

  @override
  State<SpeedLimitCard> createState() => _SpeedLimitCardState();
}

class _SpeedLimitCardState extends State<SpeedLimitCard> {
  SpeedLimitState? _state;
  bool _failed = false;
  double? _choice;
  String? _error;
  final _custom = TextEditingController();
  final _password = TextEditingController();
  bool _settingUp = false, _setupDone = false;
  String? _setupError;

  Future<void> _setup() async {
    final run = widget.onSetup;
    if (run == null || _password.text.isEmpty) {
      setState(() => _setupError = 'Type the router password first.');
      return;
    }
    setState(() {
      _settingUp = true;
      _setupError = null;
    });
    final result = await run(_password.text);
    if (!mounted) return;
    _password.clear();
    setState(() {
      _settingUp = false;
      switch (result) {
        case SetupDone():
          _setupDone = true;
        case SetupFailed(:final message):
          _setupError = message;
      }
    });
  }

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
    _password.dispose();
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
        SpeedLimits.set(state, widget.mac, widget.deviceName, ip: widget.ip, downMbps: mbps, upMbps: mbps), widget.changes));
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final state = _state;
    final current = state?.forMac(widget.mac);
    return SfCard(spacing: 10, children: [
      Row(children: [
        const Expanded(child: SectionTitle('Speed limit')),
        if (state != null && state.supported)
          Pill(SpeedLimits.describe(current), tone: current == null ? PillTone.off : PillTone.warn),
      ]),
      if (state == null && !_failed)
        Text('Checking…', style: SfText.sub.copyWith(color: c.muted))
      else if (_failed)
        Text("Couldn't read the speed limits.", style: SfText.sub.copyWith(color: c.muted))
      else if (!state!.supported)
        Text("This router's firewall is too old for speed limits. They need OpenWrt 22.03 or newer.",
            style: SfText.sub.copyWith(color: c.muted))
      else if (state.needsPermission && _setupDone) ...[
        Text('Setup done. Reconnect once so the router applies the new permissions, then set a limit.',
            style: SfText.sub.copyWith(color: c.muted)),
        if (widget.onReconnect != null) PrimaryButton('Reconnect', onPressed: widget.onReconnect!),
      ] else if (state.needsPermission) ...[
        Text(
            'Speed limits need a one-time setup on the router. Type the router password (the one for '
            'the router pages) and the app sets it up for you.',
            style: SfText.sub.copyWith(color: c.muted)),
        if (widget.onSetup != null) ...[
          SfField(controller: _password, label: 'Router password', secret: true),
          if (_setupError != null) Text(_setupError!, style: SfText.sub.copyWith(color: c.bad)),
          if (_setupError == SshSetupShell.changedMessage && widget.onForgetRouterIdentity != null)
            GhostButton('Forget old router', onPressed: () {
              widget.onForgetRouterIdentity!();
              setState(() => _setupError = null);
            }),
          PrimaryButton(_settingUp ? 'Setting up…' : 'Set up speed limits', onPressed: _settingUp ? null : _setup),
          Text('Uses SSH once to add the app\'s permission file. The password is not saved.',
              style: SfText.sub.copyWith(color: c.muted, fontSize: 12)),
        ],
      ] else ...[
        if (state.offloading) ...[
          SfBanner("Limits won't hold yet: fast forwarding (flow offloading) is on, so traffic skips them. Turn it off first.",
              background: c.warnSoft, foreground: c.warn),
          GhostButton('Turn off fast forwarding',
              onPressed: () => setState(() => _error = submitPlan(SpeedLimits.turnOffOffloading(state), widget.changes))),
        ],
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
        Text('The same speed applies to downloads and uploads, and the limit stays after a restart.', style: SfText.sub.copyWith(color: c.muted, fontSize: 12)),
      ],
    ]);
  }
}
