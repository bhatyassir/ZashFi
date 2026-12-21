import 'package:material_ui/material_ui.dart' hide FormField;

import '../../../ui/common/common.dart';
import '../../../ui/components/sf_components.dart';
import '../../../ui/icons/sf_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../../core/util/json.dart';
import '../../devices/devices.dart';
import '../../home/home_models.dart';
import '../bandwidth_meter.dart';
import '../feature_changes.dart';
import '../feature_models.dart';
import '../features.dart';
import '../phase3.dart';
import '../phase4.dart';
import '../router_changes.dart';
import '../../toolkit/ui/wifi_access_card.dart';
import '../../toolkit/wifi_access.dart';
import 'network_picture_view.dart';
import 'traffic_widgets.dart';

/// A button that opens a router web page; with UnTangled on the router, asks which one.
typedef RouterPageAction = Widget Function(String label, String featureId);

/// One native feature screen in the mock's "feature detail" style.
class FeatureScreen extends StatelessWidget {
  const FeatureScreen({
    super.key,
    required this.spec,
    required this.holder,
    required this.onSignInAgain,
    this.routerPageAction,
    this.changes,
    this.onDevice,
    this.routerModel = '',
    this.routerAddress = '',
    this.onLiveTraffic,
    this.footer,
  });
  final FeatureSpec spec;
  final LoadHolder<FeatureView> holder;
  final VoidCallback onSignInAgain;
  final RouterPageAction? routerPageAction;
  final ChangeController? changes;
  final ValueChanged<String>? onDevice;
  final String routerModel, routerAddress;
  final VoidCallback? onLiveTraffic;
  final List<Widget>? footer;

  @override
  Widget build(BuildContext context) => LoadStateView<FeatureView>(
        holder: holder,
        onSignInAgain: onSignInAgain,
        content: (context, view, isDemo) => FeatureViewContent(
          spec: spec,
          view: view,
          routerPageAction: routerPageAction,
          changes: isDemo ? null : changes,
          onDevice: onDevice,
          routerModel: routerModel,
          routerAddress: routerAddress,
          onLiveTraffic: onLiveTraffic,
          footer: footer,
        ),
      );
}

/// Which groups of rows are plain short facts (shown as a grid of tiles) and which need the list.
class SectionLook {
  SectionLook._();
  static bool asTiles(ViewSection section) =>
      section.rows.length >= 2 &&
      section.rows.length <= 8 &&
      section.rows.every((r) =>
          r.toggle == null &&
          r.onToggle == null &&
          r.extra == null &&
          !r.detail &&
          r.value.isNotBlank &&
          r.value.length <= 18 &&
          r.label.length <= 24 &&
          (r.sub == null || r.sub!.length <= 44));
}

class FeatureViewContent extends StatefulWidget {
  const FeatureViewContent({
    super.key,
    required this.spec,
    required this.view,
    this.routerPageAction,
    this.changes,
    this.onDevice,
    this.routerModel = '',
    this.routerAddress = '',
    this.onLiveTraffic,
    this.footer,
  });
  final FeatureSpec spec;
  final FeatureView view;
  final RouterPageAction? routerPageAction;
  final ChangeController? changes;
  final ValueChanged<String>? onDevice;
  final String routerModel, routerAddress;
  final VoidCallback? onLiveTraffic;
  final List<Widget>? footer;

  @override
  State<FeatureViewContent> createState() => _FeatureViewContentState();
}

class _FeatureViewContentState extends State<FeatureViewContent> {
  String? _actionError;

  @override
  void didUpdateWidget(FeatureViewContent old) {
    super.didUpdateWidget(old);
    if (!identical(old.view, widget.view)) _actionError = null;
  }

