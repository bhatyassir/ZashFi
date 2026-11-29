import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide FormField;

import '../../../ui/components/sf_components.dart';
import '../../../ui/icons/sf_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../home/home_parsers.dart';
import '../feature_models.dart';

/// The cable ports drawn like the back of the router (lit when a cable is in), Wi-Fi and
/// virtual ports as chips, and each network as a card with its address and traffic.
class NetworkPictureView extends StatefulWidget {
  const NetworkPictureView({super.key, required this.picture, this.onLiveTraffic});
  final NetworkPicture picture;
  final VoidCallback? onLiveTraffic;
  @override
  State<NetworkPictureView> createState() => _NetworkPictureViewState();
}

class _NetworkPictureViewState extends State<NetworkPictureView> {
  String? _selected;
  bool _init = false;

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final p = widget.picture;
    final cable = p.ports.where((x) => x.kind == PortKind.internet || x.kind == PortKind.lan).toList();
    final wireless = p.ports.where((x) => x.kind == PortKind.wireless).toList();
    final virtual = p.ports.where((x) => x.kind == PortKind.bridge || x.kind == PortKind.other).toList();
    if (!_init) {
      _init = true;
      for (final x in cable) {
        if (x.kind == PortKind.internet) {
          _selected = x.name;
          break;
        }
      }
    }
    final most = p.links.isEmpty ? 1 : math.max(1, p.links.map((l) => math.max(l.rxBytes ?? 0, l.txBytes ?? 0)).reduce(math.max));
    NetPort? selected;
    for (final x in cable) {
      if (x.name == _selected) selected = x;
    }
    return Gap(spacing: 14, [
      if (cable.isNotEmpty) ...[
        const SectionTitle('Router ports'),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(18), border: Border.all(color: c.line)),
          child: Gap(spacing: 10, [
            for (var i = 0; i < cable.length; i += 5)
              Row(children: [
                for (var j = 0; j < 5; j++) ...[
                  if (j > 0) const SizedBox(width: 8),
                  Expanded(
                    child: i + j < cable.length
                        ? _PortTile(
                            port: cable[i + j],
                            selected: _selected == cable[i + j].name,
                            onTap: () => setState(() => _selected = _selected == cable[i + j].name ? null : cable[i + j].name),
                          )
                        : const SizedBox.shrink(),
                  ),
                ],
              ]),
            Wrap(spacing: 14, children: const [
              _Legend(SfHue.blue, 'Internet'),
              _Legend(SfHue.green, 'Home devices'),
              _Legend(SfHue.slate, 'Unplugged'),
            ]),
            if (selected != null) _PortDetail(selected),
          ]),
        ),
      ],
      if (p.links.isNotEmpty) ...[
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          const SectionTitle('Networks'),
          if (widget.onLiveTraffic != null) PageLink('Live traffic', onTap: widget.onLiveTraffic!),
        ]),
        for (final l in p.links) _LinkCard(l, most),
      ],
      if (wireless.isNotEmpty) ...[
        const SectionTitle('Wireless interfaces'),
        ..._pairs(wireless, SfIcons.wifi, SfHue.teal),
      ],
      if (virtual.isNotEmpty) ...[
        const Padding(padding: EdgeInsets.only(top: 6), child: Eyebrow('Bridges and virtual ports')),
        ..._pairs(virtual, SfIcons.link, SfHue.violet),
      ],
    ]);
  }

  List<Widget> _pairs(List<NetPort> ports, SfIconData icon, SfHue hue) => [
        for (var i = 0; i < ports.length; i += 2)
          Row(children: [
            Expanded(child: _SmallPortCard(ports[i], icon, hue)),
            const SizedBox(width: 8),
            Expanded(child: i + 1 < ports.length ? _SmallPortCard(ports[i + 1], icon, hue) : const SizedBox.shrink()),
          ]),
      ];
}

String _speedText(int? mbps) {
  if (mbps == null) return '—';
  if (mbps >= 1000 && mbps % 1000 == 0) return '${mbps ~/ 1000}G';
  if (mbps >= 1000) return '${(mbps / 1000).toStringAsFixed(1)}G';
  return '${mbps}M';
}

class _PortTile extends StatelessWidget {
  const _PortTile({required this.port, required this.selected, required this.onTap});
  final NetPort port;
  final bool selected;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final hue = !port.connected ? SfHue.slate : (port.kind == PortKind.internet ? SfHue.blue : SfHue.green);
    final (fg, bg) = hue.colors(c);
    return Semantics(
      button: true,
      label: 'Show port ${port.name}',
      child: Material(
        color: port.connected ? bg : c.sunk,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: selected ? BorderSide(color: fg, width: 2) : BorderSide.none,
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(children: [
              SfIcon(SfIcons.port, size: 22, color: port.connected ? fg : c.muted),
              const SizedBox(height: 3),
              Text(port.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: port.connected ? fg : c.muted, fontSize: 11, fontWeight: FontWeight.w700)),
              Text(port.connected ? _speedText(port.speedMbps) : 'off', style: TextStyle(color: c.muted, fontSize: 10.5)),
            ]),
          ),
        ),
      ),
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend(this.hue, this.label);
  final SfHue hue;
  final String label;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Container(width: 8, height: 8, decoration: BoxDecoration(color: hue.colors(c).$1, shape: BoxShape.circle)),
      const SizedBox(width: 5),
      Text(label, style: TextStyle(color: c.muted, fontSize: 11.5)),
    ]);
  }
}

