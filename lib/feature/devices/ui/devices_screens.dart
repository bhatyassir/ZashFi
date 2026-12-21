import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide FormField;

import '../../../ui/common/common.dart';
import '../../../ui/components/sf_components.dart';
import '../../../ui/icons/sf_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../home/home_parsers.dart';
import '../../router/bandwidth_meter.dart';
import '../../router/feature_changes.dart';
import '../../router/feature_models.dart';
import '../../router/phase3.dart';
import '../../router/router_changes.dart';
import '../../router/ui/traffic_widgets.dart';
import '../device_changes.dart';
import '../device_kind.dart';
import '../devices.dart';
import '../internet_timer.dart';
import '../makers.dart';
import '../family_profiles.dart';

/// Pill text and tone for a device (Online / Paused / Offline).
(String, PillTone) devicePill(Device d) => d.blocked
    ? ('Paused', PillTone.bad)
    : d.online
        ? ('Online', PillTone.ok)
        : ('Offline', PillTone.off);

enum DeviceSort {
  traffic('Traffic'),
  name('Name'),
  ip('IP address');

  const DeviceSort(this.label);
  final String label;
}

extension ConnectionWifi on Connection {
  bool get isWifi => this == Connection.wifi || this == Connection.wifi24 || this == Connection.wifi5 || this == Connection.wifi6;

  /// Reaches the router through a cable port: its own cable, or another router or switch.
  bool get isCable => this == Connection.wired || this == Connection.viaAccessPoint || this == Connection.cableOrAccessPoint;
}

/// Devices matching the search text and the kind chip ('All devices', 'Online', 'Wi-Fi', 'Wired' or a network key).
List<Device> filterDevices(List<Device> base, String filter, String kind) {
  final q = filter.trim().toLowerCase();
  return base.where((device) {
    final kindOk = switch (kind) {
      'Online' => device.online,
      'Wi-Fi' => device.connection.isWifi,
      'Wired' => device.connection.isCable,
      'All devices' => true,
      _ => device.network?.key == kind || base.every((it) => it.network?.key != kind),
    };
    return kindOk &&
        [device.name, device.ip, device.mac, device.connection.label, device.network?.label ?? '']
            .any((it) => it.toLowerCase().contains(q));
  }).toList();
}

/// The device list. The router shell owns selection and search state.
class DevicesScreen extends StatelessWidget {
  const DevicesScreen({
    super.key,
    required this.holder,
    required this.onSignInAgain,
    required this.onOpenDevice,
    required this.filter,
    required this.onFilterChange,
    required this.kind,
    required this.onKindChange,
    required this.sort,
    required this.onSortChange,
    required this.collapsedNetworks,
    required this.onToggleNetwork,
    required this.liveTraffic,
    this.scrollController,
    this.onTreeView,
  });
  final LoadHolder<DeviceList> holder;
  final VoidCallback onSignInAgain;

  /// Switches back to the live tree, when the shell offers it.
  final VoidCallback? onTreeView;
  final ValueChanged<Device> onOpenDevice;
  final String filter, kind;
  final ValueChanged<String> onFilterChange, onKindChange, onToggleNetwork;
  final DeviceSort sort;
  final ValueChanged<DeviceSort> onSortChange;
  final Set<String> collapsedNetworks;
  final FeatureView? liveTraffic;
  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context) => LoadStateView<DeviceList>(
        holder: holder,
        onSignInAgain: onSignInAgain,
        content: (context, list, _) => _content(context, list),
      );

  Widget _content(BuildContext context, DeviceList list) {
    final c = SfTheme.of(context);
    final base = list.devices;
    final matching = filterDevices(base, filter, kind);
    final shown = switch (sort) {
      DeviceSort.traffic => stableSorted(matching, (a, b) {
          final r = (matchDeviceRate(b, base, liveTraffic) ?? -1.0).compareTo(matchDeviceRate(a, base, liveTraffic) ?? -1.0);
          return r != 0 ? r : a.name.toLowerCase().compareTo(b.name.toLowerCase());
        }),
      DeviceSort.name => stableSorted(matching, (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())),
      DeviceSort.ip => stableSorted(matching, (a, b) => addressSortKey(a.ip).compareTo(addressSortKey(b.ip))),
    };
    final groups = <DeviceNetwork?, List<Device>>{};
    for (final d in shown) {
      groups.putIfAbsent(d.network, () => []).add(d);
    }
    final networks = <String, DeviceNetwork>{};
    for (final n in base.map((d) => d.network).whereType<DeviceNetwork>()) {
      networks.putIfAbsent(n.key, () => n);
    }
    final picture = liveTraffic?.bandwidth;
    final combined = liveTraffic?.combinedTraffic;
    return PageScroll(controller: scrollController, spacing: 10, children: [
      PageHeading('Devices',
          subtitle: 'Connected devices, networks and live traffic.',
          actions: [if (onTreeView != null) TextButton(onPressed: onTreeView, child: const Text('Tree view'))]),
      Wrap(spacing: 7, runSpacing: 5, children: [
        Pill('${list.online} online'),
        if (picture != null) ...[
          Pill('↓ ${RealtimeStats.rateText(picture.totalDownBytesPerSec)}', tone: PillTone.off),
          Pill('↑ ${RealtimeStats.rateText(picture.totalUpBytesPerSec)}', tone: PillTone.off),
        ] else if (combined != null)
          Pill('Combined ${RealtimeStats.rateText(combined.values.fold(0.0, (a, b) => a + b))}', tone: PillTone.off)
        else
          const Pill('Traffic data unavailable', tone: PillTone.off),
      ]),
      if (list.devices.isNotEmpty) ...[
        Row(children: [
          Expanded(child: DeviceFilterField(value: filter, onChanged: onFilterChange)),
          const SizedBox(width: 6),
          PopupMenuButton<DeviceSort>(
            onSelected: onSortChange,
            itemBuilder: (_) => [for (final o in DeviceSort.values) PopupMenuItem(value: o, child: Text(o.label))],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
              child: Text('${sort.label} ▾', style: TextStyle(color: c.accent, fontWeight: FontWeight.w600)),
            ),
          ),
        ]),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [
            for (final (id, label) in [
              ('All devices', 'All (${base.length})'),
              ('Online', 'Online'),
              for (final n in networks.values) (n.key, n.label),
              ('Wi-Fi', 'Wi-Fi'),
              ('Wired', 'Wired'),
            ])
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: FilterChip(selected: kind == id, onSelected: (_) => onKindChange(id), label: Text(label)),
              ),
          ]),
        ),
      ],
      if (shown.isEmpty) Note(list.devices.isEmpty ? 'No devices found.' : 'No device matches "$filter".'),
      for (final MapEntry(key: network, value: devices) in groups.entries)
        Builder(builder: (context) {
          final key = network?.key ?? 'unknown';
          final collapsed = filter.trim().isEmpty && collapsedNetworks.contains(key);
          final header = [network?.label, network?.subnet].whereType<String>().where((s) => s.isNotEmpty).join(' · ');
          return Gap(spacing: 4, [
            SfListRow(
              title: header.isEmpty ? 'Network not reported' : header,
              onTap: () => onToggleNetwork(key),
              trailing: Text('${devices.length} ${collapsed ? '▸' : '▾'}', style: SfText.mono.copyWith(color: c.muted)),
            ),
            if (!collapsed)
              SfList(children: [
                for (final d in devices)
                  SfListRow(
                    title: d.name,
                    subtitle: [if (d.ip != d.name) d.ip, d.connection.label].where((s) => s.trim().isNotEmpty).join(' · '),
                    icon: DeviceKind.guess(d.name, null).icon,
                    hue: d.connection.isCable ? SfHue.violet : SfHue.blue,
                    onTap: () => onOpenDevice(d),
                    trailing: DeviceRateText(device: d, devices: base, view: liveTraffic),
                  ),
              ]),
          ]);
        }),
      if (!list.wifiKnown)
        const Note('The router did not say which devices are on Wi-Fi, so the connection type shows as unknown.'),
    ]);
  }
}