  void _request(PlanResult result) {
    switch (result) {
      case PlanReady(:final plan):
        setState(() => _actionError = null);
        widget.changes?.request(plan);
      case PlanInvalid(:final message):
        setState(() => _actionError = message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final spec = widget.spec, view = widget.view, changes = widget.changes;
    final custom = const {'health', 'bandwidth', 'live'}.contains(spec.id);
    final children = <Widget>[
      if (!custom)
        PageHeading(
          spec.title,
          subtitle: switch (spec.id) {
            'guest' => 'Separate Wi-Fi for visitors.',
            'interfaces' => 'See wired links and network addresses.',
            _ => view.summary,
          },
          status: view.pill?.text,
          tone: view.pill?.tone ?? PillTone.off,
        ),
      if (_actionError != null) Text(_actionError!, style: SfText.sub.copyWith(color: c.bad)),
    ];
    final request = changes != null ? _request : null;
    if (spec.id == 'health') {
      children.addAll(systemHealth(context, view, widget.routerModel, widget.routerAddress));
    } else if (spec.id == 'live') {
      children.addAll(liveTrafficPage(context, view));
    } else if (spec.id == 'bandwidth') {
      children.addAll(bandwidthPage(context, view, KnownDevices.of(context), widget.onDevice));
    } else if (view.network != null) {
      children.add(NetworkPictureView(picture: view.network!, onLiveTraffic: widget.onLiveTraffic));
    } else {
      for (final section in view.sections) {
        children.add(SectionTitle(section.heading));
        final formsVisible = changes != null && (section.form != null || section.moreForms.isNotEmpty);
        if (!const {'traffic', 'usage', 'guest', 'mesh'}.contains(spec.id) && !formsVisible && SectionLook.asTiles(section)) {
          children.addAll(metricGrid(section.rows));
          continue;
        }
        final mainRows = section.rows.where((r) => !r.detail).toList();
        final detailRows = section.rows.where((r) => r.detail).toList();
        final form = changes != null ? section.form : null;
        if (section.rows.isEmpty && form == null) {
          children.add(Note(section.emptyText ?? 'Nothing here.'));
          continue;
        }
        // One card per group: its rows, its folded details, and its own change form.
        children.add(SfList(children: [
          if (section.rows.isEmpty) FeatureRow(row: ViewRow(section.emptyText ?? 'Nothing here.'), request: null),
          for (final r in mainRows) FeatureRow(row: r, request: request),
          if (detailRows.isNotEmpty)
            FoldRow(
              title: 'Details',
              summary: detailRows.map((r) => r.value.isBlank ? r.label : r.value).join(' · '),
              children: [
                for (final r in detailRows) ...[const SfDivider(), FeatureRow(row: r, request: request)],
              ],
            ),
          if (form != null) FoldForm(form: form, submit: (r) => submitPlan(r, changes!)),
          if (changes != null)
            for (final f in section.moreForms) FoldForm(form: f, submit: (r) => submitPlan(r, changes)),
        ]));
      }
    }
    if (spec.id != 'bandwidth' && view.note != null) children.add(Note(view.note!));
    if (changes != null && view.forms.isNotEmpty) {
      children.add(const SectionTitle('Changes'));
      children.add(SfList(children: [for (final f in view.forms) FoldForm(form: f, submit: (r) => submitPlan(r, changes))]));
    }
    if (widget.footer != null) children.addAll(widget.footer!);
    if (widget.routerPageAction != null && spec.untangledId != null) {
      final hasActions = changes != null &&
          (view.forms.isNotEmpty || view.sections.any((s) => s.rows.any((r) => r.onToggle != null || r.extra != null)));
      children.add(widget.routerPageAction!(hasActions ? 'More in the router pages' : 'Change in the router pages', spec.untangledId!));
    }
    return PageScroll(children: children);
  }
}

/// Rows of two [MetricTile]s.
List<Widget> metricGrid(List<ViewRow> rows) => [
      for (final pair in rows.chunked(2))
        IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Expanded(child: MetricTile(pair[0].label, pair[0].value, note: pair[0].sub)),
            const SizedBox(width: 8),
            Expanded(child: pair.length > 1 ? MetricTile(pair[1].label, pair[1].value, note: pair[1].sub) : const SizedBox.shrink()),
          ]),
        ),
    ];

class FeatureRow extends StatelessWidget {
  const FeatureRow({super.key, required this.row, required this.request});
  final ViewRow row;
  final void Function(PlanResult)? request;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final r = row;
    final toggleAction = request != null ? r.onToggle : null;
    // A status picture in front of each row that has a state.
    final state = r.pill?.tone ?? (r.toggle == null ? null : (r.toggle! ? PillTone.ok : PillTone.off));
    final valueStyle = (r.mono ? SfText.mono : SfText.sub);
    final body = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(children: [
        if (state != null) ...[
          switch (state) {
            PillTone.ok => HueTile(icon: SfIcons.check, hue: SfHue.iris, size: 34, round: true),
            PillTone.warn => HueTile(icon: SfIcons.bolt, hue: SfHue.orange, size: 34, round: true),
            PillTone.bad => HueTile(icon: SfIcons.ban, hue: SfHue.red, size: 34, round: true),
            PillTone.off => HueTile(icon: SfIcons.more, hue: SfHue.slate, size: 34, round: true),
          },
          const SizedBox(width: 12),
        ],
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(r.label, maxLines: 3, overflow: TextOverflow.ellipsis, style: TextStyle(color: c.ink, fontWeight: FontWeight.w600)),
            if (r.value.isNotEmpty && r.toggle != null)
              Text(r.value, maxLines: 2, overflow: TextOverflow.ellipsis, style: valueStyle.copyWith(color: c.ink)),
            if (r.sub != null) Text(r.sub!, maxLines: 2, overflow: TextOverflow.ellipsis, style: valueStyle.copyWith(color: c.muted)),
            if (request != null && r.extra != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Material(
                  color: Colors.transparent,
                  shape: StadiumBorder(side: BorderSide(color: c.bad)),
                  child: InkWell(
                    customBorder: const StadiumBorder(),
                    onTap: () => request!(r.extra!.build()),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                      child: Text(r.extra!.label, style: TextStyle(color: c.bad, fontWeight: FontWeight.w600, fontSize: 12.5)),
                    ),
                  ),
                ),
              ),
          ]),
        ),
        if (r.value.isNotEmpty && r.toggle == null) ...[
          const SizedBox(width: 12),
          Flexible(
            child: Text(r.value,
                textAlign: TextAlign.end,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: valueStyle.copyWith(color: c.ink, fontWeight: FontWeight.w600)),
          ),
        ],
        if (r.toggle == null && r.pill != null) ...[const SizedBox(width: 8), Pill(r.pill!.text, tone: r.pill!.tone)],
        // Shows the router's current value; tapping asks for confirmation, so nothing changes until Apply.
        if (r.toggle != null) ...[const SizedBox(width: 8), SfSwitch(checked: r.toggle!, enabled: toggleAction != null)],
      ]),
    );
    if (toggleAction == null) return body;
    return InkWell(onTap: () => request!(toggleAction()), child: body);
  }
}

