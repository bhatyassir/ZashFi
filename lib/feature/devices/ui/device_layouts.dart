import 'package:material_ui/material_ui.dart' hide FormField;

import '../../../ui/common/common.dart';
import '../../../ui/icons/sf_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../router/feature_models.dart';
import '../../router/phase3.dart';
import '../device_kind.dart';
import '../devices.dart';
import '../makers.dart';
import 'devices_screens.dart';

/// The ways the Devices page can be laid out. The tree is the default.
enum DeviceLayout {
  tree('Tree'),
  sections('Sections'),
  wrapped('Wrapped'),
  named('Named first'),
  list('List');

  const DeviceLayout(this.label);
  final String label;
}

/// The branches devices hang from, in the order they are drawn.
const deviceBranches = [
  (Connection.wired, 'Cable'),
  (Connection.cableOrAccessPoint, 'Cable or another router'),
  (Connection.viaAccessPoint, 'Another router or switch'),
  (Connection.wifi5, '5 GHz'),
  (Connection.wifi6, '6 GHz'),
  (Connection.wifi24, '2.4 GHz'),
  (Connection.wifi, 'Wi-Fi'),
  (Connection.unknown, 'Not reported'),
];

/// MACs (upper case) of the devices that are really connected right now: on Wi-Fi at this moment,
/// with open connections through the router, or answering the router right now. The router's own list also remembers devices
/// that left hours ago, and marks them all as online. Null while live traffic is not measured
/// yet, so nothing is hidden on a guess.
Set<String>? activeMacs(DeviceList list, FeatureView? view) {
  final rates = view?.bandwidth?.devices;
  final combined = view?.combinedTraffic;
  if (rates == null && combined == null) return null;
  final out = <String>{};
  for (final ifname in list.wifiClients.values) {
    out.addAll(ifname.map((m) => m.toUpperCase()));
  }
  final ips = <String>{
    for (final r in rates ?? const []) r.address,
    ...?combined?.keys,
  };
  final macs = {
    for (final r in rates ?? const []) if (r.mac != null) r.mac!.toUpperCase(),
    for (final k in combined?.keys ?? const <String>[]) k.toUpperCase(),
    // Answered the router in the last half minute, even with no internet connection open: an
    // idle device on another access point is still here.
    ...list.recentMacs,
  };
  for (final d in list.devices) {
    if (!d.online) continue;
    if (d.connection.isWifi && list.wifiClients.isEmpty) out.add(d.mac.toUpperCase());
    if (macs.contains(d.mac.toUpperCase()) || (d.ip.isNotEmpty && ips.contains(d.ip))) out.add(d.mac.toUpperCase());
  }
  return out;
}

/// Shown on the page by default: active now, or paused (so it can be let back on).
bool isShownByDefault(Device d, Set<String>? active) => active == null || d.blocked || active.contains(d.mac.toUpperCase());

/// The one-line state under a device: speed, Online, Paused or Offline.
String deviceStateText(Device d, double? rate) => !d.online
    ? 'Offline'
    : d.blocked
        ? 'Paused'
        : rate == null
            ? (d.hasName ? 'Online' : (d.onlyLinkLocal ? 'IPv6 only' : d.ip))
            : RealtimeStats.rateText(rate);

/// Unnamed devices split into what a person can tell apart: plain ones on this network, ones
/// behind another router (a different 192.168.x network), and ones known only by IPv6.
List<(String, String, List<Device>)> unnamedGroups(List<Device> unnamed, String? homePrefix) {
  final plain = <Device>[], v6 = <Device>[];
  final other = <String, List<Device>>{};
  for (final d in unnamed) {
    final p = _prefix(d.ip);
    if (d.onlyLinkLocal || (p == null && d.ip.contains(':'))) {
      v6.add(d);
    } else if (p != null && homePrefix != null && p != homePrefix) {
      other.putIfAbsent(p, () => []).add(d);
    } else {
      plain.add(d);
    }
  }
  return [
    if (plain.isNotEmpty) ('plain', 'No name', plain),
    for (final e in other.entries) ('net-${e.key}', 'Behind another router · ${e.key}.x', e.value),
    if (v6.isNotEmpty) ('v6', 'Known only by IPv6 address', v6),
  ];
}

/// The first three parts of an IPv4 address, or null.
String? _prefix(String ip) {
  final parts = ip.split('.');
  return parts.length == 4 ? parts.take(3).join('.') : null;
}