class DeviceFilterField extends StatefulWidget {
  const DeviceFilterField({super.key, required this.value, required this.onChanged});
  final String value;
  final ValueChanged<String> onChanged;
  @override
  State<DeviceFilterField> createState() => _DeviceFilterFieldState();
}

class _DeviceFilterFieldState extends State<DeviceFilterField> {
  late final _c = TextEditingController(text: widget.value);
  @override
  void didUpdateWidget(DeviceFilterField old) {
    super.didUpdateWidget(old);
    if (widget.value != _c.text) _c.text = widget.value;
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SfField(controller: _c, label: 'Name, IP or MAC', onChanged: widget.onChanged);
}

class DeviceRateText extends StatelessWidget {
  const DeviceRateText({super.key, required this.device, required this.devices, required this.view});
  final Device device;
  final List<Device> devices;
  final FeatureView? view;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final split = device.splitTraffic(devices, view);
    final combined = device.combinedRate(devices, view);
    final children = !device.online
        ? [Text('Offline', style: SfText.sub.copyWith(color: c.muted))]
        : split != null
            ? [
                Text('↓ ${RealtimeStats.rateText(split.downBytesPerSec)}', style: SfText.mono.copyWith(color: c.accent)),
                Text('↑ ${RealtimeStats.rateText(split.upBytesPerSec)}', style: SfText.mono.copyWith(color: c.muted)),
              ]
            : combined != null
                ? [
                    Text(RealtimeStats.rateText(combined), style: SfText.mono.copyWith(color: c.accent)),
                    Text('Combined', style: SfText.sub.copyWith(color: c.muted)),
                  ]
                : [Text('No reading', style: SfText.sub.copyWith(color: c.muted))];
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: children);
  }
}

/// A one-field edit dialog. [onSave] returns the reason the value is not valid, or null.
Future<void> showEditDialog(
  BuildContext context, {
  required String title,
  required String label,
  required String initial,
  required String? Function(String) onSave,
  String? Function()? onRemove,
  String removeLabel = 'Remove the fixed address',
  String saveLabel = 'Save',
  int? maxLength,
}) =>
    showDialog<void>(
      context: context,
      builder: (context) => _EditDialog(
          title: title,
          label: label,
          initial: initial,
          onSave: onSave,
          onRemove: onRemove,
          removeLabel: removeLabel,
          saveLabel: saveLabel,
          maxLength: maxLength),
    );

class _EditDialog extends StatefulWidget {
  const _EditDialog({
    required this.title,
    required this.label,
    required this.initial,
    required this.onSave,
    required this.onRemove,
    required this.removeLabel,
    required this.saveLabel,
    required this.maxLength,
  });
  final String title, label, initial, removeLabel, saveLabel;
  final String? Function(String) onSave;
  final String? Function()? onRemove;
  final int? maxLength;
  @override
  State<_EditDialog> createState() => _EditDialogState();
}

class _EditDialogState extends State<_EditDialog> {
  late final _c = TextEditingController(text: widget.initial);
  String? _error;
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _finish(String? error) {
    if (error == null) {
      Navigator.of(context).pop();
    } else {
      setState(() => _error = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return AlertDialog(
      title: Text(widget.title),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TextField(
          controller: _c,
          autofocus: true,
          maxLength: widget.maxLength,
          decoration: InputDecoration(labelText: widget.label, border: const OutlineInputBorder()),
          onChanged: (_) => setState(() {}),
        ),
        if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: SfText.sub.copyWith(color: c.bad))),
        if (widget.onRemove != null)
          Align(
              alignment: Alignment.centerLeft,
              child: TextButton(onPressed: () => _finish(widget.onRemove!()), child: Text(widget.removeLabel))),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        TextButton(onPressed: () => _finish(widget.onSave(_c.text)), child: Text(widget.saveLabel)),
      ],
    );
  }
}

/// A form in a dialog; closes when the plan was handed over.
Future<void> showFormDialog(BuildContext context, FeatureForm form, ChangeController changes, {String? caption}) =>
    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final c = SfTheme.of(dialogContext);
        return AlertDialog(
          title: Text(form.title),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 460),
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (caption != null) Padding(padding: const EdgeInsets.only(bottom: 6), child: Text(caption, style: TextStyle(color: c.muted))),
                FoldForm(
                  form: form,
                  showHeader: false,
                  submit: (plan) {
                    if (plan is PlanInvalid) return plan.message;
                    // Close the editor before ChangeHost pushes the confirmation dialog.
                    Navigator.of(dialogContext).pop();
                    return changes.requestResult(plan);
                  },
                ),
              ]),
            ),
          ),
          actions: [TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const Text('Cancel'))],
        );
      },
    );