List<Widget> systemHealth(BuildContext context, FeatureView view, String routerModel, String routerAddress) {
  final c = SfTheme.of(context);
  final fields = view.sections.expand((s) => s.rows).toList();
  final resources = fields.where((r) => !r.detail && r.label != 'Running for').toList();
  final details = fields.where((r) => r.detail).toList();
  final uptime = fields.firstWhereOrNull((r) => r.label == 'Running for')?.value ?? 'Unavailable';
  return [
    PageHeading('System health', subtitle: routerModel, status: view.pill?.text, tone: view.pill?.tone ?? PillTone.off),
    SfCard(spacing: 10, children: [
      const SectionTitle('Resources'),
      Row(children: [
        for (final (i, r) in resources.indexed) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(
            child: MetricTile(r.label == 'Processor' ? 'CPU' : r.label, r.value,
                percent: int.tryParse(r.value.replaceAll('%', '')), blue: r.label == 'Memory'),
          ),
        ],
      ]),
    ]),
    SfCard(spacing: 10, children: [
      const SectionTitle('Router'),
      Row(children: [
        Expanded(child: MetricTile('Uptime', uptime)),
        const SizedBox(width: 8),
        const Expanded(child: MetricTile('System', 'OpenWrt')),
      ]),
      if (!routerAddress.isBlank) MetricTile('Address', routerAddress),
    ]),
    if (details.isNotEmpty) ...[
      const SectionTitle('System details'),
      SfList(children: [
        for (final r in details)
          SfListRow(
            title: r.label,
            subtitle: r.sub,
            icon: SfIcons.chip,
            hue: SfHue.slate,
            trailing: Text(r.value, style: SfText.mono.copyWith(color: c.muted)),
          ),
      ]),
    ],
  ];
}

Widget _missingTraffic(String message, BuildContext context) => SfCard(spacing: 6, children: [
      const SectionTitle('Traffic data unavailable'),
      Text(message, style: SfText.sub.copyWith(color: SfTheme.of(context).muted)),
    ]);

List<Widget> liveTrafficPage(BuildContext context, FeatureView view) {
  final c = SfTheme.of(context);
  final wan = view.internetPort == null ? null : view.portTraffic[view.internetPort];
  return [
    const PageHeading('Live traffic', subtitle: 'Download and upload across the router.'),
    if (wan != null)
      TrafficPanel(title: 'Internet traffic', down: wan.currentRx, up: wan.currentTx, history: wan.history)
    else
      _missingTraffic('The router has no usable internet port readings.', context),
    const SectionTitle('Interfaces'),
    SfList(children: [
      for (final e in view.portTraffic.entries)
        SfListRow(
          title: e.key,
          subtitle: e.key == view.internetPort ? 'Internet' : (e.key == 'br-lan' ? 'Local network' : null),
          icon: SfIcons.port,
          hue: SfHue.blue,
          trailing: e.value == null
              ? Text('Unavailable', style: SfText.sub.copyWith(color: c.muted))
              : RatePair(e.value!.currentRx, e.value!.currentTx),
        ),
    ]),
  ];
}

Widget _usageListTitle(int size) => Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
      const SectionTitle('Devices now'),
      Pill(size == 1 ? '1 device' : '$size devices', tone: PillTone.off),
    ]);

final _macKey = RegExp(r'^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$');

