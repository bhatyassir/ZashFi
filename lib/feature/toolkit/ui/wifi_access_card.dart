import 'package:material_ui/material_ui.dart' hide FormField;

import '../../../ui/common/common.dart';
import '../../../ui/components/sf_components.dart';
import '../../../ui/icons/sf_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../devices/devices.dart';
import '../../router/router_changes.dart';
import '../wifi_access.dart';

/// "Who can join" on a Wi-Fi network's page: everyone, only picked devices, or everyone but
/// blocked ones. This phone can never lock itself out.
class WifiAccessCard extends StatefulWidget {
  const WifiAccessCard({
    super.key,
    required this.access,
    required this.devices,
    required this.changes,
    this.phoneMac,
    this.phoneOnThisNetwork = false,
  });
  final WifiAccess access;
  final DeviceList? devices;
  final ChangeController? changes;
  final String? phoneMac;
  final bool phoneOnThisNetwork;

  @override
  State<WifiAccessCard> createState() => _WifiAccessCardState();
}

class _WifiAccessCardState extends State<WifiAccessCard> {
  late WifiAccessMode _mode = widget.access.mode;
  late Set<String> _picked = widget.access.list.toSet();
  bool _showOffline = false;
  String? _error;

  @override
  void didUpdateWidget(WifiAccessCard old) {
    super.didUpdateWidget(old);
    if (old.access.mode != widget.access.mode || old.access.list.join() != widget.access.list.join()) {
      _mode = widget.access.mode;
      _picked = widget.access.list.toSet();
    }
  }

  String? get _phone => widget.phoneMac?.toUpperCase();

  bool get _changed =>
      _mode != widget.access.mode ||
      (_mode != WifiAccessMode.everyone &&
          (_picked.length != widget.access.list.length || !_picked.every(widget.access.list.contains)));

  void _apply() {
    final changes = widget.changes;
    if (changes == null) return;
    setState(() => _error = submitPlan(
        WifiAccessChanges.set(widget.access, _mode, _picked,
            phoneMac: widget.phoneMac, phoneOnThisNetwork: widget.phoneOnThisNetwork),
        changes));
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final all = widget.devices?.devices ?? const <Device>[];
    final known = {for (final d in all) d.mac.toUpperCase(): d};
    final rows = <(String, String, bool)>[
      // (mac, label, online)
      for (final d in all)
        if (_showOffline || d.online || _picked.contains(d.mac.toUpperCase())) (d.mac.toUpperCase(), d.name, d.online),
      for (final m in _picked)
        if (!known.containsKey(m)) (m, m, false),
    ]..sort((a, b) {
        if (a.$1 == _phone) return -1;
        if (b.$1 == _phone) return 1;
        if (a.$3 != b.$3) return a.$3 ? -1 : 1;
        return a.$2.toLowerCase().compareTo(b.$2.toLowerCase());
      });
    final readOnly = widget.changes == null;
    return SfCard(spacing: 10, children: [
      Row(children: [
        const Expanded(child: SectionTitle('Who can join')),
        Pill(switch (widget.access.mode) {
          WifiAccessMode.everyone => 'Everyone',
          WifiAccessMode.onlyListed => 'Chosen devices',
          WifiAccessMode.blockListed => '${widget.access.list.length} blocked',
        }, tone: widget.access.mode == WifiAccessMode.everyone ? PillTone.off : PillTone.warn),
      ]),
      for (final m in WifiAccessMode.values)
        _ModeRow(
          label: m.label,
          selected: _mode == m,
          onTap: () => setState(() {
                    _mode = m;
                    _error = null;
                    // Start an allow list with this phone on it.
                    if (m == WifiAccessMode.onlyListed && _phone != null) _picked.add(_phone!);
                    if (m == WifiAccessMode.blockListed && _phone != null) _picked.remove(_phone);
                  }),
        ),
      if (_mode != WifiAccessMode.everyone) ...[
        Text(
            _mode == WifiAccessMode.onlyListed
                ? 'Tick the devices that may join. Anything else is turned away, even with the password.'
                : 'Tick the devices to keep off this Wi-Fi.',
            style: SfText.sub.copyWith(color: c.muted)),
        if (rows.isEmpty) Text('No devices to show yet.', style: SfText.sub.copyWith(color: c.muted)),
        for (final (mac, label, online) in rows)
          Builder(builder: (context) {
            final isPhone = mac == _phone;
            final locked = isPhone;
            final ticked = _picked.contains(mac);
            return CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: ticked,
              onChanged: locked
                  ? null
                  : (v) => setState(() {
                        _error = null;
                        v == true ? _picked.add(mac) : _picked.remove(mac);
                      }),
              title: Text(isPhone ? '$label (this phone)' : label, style: TextStyle(color: c.ink, fontSize: 14.5)),
              subtitle: Text(
                  isPhone
                      ? (_mode == WifiAccessMode.onlyListed ? 'Always allowed, so you keep access' : "Can't be blocked")
                      : [mac, if (online) 'online'].join(' · '),
                  style: SfText.mono.copyWith(color: c.muted)),
            );
          }),
        if (!_showOffline)
          Align(
            alignment: Alignment.centerLeft,
            child: PageLink('Show offline devices too', onTap: () => setState(() => _showOffline = true)),
          ),
      ],
      if (_error != null) Text(_error!, style: SfText.sub.copyWith(color: c.bad)),
      if (!readOnly && _changed) PrimaryButton('Save who can join', onPressed: _apply),
      if (readOnly && _changed)
        Text('The demo shows the choices but doesn\'t save them.', style: SfText.sub.copyWith(color: c.muted)),
      Row(children: [
        SfIcon(SfIcons.shield, size: 16, color: c.muted),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
              widget.phoneMac == null
                  ? "If a change cuts this phone off, the router undoes it by itself within 2 minutes."
                  : "This phone can't lock itself out, and the router undoes any change that cuts it off.",
              style: SfText.sub.copyWith(color: c.muted, fontSize: 12)),
        ),
      ]),
    ]);
  }
}

class _ModeRow extends StatelessWidget {
  const _ModeRow({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Material(
      color: selected ? c.accentSoft : c.sunk,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          child: Row(children: [
            Container(
              width: 20,
              height: 20,
              alignment: Alignment.center,
              decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: selected ? c.accent : c.muted, width: 2)),
              child: selected
                  ? Container(width: 10, height: 10, decoration: BoxDecoration(shape: BoxShape.circle, color: c.accent))
                  : null,
            ),
            const SizedBox(width: 10),
            Expanded(child: Text(label, style: TextStyle(color: c.ink, fontWeight: FontWeight.w500, fontSize: 14.5))),
          ]),
        ),
      ),
    );
  }
}