/// Connection details and device controls, shared by the device page.
class DeviceDetailsAndActions extends StatefulWidget {
  const DeviceDetailsAndActions({
    super.key,
    required this.device,
    required this.routerPageAction,
    required this.onRequest,
    required this.routerIp,
    required this.networkName,
    required this.onNetwork,
    required this.onParental,
  });
  final Device device;
  final Widget routerPageAction;

  /// Shows the plan for confirmation; returns an error message when the input is not valid.
  final String? Function(PlanResult)? onRequest;
  final String routerIp;
  final String? networkName;
  final VoidCallback? onNetwork;
  final VoidCallback onParental;
  @override
  State<DeviceDetailsAndActions> createState() => _DeviceDetailsAndActionsState();
}

class _DeviceDetailsAndActionsState extends State<DeviceDetailsAndActions> {
  String? _error;

  @override
  void didUpdateWidget(DeviceDetailsAndActions old) {
    super.didUpdateWidget(old);
    if (old.device.mac != widget.device.mac) _error = null;
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final d = widget.device;
    final request = widget.onRequest;
    return Gap(spacing: 14, [
      const SectionTitle('Connection'),
      SfList(children: [
        SfListRow(
            title: 'Network',
            subtitle: widget.networkName ?? d.connection.label,
            icon: d.connection.isWifi ? SfIcons.wifi : SfIcons.port,
            hue: SfHue.blue,
            onTap: widget.onNetwork),
        SfListRow(
            title: 'IP address',
            icon: SfIcons.globe,
            hue: SfHue.blue,
            trailing: Text(d.ip.trim().isEmpty ? 'Unavailable' : d.ip, style: SfText.mono.copyWith(color: c.muted))),
        SfListRow(
            title: 'MAC address',
            icon: SfIcons.devices,
            hue: SfHue.violet,
            trailing: Text(d.mac, style: SfText.mono.copyWith(color: c.muted))),
        if (d.fixedIp != null) SfListRow(title: 'Fixed address', subtitle: d.fixedIp, icon: SfIcons.pin, hue: SfHue.violet),
      ]),
      const SectionTitle('Device controls'),
      SfList(children: [
        if (request != null)
          SfListRow(
              title: 'Rename device',
              icon: SfIcons.pencil,
              hue: SfHue.iris,
              onTap: () {
                setState(() => _error = null);
                showEditDialog(context,
                    title: 'Rename device', label: 'Name', initial: d.name, onSave: (v) => request(DeviceChanges.rename(d, v)));
              }),
        SfListRow(title: 'Parental controls', icon: SfIcons.shield, hue: SfHue.violet, onTap: widget.onParental),
        if (request != null) ...[
          SfListRow(
              title: 'Fix address',
              icon: SfIcons.pin,
              hue: SfHue.violet,
              onTap: () {
                setState(() => _error = null);
                showEditDialog(context,
                    title: 'Always use this IP address',
                    label: 'Fixed address',
                    initial: d.fixedIp ?? d.ip,
                    onSave: (v) => request(DeviceChanges.setFixedIp(d, v, widget.routerIp)),
                    onRemove: d.fixedIp == null ? null : () => request(DeviceChanges.removeFixedIp(d)));
              }),
          SfListRow(
              title: 'Wake device',
              icon: SfIcons.bolt,
              hue: SfHue.orange,
              onTap: () => setState(() => _error = request(DeviceChanges.wake(d)))),
        ],
      ]),
      if (_error != null) Text(_error!, style: SfText.sub.copyWith(color: c.bad)),
      widget.routerPageAction,
    ]);
  }
}

class DeviceDetailScreen extends StatelessWidget {
  const DeviceDetailScreen({
    super.key,
    required this.device,
    required this.devices,
    required this.traffic,
    required this.usage,
    required this.changes,
    required this.demo,
    required this.routerIp,
    required this.onParental,
    required this.routerPageAction,
    required this.networkName,
    required this.onNetwork,
    this.extra = const [],
    this.scrollController,
    this.embedded = false,
  });
  final Device device;

  /// Set when the page lives in the Devices tree's pull-up desk, which owns the scrolling.
  final ScrollController? scrollController;

  /// A short header (name, live speed, pause) that fits the desk's lowered strip.
  final bool embedded;

  /// More cards under the details, such as the speed limit.
  final List<Widget> extra;
  final DeviceList devices;
  final LoadHolder<FeatureView> traffic, usage;
  final ChangeController changes;
  final bool demo;
  final String routerIp;
  final VoidCallback onParental;
  final Widget routerPageAction;
  final String? networkName;
  final VoidCallback? onNetwork;

  @override
  Widget build(BuildContext context) {
    final (status, tone) = devicePill(device);
    final c = SfTheme.of(context);
    return PageScroll(controller: scrollController, children: [
      if (embedded) ...[
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(deviceLabel(device.name, device.ip, device.mac, Makers.cached),
                  style: SfText.big.copyWith(color: c.ink), maxLines: 1, overflow: TextOverflow.ellipsis),
              Text(
                  [
                    if (device.hasName) DeviceKind.guess(device.name, null).label,
                    status,
                    device.ip,
                    if (!device.hasName) device.mac,
                  ].where((s) => s.trim().isNotEmpty).join(' · '),
                  style: SfText.sub.copyWith(color: c.muted),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis),
              if (!device.hasName && !demo)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: TextButton(
                    style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
                    onPressed: () => showEditDialog(context,
                        title: 'Give it a name',
                        label: 'Name',
                        initial: '',
                        onSave: (v) => changes.requestResult(DeviceChanges.rename(device, v))),
                    child: const Text('Give it a name'),
                  ),
                ),
            ]),
          ),
          const SizedBox(width: 8),
          Watch<LoadState<FeatureView>>(
              traffic.state, (context, st) => DeviceRateText(device: device, devices: devices.devices, view: loadedValue(st))),
        ]),
        SizedBox(width: double.infinity, child: InternetAction(device: device, rules: devices.accessRules, changes: changes, wide: true)),
      ] else
      PageHeading(device.name,
          subtitle: [DeviceKind.guess(device.name, null).label, device.ip].where((s) => s.trim().isNotEmpty).join(' · '),
          status: status,
          tone: tone,
          actions: [InternetAction(device: device, rules: devices.accessRules, changes: changes)]),
      _TimerControls(device, devices, changes),
      _DeviceTraffic(device: device, devices: devices.devices, traffic: traffic, usage: usage, demo: demo),
      DeviceDetailsAndActions(
        device: device,
        routerPageAction: routerPageAction,
        onRequest: demo ? null : changes.requestResult,
        routerIp: routerIp,
        networkName: networkName,
        onNetwork: onNetwork,
        onParental: onParental,
      ),
      ...extra,
    ]);
  }
}