List<Widget> bandwidthPage(BuildContext context, FeatureView view, List<Device> devices, ValueChanged<String>? onDevice) {
  final c = SfTheme.of(context);
  final out = <Widget>[const PageHeading('Who is using the internet', subtitle: 'See how much bandwidth each device is using.')];
  final picture = view.bandwidth;
  final combined = view.combinedTraffic;
  if (picture != null) {
    final byTime = <int, List<TrafficSample>>{};
    for (final s in picture.timedHistory.values.expand((l) => l)) {
      byTime.putIfAbsent(s.timeNs, () => []).add(s);
    }
    final times = byTime.keys.toList()..sort();
    final history = [
      for (final t in times)
        TrafficSample(t, byTime[t]!.fold(0.0, (a, s) => a + s.downBytesPerSec), byTime[t]!.fold(0.0, (a, s) => a + s.upBytesPerSec)),
    ];
    final total = picture.totalDownBytesPerSec + picture.totalUpBytesPerSec;
    out.add(TrafficPanel(title: 'All devices', down: picture.totalDownBytesPerSec, up: picture.totalUpBytesPerSec, history: history));
    out.add(_usageListTitle(picture.devices.length));
    out.add(SfList(dividers: false, children: [
      for (final (i, reading) in picture.devices.indexed) ...[
        if (i > 0) const SfDivider(),
        Builder(builder: (context) {
          final device = devices.firstWhereOrNull((d) => d.mac.toLowerCase() == (reading.mac ?? '').toLowerCase()) ??
              devices.singleWhereOrNull((d) => reading.mac == null && d.uniqueOnlineIp(devices) == reading.address);
          return SfListRow(
            title: reading.name,
            subtitle: [device?.connection.label, reading.address].whereType<String>().join(' · '),
            icon: SfIcons.devices,
            hue: SfHue.orange,
            trailing: RatePair(reading.downBytesPerSec, reading.upBytesPerSec),
            onTap: (device != null && onDevice != null) ? () => onDevice(device.mac) : null,
          );
        }),
        ShareBar(reading.downBytesPerSec + reading.upBytesPerSec, total),
      ],
      if (picture.devices.isEmpty) const SfListRow(title: 'No devices have active internet connections.'),
    ]));
  } else if (combined != null) {
    final total = combined.values.fold(0.0, (a, b) => a + b);
    final rows = view.sections.firstOrNull?.rows ?? const <ViewRow>[];
    final entries = stableSorted(combined.entries, (a, b) => b.value.compareTo(a.value));
    out.add(SfCard(spacing: 10, children: [
      const SectionTitle('Combined speed'),
      TrafficReading('Download and upload total', RealtimeStats.rateText(total), c.accent),
      Text('Separate download and upload readings are unavailable.', style: SfText.sub.copyWith(color: c.muted)),
    ]));
    out.add(_usageListTitle(combined.length));
    out.add(SfList(dividers: false, children: [
      for (final (i, e) in entries.indexed) ...[
        if (i > 0) const SfDivider(),
        Builder(builder: (context) {
          // Keyed by hardware address when the router knows it, else by address.
          final device = devices.firstWhereOrNull((d) => d.mac.toUpperCase() == e.key.toUpperCase()) ??
              devices.singleWhereOrNull((d) => d.uniqueOnlineIp(devices) == e.key);
          final mapped = rows.getOrNull(i);
          final address = device?.ip.nullIfBlank ?? (_macKey.hasMatch(e.key) ? null : e.key);
          return SfListRow(
            title: device?.name ?? mapped?.label ?? e.key,
            subtitle: [device?.connection.label, address ?? mapped?.sub].whereType<String>().join(' · '),
            icon: SfIcons.devices,
            hue: SfHue.orange,
            trailing: Text(RealtimeStats.rateText(e.value), style: SfText.mono.copyWith(color: c.ink)),
            onTap: (device != null && onDevice != null) ? () => onDevice(device.mac) : null,
          );
        }),
        ShareBar(e.value, total),
      ],
      if (combined.isEmpty) const SfListRow(title: 'No devices have active internet connections.'),
    ]));
  } else if (view.note != null) {
    out.add(_missingTraffic(view.note!, context));
  } else {
    out.add(SfCard(children: [SectionTitle(view.summary)]));
  }
  return out;
}

/// One entry of the "All features" list that is not a [FeatureSpec].
class ExtraEntry {
  const ExtraEntry(this.group, this.title, this.subtitle, this.onTap, {this.icon, this.spotlight = false});
  final String group, title, subtitle;
  final VoidCallback onTap;
  final SfIconData? icon;

  /// Shown as the large card at the top of More.
  final bool spotlight;
}

