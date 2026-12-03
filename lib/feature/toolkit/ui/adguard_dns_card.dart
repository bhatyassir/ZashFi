import 'package:material_ui/material_ui.dart' hide FormField;

import '../../../core/util/kv_store.dart';
import '../../../ui/common/common.dart';
import '../../../ui/components/sf_components.dart';
import '../../../ui/theme/theme.dart';
import '../../router/router_changes.dart';
import '../adguard_dns.dart';

/// "Use AdGuard for every device": one switch on the AdGuard page, with undo.
class AdGuardDnsCard extends StatefulWidget {
  const AdGuardDnsCard({
    super.key,
    required this.load,
    required this.adGuardHost,
    required this.routerIp,
    required this.adGuardDnsPort,
    required this.changes,
    required this.store,
    required this.storeKey,
  });

  /// Reads the router's dnsmasq setup; null when there is none.
  final Future<DnsmasqSetup?> Function() load;
  final String adGuardHost, routerIp;
  final int adGuardDnsPort;
  final ChangeController? changes;
  final KeyValueStore store;

  /// Where the earlier DNS setting is kept on this phone, per router.
  final String storeKey;

  @override
  State<AdGuardDnsCard> createState() => _AdGuardDnsCardState();
}

class _AdGuardDnsCardState extends State<AdGuardDnsCard> {
  DnsmasqSetup? _setup;
  bool _loaded = false, _failed = false;
  String? _error;
  DnsmasqSetup? _before;

  @override
  void initState() {
    super.initState();
    _reload();
    widget.changes?.state.addListener(_onChange);
  }

  @override
  void dispose() {
    widget.changes?.state.removeListener(_onChange);
    super.dispose();
  }

  void _onChange() {
    final s = widget.changes?.state.value;
    if (s case ChangeDone(outcome: ChangeKept())) {
      // Turning on was kept: keep the earlier setting so it can be put back.
      final before = _before;
      if (before != null) widget.store.setString(widget.storeKey, AdGuardDns.remember(before));
      _before = null;
      _reload();
    } else if (s is ChangeDone) {
      _before = null;
    }
  }

  Future<void> _reload() async {
    try {
      final s = await widget.load();
      if (mounted) {
        setState(() {
          _setup = s;
          _loaded = true;
          _failed = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  String? get _target => AdGuardDns.target(
      adGuardHost: widget.adGuardHost, routerIp: widget.routerIp, adGuardDnsPort: widget.adGuardDnsPort);

  bool get _onRouter => widget.adGuardHost.isEmpty || widget.adGuardHost == widget.routerIp;

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final setup = _setup;
    final target = _target;
    final state = setup == null
        ? null
        : AdGuardDns.state(setup, target, adGuardOnRouter: _onRouter, adGuardDnsPort: widget.adGuardDnsPort);
    final changes = widget.changes;
    final (pill, tone) = switch (state) {
      AdGuardDnsState.adGuardIsMain || AdGuardDnsState.forwarding => ('Every device', PillTone.ok),
      AdGuardDnsState.notUsed => ('Only set-up devices', PillTone.off),
      null => ('Checking', PillTone.off),
    };
    return SfCard(spacing: 10, children: [
      Row(children: [
        const Expanded(child: SectionTitle('AdGuard for every device')),
        if (_loaded && setup != null) Pill(pill, tone: tone),
      ]),
      if (_failed)
        Text("Couldn't read the router's DNS setting.", style: SfText.sub.copyWith(color: c.muted))
      else if (!_loaded)
        Text('Checking…', style: SfText.sub.copyWith(color: c.muted))
      else if (setup == null)
        Text("This router doesn't use the usual DNS service, so the app can't set this up.",
            style: SfText.sub.copyWith(color: c.muted))
      else
        switch (state!) {
          AdGuardDnsState.adGuardIsMain => Text(
              'AdGuard already answers every name lookup on your network. Nothing to set up.',
              style: SfText.sub.copyWith(color: c.muted)),
          AdGuardDnsState.forwarding => Gap(spacing: 10, [
              Text('Every phone, TV and laptop on your Wi-Fi is filtered by AdGuard, with nothing set up on them.',
                  style: SfText.sub.copyWith(color: c.muted)),
              if (changes != null)
                GhostButton('Undo, go back to the old DNS',
                    onPressed: () => setState(() => _error = submitPlan(
                        AdGuardDns.turnOff(setup, AdGuardDns.recall(widget.store.getString(widget.storeKey))), changes))),
            ]),
          AdGuardDnsState.notUsed => Gap(spacing: 10, [
              Text(
                  target == null
                      ? "AdGuard's address isn't on your home network, so the router can't send lookups to it."
                      : 'Right now only devices you set up by hand are filtered. One tap sends every device '
                          "through AdGuard, and you can undo it here.",
                  style: SfText.sub.copyWith(color: c.muted)),
              if (changes != null && target != null)
                PrimaryButton('Turn on for every device', onPressed: () {
                  setState(() {
                    _before = setup;
                    _error = submitPlan(AdGuardDns.turnOn(setup, target), changes);
                    if (_error != null) _before = null;
                  });
                }),
            ]),
        },
      if (_error != null) Text(_error!, style: SfText.sub.copyWith(color: c.bad)),
    ]);
  }
}