/// Pause or resume one device's internet.
class InternetAction extends StatefulWidget {
  const InternetAction({super.key, required this.device, required this.rules, required this.changes, this.wide = false});
  final Device device;

  /// Fills the width, as the big button on the desk.
  final bool wide;
  final List<AccessRule>? rules;
  final ChangeController changes;
  @override
  State<InternetAction> createState() => _InternetActionState();
}

class _InternetActionState extends State<InternetAction> {
  String? _error;
  @override
  void didUpdateWidget(InternetAction old) {
    super.didUpdateWidget(old);
    if (old.device.mac != widget.device.mac || !identical(old.rules, widget.rules)) _error = null;
  }

  @override
  Widget build(BuildContext context) {
    final rules = widget.rules;
    final d = widget.device;
    if (rules == null) return const Note('Internet controls are unavailable for this router login.');
    final manual = d.timer?.expired == true ||
        rules.any((it) => it.mac == d.mac && it.enabled && !it.scheduled && it.family == null);
    final family = rules.any((it) => it.mac == d.mac && it.enabled && !it.scheduled && it.family != null);
    if (family && !manual) return const Note('Paused by a family profile.');
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: widget.wide ? CrossAxisAlignment.stretch : CrossAxisAlignment.start, children: [
      FilledButton(
        style: FilledButton.styleFrom(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(widget.wide ? 14 : 9)),
            padding: widget.wide ? const EdgeInsets.symmetric(vertical: 14) : null),
        onPressed: () => setState(() => _error = widget.changes.requestResult(changeInternet(d, rules))),
        child: Text(manual ? 'Resume internet' : 'Pause internet'),
      ),
      if (_error != null) Text(_error!, style: SfText.sub.copyWith(color: SfTheme.of(context).bad)),
    ]);
  }
}

class _TimerControls extends StatelessWidget {
  const _TimerControls(this.device, this.list, this.changes);
  final Device device;
  final DeviceList list;
  final ChangeController changes;

  @override
  Widget build(BuildContext context) {
    final rules = list.accessRules;
    if (rules == null) return const SizedBox.shrink();
    final timer = device.timer;
    final running = timer != null && !timer.expired;
    final familyPaused = rules.any((r) => r.mac == device.mac && r.enabled && !r.scheduled && r.family != null);
    final canSet = !familyPaused && (device.network?.sourceZone ?? 'lan') == 'lan';
    if (!canSet && !running) return const SizedBox.shrink();
    if (list.zone == null) return const Note('Internet timers require a readable router time zone.');
    return Gap(spacing: 6, [
      if (running) Note('Internet pauses at ${phoneCutoff(timer.end)}.'),
      Wrap(spacing: 8, runSpacing: 6, children: [
        if (canSet)
          OutlinedButton(
            onPressed: () => showFormDialog(context, _form(rules), changes,
                caption: 'Choose 1 minute to 7 days. Time starts at review and includes time offline.'),
            child: Text(running ? 'Replace timer' : 'Allow internet for…'),
          ),
        if (running)
          TextButton(
            onPressed: () => changes.requestResult(cancelInternetTimer(device)),
            child: const Text('Cancel timer'),
          ),
      ]),
    ]);
  }

  FeatureForm _form(List<AccessRule> rules) => FeatureForm(
    'Allow internet for ${device.name}',
    const [FormField('hours', 'Hours', numeric: true), FormField('minutes', 'Minutes', numeric: true)],
    'Review',
    (values) {
      final hours = values['hours'] ?? '';
      final minutes = values['minutes'] ?? '';
      if (!RegExp(r'^[0-9]{0,3}$').hasMatch(hours) || !RegExp(r'^[0-9]{0,2}$').hasMatch(minutes)) {
        return const PlanInvalid('Enter whole hours and minutes.');
      }
      final mins = int.tryParse(minutes) ?? 0;
      if (mins > 59) return const PlanInvalid('Enter 0–59 minutes.');
      return allowInternetFor(device, rules, (int.tryParse(hours) ?? 0) * 60 + mins, list.zone);
    },
  );
}

class _DeviceTraffic extends StatefulWidget {
  const _DeviceTraffic({required this.device, required this.devices, required this.traffic, required this.usage, required this.demo});
  final Device device;
  final List<Device> devices;
  final LoadHolder<FeatureView> traffic, usage;
  final bool demo;
  @override
  State<_DeviceTraffic> createState() => _DeviceTrafficState();
}

class _DeviceTrafficState extends State<_DeviceTraffic> {
  /// Demo mode: a reading every second, the same pace as a real router.
  late List<TrafficSample> _demo = _demoSamples(widget.device);
  Timer? _demoTimer;

  /// Demo mode: the device's sample speed, so the chart agrees with the tree above it.
  (double, double)? _demoBase;

  @override
  void initState() {
    super.initState();
    _startDemo();
  }