(SfIconData, SfHue) groupLook(String group) => switch (group) {
      Features.internet => (SfIcons.globe, SfHue.blue),
      Features.wifi => (SfIcons.wifi, SfHue.steel),
      Features.protection => (SfIcons.shield, SfHue.violet),
      Features.vpn => (SfIcons.lock, SfHue.pink),
      Features.speed => (SfIcons.chart, SfHue.orange),
      Features.system => (SfIcons.chip, SfHue.slate),
      'Router pages' => (SfIcons.router, SfHue.iris),
      'Tools' => (SfIcons.tools, SfHue.orange),
      _ => (SfIcons.settings, SfHue.slate),
    };

SfIconData? featureIcon(String id) => switch (id) {
      'wireless' => SfIcons.wifi,
      'guest' => SfIcons.users,
      'mesh' => SfIcons.router,
      'extend' => SfIcons.link,
      'interfaces' => SfIcons.port,
      'live' => SfIcons.bolt,
      'routes' => SfIcons.arrows,
      'wan' => SfIcons.globe,
      'lan' => SfIcons.router,
      'ipv6' => SfIcons.chip,
      'dualwan' => SfIcons.link,
      'ddns' => SfIcons.pin,
      'protection' => SfIcons.shield,
      'parental' => SfIcons.users,
      'firewall' => SfIcons.ban,
      'portfwd' => SfIcons.port,
      'dmz' => SfIcons.devices,
      'upnp' => SfIcons.gamepad,
      'vpn' => SfIcons.lock,
      'tailscale' => SfIcons.globe,
      'qos' => SfIcons.gauge,
      'traffic' => SfIcons.chart,
      'bandwidth' => SfIcons.devices,
      'usage' => SfIcons.chart,
      'admin' => SfIcons.settings,
      'health' => SfIcons.chip,
      'services' => SfIcons.tools,
      'kernellog' => SfIcons.pencil,
      'log' => SfIcons.search,
      'doctor' => SfIcons.check,
      'usb' => SfIcons.archive,
      'software' => SfIcons.bag,
      _ => null,
    };

SfIconData? _extraIcon(String title) {
  if (title.startsWith('Activity')) return SfIcons.chart;
  if (title.startsWith('Devices')) return SfIcons.devices;
  if (title.startsWith('About')) return SfIcons.bulb;
  if (title.startsWith('Settings')) return SfIcons.settings;
  return null;
}

Widget chevron(BuildContext context) => SfIcon(SfIcons.chevronRight, size: 18, color: SfTheme.of(context).muted);

/// The mock's "All features" screen: every feature grouped, plus app-level entries.
class AllFeaturesList extends StatefulWidget {
  const AllFeaturesList({
    super.key,
    required this.onOpenFeature,
    required this.extras,
    this.isAllowed,
    this.frequent = const [],
    this.scrollController,
    this.filter = '',
    this.onFilterChange,
  });
  final ValueChanged<String> onOpenFeature;
  final List<ExtraEntry> extras;

  /// Hides features the login's permissions cannot use (unknown permissions hide nothing).
  final bool Function(String)? isAllowed;

  /// The most opened features, shown first.
  final List<String> frequent;
  final ScrollController? scrollController;
  final String filter;
  final ValueChanged<String>? onFilterChange;

  @override
  State<AllFeaturesList> createState() => _AllFeaturesListState();
}