/// The /24 most devices sit in, taken to be this router's own network.
String? homePrefixOf(List<Device> devices) {
  final counts = <String, int>{};
  for (final d in devices) {
    final p = _prefix(d.ip);
    if (p != null) counts[p] = (counts[p] ?? 0) + 1;
  }
  if (counts.isEmpty) return null;
  return (counts.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).first.key;
}

mixin _UsesMakers<T extends StatefulWidget> on State<T> {
  MakerTable? makers = Makers.cached;
  final Set<String> open = {};

  @override
  void initState() {
    super.initState();
    if (makers == null) {
      Makers.load().then((t) {
        if (mounted) setState(() => makers = t);
      }, onError: (_) {});
    }
  }

  String label(Device d) => deviceLabel(d.name, d.ip, d.mac, makers);
  SfIconData icon(Device d) => DeviceKind.guess(d.hasName ? d.name : '', makers?.lookup(d.mac)).icon;
  void toggle(String key) => setState(() => open.contains(key) ? open.remove(key) : open.add(key));
}

/// What every layout gets: the devices to draw, their speeds and the chosen one.
abstract class DeviceLayoutView extends StatefulWidget {
  const DeviceLayoutView({super.key, required this.devices, required this.rateOf, required this.selectedMac, required this.onSelect, this.downText});
  final List<Device> devices;
  final double? Function(Device) rateOf;
  final String? selectedMac;
  final ValueChanged<String> onSelect;
  final String? downText;
}

List<(Connection, String, List<Device>)> _byBranch(List<Device> devices) => [
      for (final (conn, label) in deviceBranches)
        if (devices.any((d) => d.connection == conn)) (conn, label, devices.where((d) => d.connection == conn).toList()),
    ];

/// A rounded box with a hairline border, the shape every device and node shares.
class _Box extends StatelessWidget {
  const _Box({required this.child, required this.border, this.fill, this.onTap, this.semantics, this.padding = const EdgeInsets.all(8)});
  final Widget child;
  final Color border;
  final Color? fill;
  final VoidCallback? onTap;
  final String? semantics;
  final EdgeInsets padding;
  @override
  Widget build(BuildContext context) => Semantics(
        button: onTap != null,
        label: semantics,
        child: Material(
          color: fill ?? SfTheme.of(context).surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: BorderSide(color: border, width: 1)),
          child: InkWell(borderRadius: BorderRadius.circular(10), onTap: onTap, child: Padding(padding: padding, child: child)),
        ),
      );
}

TextStyle _titleStyle(Color ink, [double size = 12.5]) =>
    TextStyle(fontFamily: sfBodyFont, fontWeight: FontWeight.w600, fontSize: size, color: ink, height: 1.25);
TextStyle _subStyle(Color ink) => SfText.mono.copyWith(fontSize: 10.5, height: 1.3, color: ink);

/// A device as a tile: icon, name and state. [big] stacks them for the Named first grid.
class _Tile extends StatelessWidget {
  const _Tile({required this.title, required this.sub, required this.icon, required this.chosen, required this.named, required this.onTap, this.big = false, this.faded = false});
  final String title, sub;
  final SfIconData icon;
  final bool chosen, named, big, faded;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final ink = chosen ? c.accentInk : (named ? c.ink : c.muted);
    final subInk = chosen ? c.accentInk.withValues(alpha: 0.85) : c.muted;
    final text = [
      Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: big ? TextAlign.center : null, style: _titleStyle(ink, big ? 12 : 12.5)),
      Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: big ? TextAlign.center : null, style: _subStyle(subInk)),
    ];
    return Opacity(
      opacity: faded && !chosen ? 0.6 : 1,
      child: _Box(
        border: chosen ? c.accent : (c.line),
        fill: chosen ? c.accent : null,
        onTap: onTap,
        semantics: '$title, $sub',
        padding: big ? const EdgeInsets.fromLTRB(4, 9, 4, 8) : const EdgeInsets.fromLTRB(8, 7, 8, 7),
        child: big
            ? Column(children: [SfIcon(icon, size: 22, color: ink), const SizedBox(height: 4), ...text])
            : Row(children: [
                SfIcon(icon, size: 18, color: ink),
                const SizedBox(width: 7),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: text)),
              ]),
      ),
    );
  }
}