  void _startDemo() {
    _demoTimer?.cancel();
    if (!widget.demo) return;
    _demoTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _demo = [..._demo.skip(_demo.length > 90 ? 1 : 0), _demoSample(widget.device, trafficClockNs(), _demoBase)]);
    });
  }

  @override
  void dispose() {
    _demoTimer?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(_DeviceTraffic old) {
    super.didUpdateWidget(old);
    if (old.device.mac != widget.device.mac || old.demo != widget.demo) {
      _demoBase = null;
      _demo = _demoSamples(widget.device);
      _startDemo();
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget body = Watch<LoadState<FeatureView>>(widget.usage.state,
        (context, usageState) => Watch<LoadState<FeatureView>>(widget.traffic.state, (context, trafficState) => _card(context, usageState, trafficState)));
    body = Poll.holder(widget.usage, child: body);
    if (!widget.demo) body = Poll.holder(widget.traffic, child: body);
    return body;
  }

  Widget _card(BuildContext context, LoadState<FeatureView> usageState, LoadState<FeatureView> trafficState) {
    final c = SfTheme.of(context);
    final device = widget.device, devices = widget.devices, demo = widget.demo;
    final usageView = loadedValue(usageState);
    final trafficView = loadedValue(trafficState);
    final picture = trafficView?.bandwidth;
    final current = device.splitTraffic(devices, trafficView);
    if (demo && _demoBase == null && current != null && current.downBytesPerSec > 0) {
      _demoBase = (current.downBytesPerSec, current.upBytesPerSec);
      _demo = _demoSamples(device, _demoBase);
    }
    final combined = device.combinedRate(devices, trafficView);
    final samples = demo ? _demo : (current == null ? const <TrafficSample>[] : picture?.timedHistory[current.id] ?? const []);
    final last = samples.isEmpty ? null : samples.last;
    final download = demo ? last?.downBytesPerSec : current?.downBytesPerSec;
    final upload = demo ? last?.upBytesPerSec : current?.upBytesPerSec;
    final total = usageView?.deviceTotals[device.mac];
    final String message;
    if (trafficState is Loading || trafficView?.summary == 'Measuring live traffic…') {
      message = 'Measuring live traffic…';
    } else if (picture != null || trafficView?.combinedTraffic != null) {
      message = 'No measured traffic for this device.';
    } else {
      message = 'Traffic data unavailable';
    }
    return SfCard(spacing: 12, children: [
      Row(children: [
        const Expanded(child: SectionTitle('Device traffic')),
        if (download != null && upload != null) const _LiveTag(),
      ]),
      if (download != null && upload != null) ...[
        Row(children: [
          Expanded(child: LiveTrafficReading('↓ Download', download, c.accent)),
          const SizedBox(width: 12),
          Expanded(child: LiveTrafficReading('↑ Upload', upload, c.warn)),
        ]),
        if (samples.length >= 2) ...[
          LiveTrafficChart(samples: samples),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text('60 sec ago', style: SfText.mono.copyWith(color: c.muted)),
            Text('Now', style: SfText.mono.copyWith(color: c.muted)),
          ]),
        ] else
          const Note('Collecting traffic history…'),
      ] else if (combined != null) ...[
        TrafficReading('Combined speed', RealtimeStats.rateText(combined), c.accent),
        Text('Separate download and upload readings are unavailable.', style: SfText.sub.copyWith(color: c.muted)),
      ] else
        Note(message),
      const SfDivider(),
      Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Total data used', style: Theme.of(context).textTheme.titleSmall?.copyWith(color: c.ink)),
            Text(
                total != null && demo
                    ? 'Since router start'
                    : total != null
                        ? 'Current accounting period'
                        : usageState is Loading
                            ? 'Reading usage…'
                            : 'Usage data unavailable',
                style: SfText.sub.copyWith(color: c.muted)),
          ]),
        ),
        if (total != null) Text(HomeParsers.formatBytes(total), style: Theme.of(context).textTheme.titleLarge?.copyWith(color: c.ink)),
      ]),
    ]);
  }
}

TrafficSample _demoSample(Device device, int timeNs, [(double, double)? base]) {
  final tail = device.mac.length >= 2 ? device.mac.substring(device.mac.length - 2) : '0';
  final (down0, up0) = base ?? ((int.tryParse(tail, radix: 16) ?? 0) * 2000.0, (int.tryParse(tail, radix: 16) ?? 0) * 480.0);
  final i = timeNs / 1e9;
  final wave = 1.0 + 0.24 * math.sin(i / 3.5) + 0.22 * math.sin(i / 9.0) + 0.12 * math.sin(i * 1.7);
  final on = device.online && !device.blocked;
  return TrafficSample(timeNs, on ? down0 * wave : 0.0, on ? up0 * (1.0 + 0.3 * math.sin(i / 5) + 0.15 * math.sin(i * 1.3)) : 0.0);
}

/// The last 75 seconds of made-up readings, one a second, ending now.
List<TrafficSample> _demoSamples(Device device, [(double, double)? base]) {
  final now = trafficClockNs();
  return [for (var k = 75; k >= 0; k--) _demoSample(device, now - k * 1000000000, base)];
}

/// "Live" with a softly pulsing dot, so it is clear the numbers are moving on their own.
class _LiveTag extends StatefulWidget {
  const _LiveTag();
  @override
  State<_LiveTag> createState() => _LiveTagState();
}

class _LiveTagState extends State<_LiveTag> with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..repeat(reverse: true);

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(color: c.accentSoft, borderRadius: BorderRadius.circular(20)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        FadeTransition(
          opacity: Tween(begin: 0.35, end: 1.0).animate(_pulse),
          child: Container(width: 7, height: 7, decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle)),
        ),
        const SizedBox(width: 6),
        Text('Live · every second', style: TextStyle(fontFamily: sfBodyFont, fontSize: 12, fontWeight: FontWeight.w600, color: c.accent)),
      ]),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Parental controls

class ParentalScreen extends StatelessWidget {
  const ParentalScreen({
    super.key,
    required this.holder,
    required this.selectedMac,
    required this.profileId,
    required this.drafts,
    required this.changes,
    required this.onSignInAgain,
    required this.onProfile,
    required this.onAssign,
    required this.onSelect,
    required this.onCreate,
    required this.onDiscard,
    this.scrollController,
  });
  final LoadHolder<DeviceList> holder;
  final String? selectedMac, profileId;
  final List<FamilyDraft> drafts;
  final ChangeController changes;
  final VoidCallback onSignInAgain;
  final ValueChanged<String> onProfile, onSelect, onDiscard;
  final ValueChanged<String?> onAssign;
  final ValueChanged<FamilyDraft> onCreate;
  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context) => LoadStateView<DeviceList>(
        holder: holder,
        onSignInAgain: onSignInAgain,
        content: (context, list, _) {
          final List<Widget> children;
          if (selectedMac == null) {
            children = [
              FamilyProfilesView(
                  list: list,
                  drafts: drafts,
                  profileId: profileId,
                  changes: changes,
                  onProfile: onProfile,
                  onAssign: onAssign,
                  onDevice: onSelect,
                  onCreate: onCreate,
                  onDiscard: onDiscard),
            ];
          } else {
            final device = list.devices.firstWhereOrNull((it) => it.mac == selectedMac);
            children = [
              device == null
                  ? const Note('This device is unavailable.')
                  : _DeviceRules(device: device, list: list, changes: changes),
            ];
          }
          return PageScroll(
              controller: selectedMac == null && profileId == null ? scrollController : null, children: children);
        },
      );
}