class _PortDetail extends StatelessWidget {
  const _PortDetail(this.port);
  final NetPort port;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: c.sunk, borderRadius: BorderRadius.circular(12)),
      child: Gap(spacing: 4, crossAxisAlignment: CrossAxisAlignment.start, [
        Text('${port.name} · ${port.kind == PortKind.internet ? 'internet port' : 'home port'}',
            style: TextStyle(color: c.ink, fontWeight: FontWeight.w600)),
        Text(
          port.connected
              ? [port.speedMbps != null ? '${port.speedMbps} Mb/s' : 'Speed unknown', if (port.duplex != null) '${port.duplex} duplex']
                  .join(' · ')
              : 'No cable plugged in',
          style: SfText.sub.copyWith(color: c.muted),
        ),
        Text('↓ ${HomeParsers.formatBytes(port.rxBytes)}  ↑ ${HomeParsers.formatBytes(port.txBytes)} since the router started',
            style: SfText.sub.copyWith(color: c.muted)),
      ]),
    );
  }
}

class _SmallPortCard extends StatelessWidget {
  const _SmallPortCard(this.port, this.icon, this.hue);
  final NetPort port;
  final SfIconData icon;
  final SfHue hue;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(14), border: Border.all(color: c.line)),
      child: Row(children: [
        HueTile(icon: icon, hue: port.connected ? hue : SfHue.slate, size: 34),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(port.name,
                maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: c.ink, fontWeight: FontWeight.w600, fontSize: 13)),
            Text('↓ ${HomeParsers.formatBytes(port.rxBytes)} ↑ ${HomeParsers.formatBytes(port.txBytes)}',
                maxLines: 1, style: TextStyle(color: c.muted, fontSize: 11.5)),
          ]),
        ),
      ]),
    );
  }
}

(SfIconData, SfHue) _linkLook(String name, String protocol) {
  final n = name.toLowerCase(), pr = protocol.toLowerCase();
  if (n.startsWith('wan')) return (SfIcons.globe, SfHue.blue);
  if (n.startsWith('lan')) return (SfIcons.home, SfHue.green);
  if (n.contains('guest')) return (SfIcons.wifi, SfHue.teal);
  if (n.contains('vpn') || n.contains('wg') || n.contains('tailscale') || pr.contains('wireguard') || pr.contains('vpn')) {
    return (SfIcons.lock, SfHue.pink);
  }
  return (SfIcons.link, SfHue.violet);
}

class _LinkCard extends StatelessWidget {
  const _LinkCard(this.l, this.most);
  final NetLink l;
  final int most;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final (icon, hue) = _linkLook(l.name, l.protocol);
    final fg = hue.colors(c).$1;
    final facts = [l.address, l.device, if (l.uptimeSec != null) 'up ${HomeParsers.formatUptime(l.uptimeSec!)}'].whereType<String>();
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: c.line)),
      child: Gap(spacing: 8, crossAxisAlignment: CrossAxisAlignment.start, [
        Row(children: [
          HueTile(icon: icon, hue: l.up ? hue : SfHue.slate, size: 40),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(l.name.toUpperCase(), style: TextStyle(color: c.ink, fontWeight: FontWeight.w700, fontSize: 15)),
              Text(l.protocol, style: TextStyle(color: c.muted, fontSize: 12.5)),
            ]),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(color: l.up ? c.accentSoft : c.sunk, borderRadius: BorderRadius.circular(99)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Container(width: 7, height: 7, decoration: BoxDecoration(color: l.up ? c.accent : c.muted, shape: BoxShape.circle)),
              const SizedBox(width: 5),
              Text(l.up ? 'Up' : 'Down', style: TextStyle(color: l.up ? c.accent : c.muted, fontSize: 12, fontWeight: FontWeight.w600)),
            ]),
          ),
        ]),
        if (facts.isNotEmpty)
          Text(facts.join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis, style: SfText.mono.copyWith(color: c.muted)),
        if (l.rxBytes != null && l.txBytes != null) ...[
          _TrafficBar('↓', l.rxBytes!, most, fg),
          _TrafficBar('↑', l.txBytes!, most, c.warn),
        ],
      ]),
    );
  }
}

class _TrafficBar extends StatelessWidget {
  const _TrafficBar(this.arrow, this.bytes, this.most, this.color);
  final String arrow;
  final int bytes, most;
  final Color color;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Row(children: [
      Text(arrow, style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 12)),
      const SizedBox(width: 8),
      Expanded(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(99),
          child: SizedBox(
            height: 6,
            child: Stack(children: [
              Container(color: c.sunk),
              FractionallySizedBox(widthFactor: (bytes / most).clamp(0.02, 1.0), child: Container(color: color)),
            ]),
          ),
        ),
      ),
      const SizedBox(width: 8),
      SizedBox(width: 72, child: Text(HomeParsers.formatBytes(bytes), maxLines: 1, style: TextStyle(color: c.ink, fontSize: 12))),
    ]);
  }
}