/// A device as a small chip that wraps with the others.
class _Chip extends StatelessWidget {
  const _Chip({required this.text, this.icon, required this.chosen, this.named = true, required this.onTap, this.semantics});
  final String text;
  final SfIconData? icon;
  final bool chosen, named;
  final VoidCallback onTap;
  final String? semantics;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final ink = chosen ? c.accentInk : (named ? c.ink : c.muted);
    return Semantics(
      button: true,
      label: semantics ?? text,
      child: Material(
        color: chosen ? c.accent : (named ? c.surface : c.sunk),
        shape: StadiumBorder(side: BorderSide(color: chosen ? c.accent : (c.line), width: 1)),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(9, 5, 10, 5),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (icon != null) ...[SfIcon(icon!, size: 15, color: ink), const SizedBox(width: 5)],
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 170),
                child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: _titleStyle(ink, 12)),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// A folded group: a label, a count and an arrow.
class _Fold extends StatelessWidget {
  const _Fold({required this.title, required this.count, required this.open, required this.onTap});
  final String title;
  final int count;
  final bool open;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return _Box(
      border: c.line,
      fill: c.sunk,
      onTap: onTap,
      semantics: '$title, $count devices. ${open ? 'Tap to fold' : 'Tap to show'}.',
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      child: Row(children: [
        Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: _titleStyle(c.muted))),
        Text('$count', style: SfText.mono.copyWith(color: c.muted)),
        const SizedBox(width: 4),
        AnimatedRotation(turns: open ? 0.25 : 0, duration: const Duration(milliseconds: 150), child: SfIcon(SfIcons.chevronRight, size: 16, color: c.muted)),
      ]),
    );
  }
}

/// [children] in [columns] equal columns.
Widget _grid(int columns, List<Widget> children, {double gap = 6}) => LayoutBuilder(builder: (context, box) {
      final w = (box.maxWidth - gap * (columns - 1)) / columns;
      return Wrap(spacing: gap, runSpacing: gap, children: [for (final c in children) SizedBox(width: w, child: c)]);
    });

/// Internet — router, as one plain line.
class _Ribbon extends StatelessWidget {
  const _Ribbon({this.downText, this.extra = const []});
  final String? downText;
  final List<Widget> extra;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    Widget node(String t, Color border, [String? sub]) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(10), border: Border.all(color: border, width: 1)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Text(t, style: _titleStyle(c.ink)),
            if (sub != null) ...[const SizedBox(width: 6), Text(sub, style: _subStyle(c.muted))],
          ]),
        );
    Widget edge() => Container(width: 18, height: 2, color: c.muted.withValues(alpha: 0.4));
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        node('Internet', c.line, downText),
        edge(),
        node('ZashFi router', c.line),
        for (final e in extra) ...[edge(), e],
      ]),
    );
  }
}

/// A: one section per connection, named devices as two-column tiles, unnamed ones folded into
/// labelled boxes.
class DeviceSections extends DeviceLayoutView {
  const DeviceSections({super.key, required super.devices, required super.rateOf, required super.selectedMac, required super.onSelect, super.downText});
  @override
  State<DeviceSections> createState() => _DeviceSectionsState();
}

class _DeviceSectionsState extends State<DeviceSections> with _UsesMakers {
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final home = homePrefixOf(widget.devices);
    Widget tile(Device d) => _Tile(
          title: label(d),
          sub: deviceStateText(d, widget.rateOf(d)),
          icon: icon(d),
          chosen: d.mac == widget.selectedMac,
          named: d.hasName,
          faded: !d.online,
          onTap: () => widget.onSelect(d.mac),
        );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _Ribbon(downText: widget.downText),
        const SizedBox(height: 14),
        for (final (conn, name, devices) in _byBranch(widget.devices)) ...[
          Container(
            margin: const EdgeInsets.only(bottom: 14),
            padding: const EdgeInsets.only(left: 10),
            decoration: BoxDecoration(border: Border(left: BorderSide(color: c.accent, width: 3))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('$name · ${devices.length}', style: SfText.eyebrow.copyWith(color: c.muted)),
              const SizedBox(height: 6),
              _grid(2, [for (final d in devices.where((d) => d.hasName)) tile(d)]),
              for (final (key, title, group) in unnamedGroups(devices.where((d) => !d.hasName).toList(), home)) ...[
                const SizedBox(height: 6),
                if (group.length == 1)
                  _grid(2, [tile(group.single)])
                else ...[
                  _Fold(
                    title: title,
                    count: group.length,
                    open: _isOpen('${conn.name}-$key', group),
                    onTap: () => toggle('${conn.name}-$key'),
                  ),
                  if (_isOpen('${conn.name}-$key', group)) ...[
                    const SizedBox(height: 6),
                    _grid(key == 'v6' ? 1 : 2, [for (final d in group) tile(d)]),
                  ],
                ],
              ],
            ]),
          ),
        ],
      ]),
    );
  }

  bool _isOpen(String key, List<Device> group) => open.contains(key) || group.any((d) => d.mac == widget.selectedMac);
}