extension _FirstOrNull<T> on Iterable<T> {
  T? firstWhereOrNull(bool Function(T) test) {
    for (final v in this) {
      if (test(v)) return v;
    }
    return null;
  }
}

class _DeviceRules extends StatefulWidget {
  const _DeviceRules({required this.device, required this.list, required this.changes});
  final Device device;
  final DeviceList list;
  final ChangeController changes;
  @override
  State<_DeviceRules> createState() => _DeviceRulesState();
}

class _DeviceRulesState extends State<_DeviceRules> {
  String? _error;

  FeatureForm _form() {
    final device = widget.device;
    return FeatureForm(
      'Add a schedule',
      const [
        FormField('days', 'Days (blank for every day)', hint: 'Mon Tue Wed'),
        FormField('from', 'Pause at', initial: '21:00'),
        FormField('to', 'Resume at', initial: '07:00'),
      ],
      'Save schedule',
      (values) => FeatureChanges.parentalSchedule(
          device.mac, values['days'] ?? '', values['from'] ?? '', values['to'] ?? '', {device.mac: device.name}),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final device = widget.device;
    final rules = widget.list.accessRules;
    final (status, tone) = devicePill(device);
    final own = rules?.where((it) => it.mac == device.mac && it.scheduled && it.family == null).toList() ?? const [];
    return Gap(spacing: 14, [
      PageHeading(device.name, subtitle: 'Parental controls · ${device.connection.label}', status: status, tone: tone),
      Wrap(spacing: 8, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
        InternetAction(device: device, rules: rules, changes: widget.changes),
        if (rules != null)
          OutlinedButton(
              onPressed: () => showFormDialog(context, _form(), widget.changes, caption: device.name),
              child: const Text('Add a schedule')),
      ]),
      _TimerControls(device, widget.list, widget.changes),
      const SectionTitle('Schedules'),
      if (rules == null)
        const Note('Schedules are unavailable for this router login.')
      else ...[
        if (own.isEmpty) const SfList(children: [SfListRow(title: 'No schedules for this device.')]),
        for (final rule in own)
          SfCard(spacing: 8, children: [
            Text(rule.days.trim().isEmpty ? 'Every day' : rule.days,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(color: c.ink)),
            Text('${rule.from.trim().isEmpty ? 'Any time' : rule.from} – ${rule.until.trim().isEmpty ? 'Any time' : rule.until}',
                style: SfText.sub.copyWith(color: c.muted)),
            GhostButton(rule.enabled ? 'Disable schedule' : 'Enable schedule',
                onPressed: () => setState(() =>
                    _error = widget.changes.requestResult(FeatureChanges.parentalEnabled(rule.id, device.name, !rule.enabled)))),
            GhostButton('Remove schedule',
                onPressed: () =>
                    setState(() => _error = widget.changes.requestResult(FeatureChanges.removeParental(rule.id, device.name)))),
          ]),
        if (_error != null) Text(_error!, style: SfText.sub.copyWith(color: c.bad)),
      ],
    ]);
  }
}

String? _scheduleSummary(FamilyProfile profile) {
  final enabled = [
    for (final group in profile.schedules.values)
      if (group.any((it) => it.enabled)) group.firstWhere((it) => it.enabled),
  ];
  return switch (enabled.length) {
    0 => null,
    1 => '${enabled.single.from}–${enabled.single.until}',
    _ => '${enabled.length} schedules enabled',
  };
}

class FamilyProfilesView extends StatefulWidget {
  const FamilyProfilesView({
    super.key,
    required this.list,
    required this.drafts,
    required this.profileId,
    required this.changes,
    required this.onProfile,
    required this.onAssign,
    required this.onDevice,
    required this.onCreate,
    required this.onDiscard,
  });
  final DeviceList list;
  final List<FamilyDraft> drafts;
  final String? profileId;
  final ChangeController changes;
  final ValueChanged<String> onProfile, onDevice, onDiscard;
  final ValueChanged<String?> onAssign;
  final ValueChanged<FamilyDraft> onCreate;
  @override
  State<FamilyProfilesView> createState() => _FamilyProfilesViewState();
}

class _FamilyProfilesViewState extends State<FamilyProfilesView> {
  String? _error;

  @override
  void didUpdateWidget(FamilyProfilesView old) {
    super.didUpdateWidget(old);
    if (old.profileId != widget.profileId) _error = null;
  }