class _AllFeaturesListState extends State<AllFeaturesList> {
  late final TextEditingController _filter = TextEditingController(text: widget.filter);

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  bool _allowed(String id) => widget.isAllowed?.call(id) ?? true;

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final q = _filter.text.trim().toLowerCase();
    bool match(List<String> labels) => labels.any((l) => l.toLowerCase().contains(q));
    final specs = Features.all.where((s) => _allowed(s.id) && match([s.title, s.listSubtitle, s.group])).toList();
    final extras = widget.extras.where((e) => match([e.title, e.subtitle, e.group])).toList();
    final spotlight = extras.where((e) => e.spotlight).toList();
    final quick = q.isEmpty ? widget.frequent.map(Features.byId).whereType<FeatureSpec>().toList() : const <FeatureSpec>[];
    // Tools first (they are the everyday ones), then the router's features, then app pages.
    final extraGroups = extras.where((e) => !e.spotlight).map((e) => e.group).toSet();
    final groups = <String>[
      if (extraGroups.contains('Tools')) 'Tools',
      ...Features.groups,
      ...extraGroups.where((g) => g != 'Tools'),
    ];
    final hidden = Features.all.where((s) => !_allowed(s.id)).length;
    final children = <Widget>[
      PageHeading('More', status: '${specs.length + extras.length} features', tone: PillTone.off),
      SfField(
        controller: _filter,
        label: 'Find a feature',
        onChanged: (v) {
          setState(() {});
          widget.onFilterChange?.call(v);
        },
      ),
      if (specs.isEmpty && extras.isEmpty) const Note('No features match your search.'),
      for (final e in spotlight) _SpotlightCard(entry: e),
      if (quick.isNotEmpty) ...[
        _Section('Frequently used', SfHue.slate, [
          for (final s in quick)
            _FeatureCard(
              title: s.title,
              subtitle: s.listSubtitle,
              icon: featureIcon(s.id) ?? groupLook(s.group).$1,
              hue: groupLook(s.group).$2,
              onTap: () => widget.onOpenFeature(s.id),
            ),
        ]),
      ],
    ];
    for (final group in groups) {
      final gs = specs.where((s) => s.group == group).toList();
      final ge = extras.where((e) => e.group == group && !e.spotlight).toList();
      if (gs.isEmpty && ge.isEmpty) continue;
      final (groupIcon, hue) = groupLook(group);
      children.add(_Section(group, hue, [
        for (final s in gs)
          _FeatureCard(
            title: s.title,
            subtitle: s.listSubtitle,
            icon: featureIcon(s.id) ?? groupIcon,
            hue: hue,
            onTap: () => widget.onOpenFeature(s.id),
          ),
        for (final e in ge)
          _FeatureCard(title: e.title, subtitle: e.subtitle, icon: e.icon ?? _extraIcon(e.title) ?? groupIcon, hue: hue, onTap: e.onTap),
      ]));
    }
    if (hidden > 0) {
      children.add(Note('$hidden features are hidden because this router login is not allowed to use them. '
          "Signing in as root, or installing the app's router permission file (docs/router), shows them."));
    }
    return ColoredBox(
      color: c.bg,
      child: SingleChildScrollView(
        controller: widget.scrollController,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
        child: Gap(spacing: 12, children),
      ),
    );
  }
}

const _radius = 22.0;

/// One group of More: a small label, then its features as a compact grid on one surface.
class _Section extends StatelessWidget {
  const _Section(this.title, this.hue, this.tiles);
  final String title;
  final SfHue hue;
  final List<Widget> tiles;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final (fg, _) = hue.colors(c);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 8),
        child: Row(children: [
          Container(width: 6, height: 6, decoration: BoxDecoration(color: fg, shape: BoxShape.circle)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(title,
                style: TextStyle(fontFamily: sfBodyFont, color: c.ink, fontWeight: FontWeight.w600, fontSize: 14.5)),
          ),
          Text('${tiles.length}', style: TextStyle(fontFamily: sfMonoFont, color: c.muted, fontSize: 12)),
        ]),
      ),
      Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(_radius)),
        child: LayoutBuilder(builder: (context, box) {
          final columns = box.maxWidth >= 560 ? 6 : (box.maxWidth >= 330 ? 4 : 3);
          final width = box.maxWidth / columns;
          return Wrap(children: [for (final t in tiles) SizedBox(width: width, height: 94, child: t)]);
        }),
      ),
    ]);
  }
}

/// A launcher-style tile: a tinted icon and a short name. The longer description is read out
/// by screen readers and shown in search results' matching.
class _FeatureCard extends StatelessWidget {
  const _FeatureCard({required this.title, required this.subtitle, required this.icon, required this.hue, required this.onTap});
  final String title, subtitle;
  final SfIconData icon;
  final SfHue hue;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final (fg, bg) = hue.colors(c);
    return Semantics(
      button: true,
      label: 'Open $title. $subtitle',
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(3, 8, 3, 4),
            child: Column(children: [
              Container(
                width: 42,
                height: 42,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(14)),
                child: SfIcon(icon, size: 21, color: fg),
              ),
              const SizedBox(height: 7),
              Flexible(
                  child: Text(title,
                  maxLines: 2,
                  textAlign: TextAlign.center,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontFamily: sfBodyFont, color: c.ink, fontWeight: FontWeight.w500, fontSize: 11.5, height: 1.2))),
            ]),
          ),
        ),
      ),
    );
  }
}