/// B: the tree turned on its side. Each branch wraps its devices as chips, so even unnamed ones
/// fit; only IPv6-only ones are folded.
class DeviceChipTree extends DeviceLayoutView {
  const DeviceChipTree({super.key, required super.devices, required super.rateOf, required super.selectedMac, required super.onSelect, super.downText});
  @override
  State<DeviceChipTree> createState() => _DeviceChipTreeState();
}

class _DeviceChipTreeState extends State<DeviceChipTree> with _UsesMakers {
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final home = homePrefixOf(widget.devices);
    Widget chip(Device d) {
      final rate = widget.rateOf(d);
      final named = d.hasName;
      final text = named ? d.name : (Makers.isRandomized(d.mac) || makers?.lookup(d.mac) != null ? label(d) : d.ip);
      return _Chip(
        text: text,
        icon: icon(d),
        chosen: d.mac == widget.selectedMac,
        named: named,
        onTap: () => widget.onSelect(d.mac),
        semantics: '$text, ${deviceStateText(d, rate)}',
      );
    }

    Widget branch(String title, String sub, List<Widget> chips) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 14,
              height: 16,
              margin: const EdgeInsets.only(right: 8),
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: c.muted.withValues(alpha: 0.4), width: 2), bottom: BorderSide(color: c.muted.withValues(alpha: 0.4), width: 2)),
                borderRadius: const BorderRadius.only(bottomLeft: Radius.circular(8)),
              ),
            ),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(10), border: Border.all(color: c.line, width: 1)),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(title, style: _titleStyle(c.ink)),
                    const SizedBox(width: 6),
                    Text(sub, style: _subStyle(c.muted)),
                  ]),
                ),
                const SizedBox(height: 6),
                Wrap(spacing: 5, runSpacing: 5, children: chips),
              ]),
            ),
          ]),
        );

    final rows = <Widget>[];
    for (final (conn, name, devices) in _byBranch(widget.devices)) {
      final groups = unnamedGroups(devices.where((d) => !d.hasName).toList(), home);
      final plain = groups.where((g) => g.$1 == 'plain').expand((g) => g.$3);
      rows.add(branch(name, '${devices.length}', [for (final d in devices.where((d) => d.hasName)) chip(d), for (final d in plain) chip(d)]));
      for (final (key, title, group) in groups.where((g) => g.$1 != 'plain')) {
        final k = '${conn.name}-$key';
        final isOpen = key != 'v6' || open.contains(k) || group.any((d) => d.mac == widget.selectedMac);
        rows.add(branch(
          key == 'v6' ? '↳ IPv6 only' : '↳ ${title.replaceFirst('Behind another router · ', 'Another router · ')}',
          '${group.length}',
          [
            if (isOpen) ...[
              for (final d in group) chip(d),
              if (key == 'v6') _Chip(text: 'Fold ▴', chosen: false, named: false, onTap: () => toggle(k)),
            ] else
              _Chip(text: '${group.length} unknown · show ▸', chosen: false, named: false, onTap: () => toggle(k)),
          ],
        ));
      }
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _Ribbon(downText: widget.downText),
        Container(
          margin: const EdgeInsets.only(left: 14, top: 0),
          padding: const EdgeInsets.only(left: 4, top: 6),
          decoration: BoxDecoration(border: Border(left: BorderSide(color: c.muted.withValues(alpha: 0.4), width: 2))),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows),
        ),
      ]),
    );
  }
}

/// C: named devices first as big tiles, the tree shrunk to a ribbon, and unnamed ones as
/// counters that open when you care.
class DeviceNamedFirst extends DeviceLayoutView {
  const DeviceNamedFirst({super.key, required super.devices, required super.rateOf, required super.selectedMac, required super.onSelect, super.downText});
  @override
  State<DeviceNamedFirst> createState() => _DeviceNamedFirstState();
}