  void _request(PlanResult r) => setState(() => _error = widget.changes.requestResult(r));

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final access = widget.list.accessRules;
    final rules = access ?? const <AccessRule>[];
    final profiles = familyProfiles(rules, widget.drafts);
    final assigned = profiles.expand((p) => p.macs).toSet();
    final unassigned = widget.list.devices.where((d) => !assigned.contains(d.mac)).toList();
    final groupPause = FamilyChanges.overrideActive(rules);
    final children = <Widget>[];
    if (widget.profileId == null) {
      final active = profiles.where((p) => p.members.isNotEmpty).length;
      children.addAll([
        const PageHeading('Parental controls', subtitle: 'Manage family profiles, schedules and internet access.'),
        SfCard(spacing: 9, children: [
          Row(children: [
            HueTile(icon: SfIcons.users, hue: groupPause ? SfHue.orange : SfHue.iris),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Pause family internet', style: Theme.of(context).textTheme.titleSmall?.copyWith(color: c.ink)),
                const SizedBox(height: 3),
                Text(
                    access == null
                        ? 'Firewall rules unavailable'
                        : groupPause
                            ? 'Family pause is on'
                            : active == 0
                                ? 'Assign devices to a profile first'
                                : active == 1
                                    ? 'Applies to 1 profile'
                                    : 'Applies to $active profiles',
                    style: SfText.sub.copyWith(color: groupPause ? c.warn : c.muted)),
              ]),
            ),
            Switch(
                value: groupPause,
                onChanged: access != null && (assigned.isNotEmpty || groupPause)
                    ? (_) => _request(FamilyChanges.familyPause(profiles, rules))
                    : null),
          ]),
        ]),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          const SectionTitle('Family profiles'),
          Pill('${profiles.length}', tone: PillTone.off),
        ]),
        if (profiles.isEmpty) const Note('Create a profile to share one pause or schedule across its devices.'),
        for (final profile in profiles) _profileCard(context, profile, access != null),
        GhostButton('Create new profile', onPressed: () => _create(context)),
        SfList(children: [
          SfListRow(
            title: 'Assign devices',
            subtitle: '${unassigned.length} unassigned',
            icon: SfIcons.devices,
            hue: SfHue.blue,
            onTap: access != null && profiles.isNotEmpty && unassigned.isNotEmpty
                ? () => widget.onAssign(profiles.length == 1 ? profiles.single.id : null)
                : null,
            trailing: SfIcon(SfIcons.chevronRight, color: c.muted),
          ),
        ]),
      ]);
    } else {
      final profile = profiles.firstWhereOrNull((p) => p.id == widget.profileId);
      if (profile == null) {
        children.add(Note(access == null ? 'Profile rules are unavailable for this router login.' : 'This profile has been removed.'));
      } else {
        children.addAll(_detail(context, profile, access != null, unassigned.isNotEmpty));
      }
    }
    if (_error != null) children.add(Text(_error!, style: SfText.sub.copyWith(color: c.bad)));
    return Gap(spacing: 14, children);
  }

  Widget _profileCard(BuildContext context, FamilyProfile profile, bool accessKnown) {
    final pausedByFamily = profile.rules.any((it) => it.family?.kind == 'override' && it.enabled);
    final status = !accessKnown
        ? 'Status unavailable'
        : pausedByFamily
            ? 'Family pause'
            : profile.paused
                ? 'Paused'
                : profile.members.isEmpty
                    ? 'No devices assigned'
                    : _scheduleSummary(profile) ?? 'No active schedules';
    final tone = pausedByFamily || profile.paused ? PillTone.warn : PillTone.off;
    return SfCard(spacing: 8, children: [
      SfListRow(
        title: profile.label,
        subtitle: profile.macs.length == 1 ? '1 device' : '${profile.macs.length} devices',
        icon: SfIcons.users,
        hue: SfHue.violet,
        onTap: () => widget.onProfile(profile.id),
        trailing: SfIcon(SfIcons.chevronRight, color: SfTheme.of(context).muted),
      ),
      Wrap(spacing: 8, runSpacing: 3, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Pill(status, tone: tone),
        if (accessKnown && profile.members.isNotEmpty)
          TextButton(
              onPressed: () => _request(FamilyChanges.profilePause(profile)),
              child: Text(profile.paused ? 'Resume profile' : 'Pause profile')),
      ]),
    ]);
  }

  void _create(BuildContext context) => showEditDialog(context,
      title: 'Create family profile',
      label: 'Profile name',
      initial: '',
      maxLength: 40,
      saveLabel: 'Create', onSave: (name) {
        final draft = newFamilyDraft(name);
        if (draft == null) return 'Enter a profile name.';
        widget.onCreate(draft);
        return null;
      });

  List<Widget> _detail(BuildContext context, FamilyProfile profile, bool canChange, bool hasUnassigned) {
    final c = SfTheme.of(context);
    final list = widget.list;
    final pausedByFamily = profile.rules.any((it) => it.family?.kind == 'override' && it.enabled);
    final form = FeatureForm(
      'Add schedule',
      const [
        FormField('days', 'Days (blank for every day)', hint: 'Mon Tue Wed'),
        FormField('from', 'Pause at', initial: '21:00'),
        FormField('until', 'Resume at', initial: '07:00'),
      ],
      'Review schedule',
      (values) => FamilyChanges.addSchedule(profile, values['days'] ?? '', values['from'] ?? '', values['until'] ?? ''),
    );
    return [
      PageHeading(profile.label,
          subtitle: 'Family profile · ${devicesText(profile.macs.length)}',
          status: pausedByFamily ? 'Family pause' : (profile.paused ? 'Paused' : null),
          tone: PillTone.warn),
      if (canChange && profile.members.isNotEmpty)
        Wrap(spacing: 8, children: [
          OutlinedButton(
              onPressed: () => _request(FamilyChanges.profilePause(profile)),
              child: Text(profile.paused ? 'Resume profile' : 'Pause profile')),
          OutlinedButton(onPressed: () => showFormDialog(context, form, widget.changes), child: const Text('Add schedule')),
        ]),
      const SectionTitle('Devices'),
      SfList(children: [
        if (profile.members.isEmpty) const SfListRow(title: 'No devices assigned'),
        for (final rule in profile.members)
          (() {
            final device = list.devices.firstWhereOrNull((d) => d.mac == rule.mac);
            final label = device?.name ?? rule.mac;
            return SfListRow(
              title: label,
              subtitle: device?.network?.label,
              icon: SfIcons.devices,
              hue: SfHue.blue,
              onTap: device == null ? null : () => widget.onDevice(device.mac),
              trailing: canChange
                  ? TextButton(
                      onPressed: () => _request(FamilyChanges.removeMember(profile, rule.mac, label)), child: const Text('Remove'))
                  : null,
            );
          })(),
      ]),
      GhostButton('Assign devices', onPressed: () => widget.onAssign(profile.id), enabled: canChange && hasUnassigned),
      const SectionTitle('Schedules'),
      if (profile.schedules.isEmpty) const SfList(children: [SfListRow(title: 'No schedules for this profile')]),
      for (final MapEntry(key: key, value: rows) in profile.schedules.entries)
        SfCard(spacing: 4, children: [
          Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${rows.first.from}–${rows.first.until}', style: Theme.of(context).textTheme.titleSmall),
                Text(rows.first.days.trim().isEmpty ? 'Every day' : rows.first.days, style: SfText.sub.copyWith(color: c.muted)),
              ]),
            ),
            Switch(
                value: rows.any((it) => it.enabled),
                onChanged: canChange ? (v) => _request(FamilyChanges.schedule(profile, key, v)) : null),
          ]),
          if (canChange)
            Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                    onPressed: () => _request(FamilyChanges.schedule(profile, key, null)), child: const Text('Remove schedule'))),
        ]),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton(
          onPressed: canChange || profile.rules.isEmpty
              ? () => profile.rules.isEmpty ? widget.onDiscard(profile.id) : _request(FamilyChanges.deleteProfile(profile))
              : null,
          child: const Text('Remove profile'),
        ),
      ),
    ];
  }
}