/// The App Store banner at the top of More: one compact row.
class _SpotlightCard extends StatelessWidget {
  const _SpotlightCard({required this.entry});
  final ExtraEntry entry;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Semantics(
      button: true,
      label: 'Open ${entry.title}',
      child: Material(
        borderRadius: BorderRadius.circular(_radius),
        clipBehavior: Clip.antiAlias,
        child: Ink(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(_radius),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color.lerp(c.accent, Colors.white, c.isDark ? 0.12 : 0.1)!, c.accent],
            ),
          ),
          child: InkWell(
            onTap: entry.onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
              child: Row(children: [
                Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: c.accentInk.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(14)),
                  child: SfIcon(entry.icon ?? SfIcons.bag, size: 22, color: c.accentInk),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(entry.title,
                        style: TextStyle(fontFamily: sfDisplayFont, color: c.accentInk, fontWeight: FontWeight.w700, fontSize: 17)),
                    const SizedBox(height: 2),
                    Text(entry.subtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontFamily: sfBodyFont, color: c.accentInk.withValues(alpha: 0.8), fontSize: 12, height: 1.3)),
                  ]),
                ),
                const SizedBox(width: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  decoration: BoxDecoration(color: c.surface, borderRadius: BorderRadius.circular(20)),
                  child: Text('Browse',
                      style: TextStyle(fontFamily: sfBodyFont, color: c.accent, fontWeight: FontWeight.w700, fontSize: 13)),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// The Wi-Fi tab: one card per network, then the wireless tools.
class WifiOverview extends StatelessWidget {
  const WifiOverview({
    super.key,
    required this.spec,
    required this.holder,
    required this.devices,
    required this.onSignInAgain,
    required this.onOpen,
    required this.changes,
    required this.footer,
    this.scrollController,
  });
  final FeatureSpec spec;
  final LoadHolder<FeatureView> holder;
  final DeviceList? devices;
  final VoidCallback onSignInAgain;
  final ValueChanged<WifiNetworkKey> onOpen;
  final ChangeController? changes;
  final List<Widget> footer;
  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context) => LoadStateView<FeatureView>(
        holder: holder,
        onSignInAgain: onSignInAgain,
        content: (context, view, demo) {
          if (view.wifiNetworks.isEmpty) {
            return FeatureViewContent(spec: spec, view: view, changes: demo ? null : changes, footer: footer);
          }
          return PageScroll(controller: scrollController, spacing: 12, children: [
            PageHeading('Wi-Fi',
                subtitle: 'Manage your networks and wireless radios.', status: view.pill?.text, tone: view.pill?.tone ?? PillTone.off),
            for (final n in view.wifiNetworks)
              WifiNetworkCard(
                name: n.name,
                band: n.band,
                channel: n.channel,
                enabled: n.view.pill?.tone == PillTone.ok,
                clients: n.key.ifname == null ? null : devices?.wifiClients[n.key.ifname]?.length,
                onTap: () => onOpen(n.key),
              ),
            ...footer,
          ]);
        },
      );
}

/// One Wi-Fi network: at a glance, its devices, and its settings.
class WifiNetworkScreen extends StatelessWidget {
  const WifiNetworkScreen({
    super.key,
    required this.holder,
    required this.networkKey,
    required this.devices,
    required this.onSignInAgain,
    required this.changes,
    required this.onDevice,
    this.phoneMac,
  });
  final LoadHolder<FeatureView> holder;
  final WifiNetworkKey networkKey;

  /// This phone's hardware address, when it is one of the router's devices.
  final String? phoneMac;
  final DeviceList? devices;
  final VoidCallback onSignInAgain;
  final ChangeController? changes;
  final ValueChanged<String> onDevice;

  @override
  Widget build(BuildContext context) => LoadStateView<FeatureView>(
        holder: holder,
        onSignInAgain: onSignInAgain,
        content: (context, view, _) {
          final network = view.wifiNetworks.singleWhereOrNull((n) => n.key.matches(networkKey));
          if (network == null) {
            return const Padding(padding: EdgeInsets.all(16), child: Note('This Wi-Fi network is unavailable.'));
          }
          final clients = network.key.ifname == null ? null : devices?.wifiClients[network.key.ifname];
          final status = network.view.pill;
          final settings = network.view.sections.firstOrNull;
          final hue = network.band == '5 GHz' ? SfHue.blue : SfHue.iris;
          final metrics = [
            ViewRow('Band', value: network.band),
            ViewRow('Security', value: network.security),
            ViewRow('Connected', value: clients == null ? 'Unavailable' : devicesText(clients.length)),
            ...?settings?.rows,
          ].where((r) => r.value.isNotBlank).toList();
          final changes = this.changes;
          final section = network.key.section;
          final enabled = network.enabled;
          return PageScroll(children: [
            PageHeading(network.name,
                subtitle: 'Wi-Fi network · ${network.band}', status: status?.text, tone: status?.tone ?? PillTone.off),
            SfCard(spacing: 9, children: [
              Row(children: [
                const Expanded(child: SectionTitle('Network at a glance')),
                HueTile(icon: SfIcons.wifi, hue: hue, size: 35),
              ]),
              ...metricGrid(metrics),
            ]),
            Row(children: [
              const Expanded(child: SectionTitle('Connected devices')),
              if (clients != null) Pill(devicesText(clients.length), tone: PillTone.off),
            ]),
            SfList(children: [
              if (clients == null || clients.isEmpty)
                SfListRow(title: clients == null ? 'Connected devices unavailable' : 'No devices connected.')
              else
                for (final mac in (clients.toList()..sort()))
                  Builder(builder: (context) {
                    final device = devices?.devices.firstWhereOrNull((d) => d.mac == mac);
                    return SfListRow(
                      title: device?.name ?? mac,
                      subtitle: device?.ip ?? '',
                      icon: SfIcons.devices,
                      hue: hue,
                      onTap: device == null ? null : () => onDevice(mac),
                      trailing: const Pill('Online'),
                    );
                  }),
            ]),
            if (network.key.section != null)
              WifiAccessCard(
                access: WifiAccess(
                    section: network.key.section!,
                    networkName: network.name,
                    mode: WifiAccessMode.parse(network.macfilter),
                    list: WifiAccessChanges.normalise(network.maclist)),
                devices: devices,
                changes: changes,
                phoneMac: phoneMac,
                phoneOnThisNetwork: phoneMac != null && (clients?.contains(phoneMac) ?? false),
              ),
            const SectionTitle('Network settings'),
            SfList(children: [
              if (settings?.form != null && changes != null)
                FoldForm(
                  form: FeatureForm('Network name', settings!.form!.fields, settings.form!.submitLabel, settings.form!.build),
                  submit: (r) => submitPlan(r, changes),
                )
              else
                SfListRow(title: 'Network name', subtitle: network.name, icon: SfIcons.pencil, hue: hue),
              if (changes != null)
                for (final f in settings?.moreForms ?? const <FeatureForm>[]) FoldForm(form: f, submit: (r) => submitPlan(r, changes)),
              if (enabled != null)
                SfListRow(
                  title: 'Network enabled',
                  icon: SfIcons.wifi,
                  hue: hue,
                  trailing: Switch(
                    value: enabled,
                    onChanged: (changes != null && section != null)
                        ? (on) => submitPlan(FeatureChanges.wifiEnabled(section, network.name, on), changes)
                        : null,
                  ),
                ),
            ]),
          ]);
        },
      );
}