class _DeviceNamedFirstState extends State<DeviceNamedFirst> with _UsesMakers {
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final named = widget.devices.where((d) => d.hasName).toList();
    final unnamed = widget.devices.where((d) => !d.hasName).toList();
    final branchName = {for (final (conn, name) in deviceBranches) conn: name};
    final groups = unnamedGroups(unnamed, homePrefixOf(widget.devices));
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _Ribbon(downText: widget.downText, extra: [
          for (final (_, name, devices) in _byBranch(widget.devices))
            Container(
              margin: const EdgeInsets.only(right: 4),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(10), border: Border.all(color: c.line, width: 1)),
              child: Text('$name ${devices.length}', style: _titleStyle(c.ink, 12)),
            ),
        ]),
        const SizedBox(height: 14),
        if (named.isNotEmpty) ...[
          Text('Your devices · ${named.length}', style: SfText.eyebrow.copyWith(color: c.muted)),
          const SizedBox(height: 6),
          _grid(3, [
            for (final d in named)
              _Tile(
                title: d.name,
                sub: '${branchName[d.connection] ?? ''} · ${deviceStateText(d, widget.rateOf(d))}',
                icon: icon(d),
                chosen: d.mac == widget.selectedMac,
                named: true,
                big: true,
                faded: !d.online,
                onTap: () => widget.onSelect(d.mac),
              ),
          ], gap: 5),
          const SizedBox(height: 14),
        ],
        if (unnamed.isNotEmpty) ...[
          Text('Not named yet · ${unnamed.length}', style: SfText.eyebrow.copyWith(color: c.muted)),
          const SizedBox(height: 6),
          for (final (key, title, group) in groups) ...[
            _Fold(
              title: key == 'plain' ? 'No name, on your network' : title,
              count: group.length,
              open: _isOpen(key, group),
              onTap: () => toggle(key),
            ),
            if (_isOpen(key, group))
              Padding(
                padding: const EdgeInsets.only(top: 5, bottom: 2),
                child: Wrap(spacing: 5, runSpacing: 5, children: [
                  for (final d in group)
                    _Chip(
                      text: Makers.isRandomized(d.mac) || makers?.lookup(d.mac) != null ? '${label(d)} · ${d.ip}' : d.ip,
                      icon: icon(d),
                      chosen: d.mac == widget.selectedMac,
                      named: false,
                      onTap: () => widget.onSelect(d.mac),
                    ),
                ]),
              ),
            const SizedBox(height: 5),
          ],
        ],
      ]),
    );
  }

  bool _isOpen(String key, List<Device> group) => open.contains(key) || group.any((d) => d.mac == widget.selectedMac);
}

/// The devices the router remembers but that are not connected now, folded at the bottom.
class InactiveDevices extends StatefulWidget {
  const InactiveDevices({super.key, required this.devices, required this.selectedMac, required this.onSelect, this.forceOpen = false});
  final List<Device> devices;
  final String? selectedMac;
  final ValueChanged<String> onSelect;
  final bool forceOpen;
  @override
  State<InactiveDevices> createState() => _InactiveDevicesState();
}

class _InactiveDevicesState extends State<InactiveDevices> with _UsesMakers {
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final isOpen = open.contains('all') || widget.forceOpen || widget.devices.any((d) => d.mac == widget.selectedMac);
    final sorted = [...widget.devices]..sort((a, b) {
        int rank(Device d) => d.hasName ? 0 : (d.onlyLinkLocal ? 2 : 1);
        final r = rank(a).compareTo(rank(b));
        return r != 0 ? r : a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _Fold(title: 'Not active now', count: widget.devices.length, open: isOpen, onTap: () => toggle('all')),
        if (isOpen) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 6, 2, 6),
            child: Text('The router remembers these, but they have no connection open right now.', style: SfText.sub.copyWith(color: c.muted, fontSize: 12.5)),
          ),
          Wrap(spacing: 5, runSpacing: 5, children: [
            for (final d in sorted)
              _Chip(
                text: d.hasName ? d.name : (d.onlyLinkLocal ? 'IPv6 · ${d.ip.replaceFirst('fe80::', '')}' : '${label(d)} · ${d.ip}'),
                icon: icon(d),
                chosen: d.mac == widget.selectedMac,
                named: d.hasName,
                onTap: () => widget.onSelect(d.mac),
              ),
          ]),
        ],
      ]),
    );
  }
}