/// Picks unassigned devices for a family profile.
class FamilyAssignmentScreen extends StatefulWidget {
  const FamilyAssignmentScreen({
    super.key,
    required this.holder,
    required this.drafts,
    required this.profileId,
    required this.changes,
    required this.onSignInAgain,
    required this.onAssigned,
  });
  final LoadHolder<DeviceList> holder;
  final List<FamilyDraft> drafts;
  final String? profileId;
  final ChangeController changes;
  final VoidCallback onSignInAgain, onAssigned;
  @override
  State<FamilyAssignmentScreen> createState() => _FamilyAssignmentScreenState();
}

class _FamilyAssignmentScreenState extends State<FamilyAssignmentScreen> {
  final _search = TextEditingController();
  late String? _chosenProfile = widget.profileId;
  Set<String> _picked = {};
  bool _submitting = false;
  String? _problem;

  @override
  void initState() {
    super.initState();
    widget.changes.state.addListener(_onChange);
  }

  @override
  void dispose() {
    widget.changes.state.removeListener(_onChange);
    _search.dispose();
    super.dispose();
  }

  void _onChange() {
    if (!_submitting) return;
    final s = widget.changes.state.value;
    if (s is ChangeDone || s is ChangeIdle) {
      setState(() => _submitting = false);
      if (s is ChangeDone && s.outcome is ChangeKept) widget.onAssigned();
    }
  }

  @override
  Widget build(BuildContext context) => LoadStateView<DeviceList>(
        holder: widget.holder,
        onSignInAgain: widget.onSignInAgain,
        content: (context, list, _) => _content(context, list),
      );

  Widget _content(BuildContext context, DeviceList list) {
    final c = SfTheme.of(context);
    final rules = list.accessRules;
    final profiles = familyProfiles(rules ?? const [], widget.drafts);
    final wanted = _chosenProfile ?? (profiles.length == 1 ? profiles.single.id : null);
    final profile = profiles.firstWhereOrNull((p) => p.id == wanted);
    final assigned = profiles.expand((p) => p.macs).toSet();
    final unassigned = list.devices.where((d) => !assigned.contains(d.mac)).toList();
    final chosen = unassigned.where((d) => _picked.contains(d.mac) && d.network?.sourceZone != null).toList();
    final query = _search.text.trim().toLowerCase();
    final shown = unassigned.where((d) => [d.name, d.ip, d.mac].any((s) => s.toLowerCase().contains(query))).toList();
    Widget listBody;
    if (rules == null) {
      listBody = const Note('Assignment is unavailable for this router login.');
    } else if (widget.profileId != null && profile == null) {
      listBody = const Note('This family profile is unavailable.');
    } else if (unassigned.isEmpty) {
      listBody = const Note('All devices are assigned.');
    } else if (shown.isEmpty) {
      listBody = const Note('No devices match your search.');
    } else {
      listBody = ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Column(children: [
          for (final (i, device) in shown.indexed) ...[
            if (i != 0) const SfDivider(),
            (() {
              final eligible = device.network?.sourceZone != null;
              final selected = eligible && _picked.contains(device.mac);
              final kind = DeviceKind.guess(device.name, null);
              void toggle() => setState(() {
                    _picked = selected ? ({..._picked}..remove(device.mac)) : {..._picked, device.mac};
                    _problem = null;
                  });
              return ColoredBox(
                color: selected ? c.accentSoft : c.surface,
                child: Semantics(
                  checked: selected,
                  child: SfListRow(
                    title: device.name,
                    subtitle: eligible
                        ? [if (device.ip.trim().isNotEmpty && device.ip != device.name) device.ip, device.network!.label].join(' · ')
                        : 'Firewall zone unavailable',
                    icon: kind.icon,
                    hue: kind.hue,
                    onTap: eligible && !_submitting ? toggle : null,
                    trailing: Checkbox(value: selected, onChanged: eligible && !_submitting ? (_) => toggle() : null),
                  ),
                ),
              );
            })(),
          ],
        ]),
      );
    }
    return ColoredBox(
      color: c.bg,
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Gap(spacing: 8, [
            PageHeading('Assign devices',
                subtitle: widget.profileId != null || profiles.length == 1 ? profile?.label ?? '' : ''),
            if (widget.profileId == null && profiles.length > 1)
              Align(
                alignment: Alignment.centerLeft,
                child: PopupMenuButton<String>(
                  onSelected: (id) => setState(() {
                    _chosenProfile = id;
                    _problem = null;
                  }),
                  itemBuilder: (_) => [for (final o in profiles) PopupMenuItem(value: o.id, child: Text(o.label))],
                  child: IgnorePointer(
                    child: OutlinedButton(
                        onPressed: () {}, child: Text(profile == null ? 'Choose a profile ▾' : '${profile.label} ▾')),
                  ),
                ),
              ),
            SfField(controller: _search, label: 'Find a device', onChanged: (_) => setState(() {})),
          ]),
        ),
        Expanded(
            child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4), child: listBody)),
        const SfDivider(),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          child: Gap(spacing: 4, [
            if (_problem != null) Text(_problem!, style: SfText.sub.copyWith(color: c.bad)),
            PrimaryButton(
              chosen.isEmpty ? 'Review assignment' : 'Review assignment (${chosen.length})',
              enabled: rules != null && profile != null && chosen.isNotEmpty && !_submitting,
              onPressed: () {
                if (rules != null && profile != null && widget.changes.state.value is ChangeIdle) {
                  FocusScope.of(context).unfocus();
                  final problem = widget.changes.requestResult(FamilyChanges.assign(profile, chosen, rules));
                  setState(() {
                    _problem = problem;
                    _submitting = problem == null;
                  });
                }
              },
            ),
          ]),
        ),
      ]),
    );
  }
}