ViewPill _serviceStatus(RouterService s) => switch (s.running) {
      true => const ViewPill('Running', PillTone.ok),
      false => ViewPill('Stopped', s.enabled ? PillTone.warn : PillTone.off),
      null => const ViewPill('Status unavailable', PillTone.off),
    };

/// Router services: status, and start / stop / restart behind the usual confirmation.
class ServicesScreen extends StatelessWidget {
  const ServicesScreen({super.key, required this.holder, required this.changes, required this.onSignInAgain});
  final LoadHolder<FeatureView> holder;
  final ChangeController changes;
  final VoidCallback onSignInAgain;

  @override
  Widget build(BuildContext context) => LoadStateView<FeatureView>(
        holder: holder,
        onSignInAgain: onSignInAgain,
        content: (context, view, demo) => PageScroll(spacing: 12, children: [
          const PageHeading('Services', subtitle: 'View and control router services.'),
          if (view.services.isEmpty)
            const Note('The router reported no services.')
          else
            SfList(children: [
              for (final s in view.services)
                SfListRow(
                  title: s.name,
                  subtitle: s.enabled ? 'Starts at boot' : 'Does not start at boot',
                  icon: SfIcons.port,
                  hue: SfHue.iris,
                  onTap: () => _serviceDialog(context, s),
                  trailing: Pill(_serviceStatus(s).text, tone: _serviceStatus(s).tone),
                ),
            ]),
          if (!demo) for (final f in view.forms) FoldForm(form: f, submit: (r) => submitPlan(r, changes)),
        ]),
      );

  void _serviceDialog(BuildContext context, RouterService s) {
    final mayStop = Phase4.isAllowedServiceAction(s.name, 'stop');
    final mayStart = Phase4.isAllowedServiceAction(s.name, 'start');
    void act(String action) {
      Navigator.pop(context);
      submitPlan(Phase4.serviceAction(s.name, action), changes);
    }

    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Row(children: [
          Expanded(child: Text(s.name)),
          IconButton(onPressed: () => Navigator.pop(context), icon: SfIcon(SfIcons.close, size: 20), tooltip: 'Close'),
        ]),
        content: Gap(spacing: 8, crossAxisAlignment: CrossAxisAlignment.start, [
          Pill(_serviceStatus(s).text, tone: _serviceStatus(s).tone),
          if (s.running == true && !mayStop) const Text('This service is required by the app or the network.'),
        ]),
        actions: [
          Row(children: [
            if (s.running == true) ...[
              Expanded(child: GhostButton('Stop', onPressed: () => act('stop'), enabled: mayStop)),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: s.running == false
                  ? PrimaryButton('Start', onPressed: () => act('start'), enabled: mayStart)
                  : PrimaryButton('Restart', onPressed: () => act('restart'), enabled: mayStart),
            ),
          ]),
        ],
      ),
    );
  }
}
