import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide FormField;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/adguard/adguard_api.dart';
import '../../router/feature_models.dart' show CancelToken;
import '../../../ui/common/common.dart';
import '../../../ui/components/sf_components.dart';
import '../../../ui/icons/sf_icons.dart';
import '../../../ui/theme/theme.dart';
import '../adguard_models.dart';
import '../adguard_query_log.dart';
import '../adguard_repository.dart';
import '../manage/adguard_manage.dart';

enum _Mode { live, history }

String _two(int n) => n.toString().padLeft(2, '0');
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
String _clock(DateTime t) => '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';
String _dateClock(DateTime t) => '${_months[t.month - 1]} ${t.day}, ${_clock(t)}';

/// The DNS query log: live updates or retained history, per device, with export and rule changes.
class AdGuardQueryLogScreen extends StatefulWidget {
  const AdGuardQueryLogScreen({
    super.key,
    required this.repository,
    this.caller,
    this.demo = false,
    this.entry = AdGuardQueryEntry.live,
    required this.onBack,
  });
  final AdGuardRepository repository;
  final AdGuardCaller? caller;
  final bool demo;
  final AdGuardQueryEntry entry;
  final VoidCallback onBack;
  @override
  State<AdGuardQueryLogScreen> createState() => _AdGuardQueryLogScreenState();
}

class _AdGuardQueryLogScreenState extends State<AdGuardQueryLogScreen> with WidgetsBindingObserver {
  late AdGuardQueryLogReader reader;
  final _scroll = ScrollController();
  final _search = TextEditingController();
  Timer? _debounce;

  late _Mode mode;
  bool paused = false;
  late bool choosingDevice, pickerFromDashboard;
  AdGuardLogDevice? selectedDevice;
  late AgQueryFilter resultFilter;
  String historySearch = '';

  AdGuardQueryLogSettings settings = const AdGuardQueryLogSettings();
  bool settingsRead = false;
  LiveQueryLog live = const LiveQueryLog();
  List<AdGuardLogDevice> knownDevices = const [];
  bool deviceReadFailed = false, loadingDevices = true;
  bool exportOpen = false;
  bool applyingRule = false;
  String? actionMessage;

  List<String?> cursors = [null];
  QueryHistoryPage? history;
  String? historyError;
  bool historyLoading = true;

  bool _resumed = true;
  StreamSubscription<LiveQueryLog>? _liveSub;
  CancelToken? _historyToken;
  String _liveKey = '', _historyKey = '';

  bool get allowAddress => settings.anonymizeClientIp != true;
  bool get loggingDisabled => settings.enabled == false;
  AdGuardLogDevice? get device => (selectedDevice != null && selectedDevice!.isAddress && !allowAddress) ? null : selectedDevice;
  QueryLogFilter get historyFilter => QueryLogFilter(device, historySearch, resultFilter);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _reset();
    _readSettings();
    _sync();
  }

  void _reset() {
    reader = AdGuardQueryLogReader(widget.repository);
    mode = widget.entry == AdGuardQueryEntry.blockedHistory ? _Mode.history : _Mode.live;
    choosingDevice = widget.entry == AdGuardQueryEntry.devices;
    pickerFromDashboard = choosingDevice;
    resultFilter = widget.entry == AdGuardQueryEntry.blockedHistory ? AgQueryFilter.blocked : AgQueryFilter.all;
  }

  @override
  void didUpdateWidget(AdGuardQueryLogScreen old) {
    super.didUpdateWidget(old);
    if (old.repository != widget.repository || old.entry != widget.entry) {
      _stopLive();
      _historyToken?.cancel();
      _liveKey = _historyKey = '';
      _reset();
      live = const LiveQueryLog();
      cursors = [null];
      history = null;
      _readSettings();
      _sync();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (resumed == _resumed) return;
    _resumed = resumed;
    if (resumed) {
      _liveKey = _historyKey = '';
      _readSettings();
    }
    _sync();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopLive();
    _historyToken?.cancel();
    _debounce?.cancel();
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _readSettings() async {
    try {
      final updated = await widget.repository.loadQueryLogSettings();
      if (!mounted) return;
      setState(() {
        if (updated.anonymizeClientIp == true && settings.anonymizeClientIp != true) {
          live = const LiveQueryLog();
          knownDevices = knownDevices.where((d) => !d.isAddress).toList();
          if (selectedDevice?.isAddress == true) selectedDevice = null;
        }
        settings = updated;
      });
    } catch (_) {}
    if (mounted) setState(() => settingsRead = true);
    _sync();
  }

  void _stopLive() {
    _liveSub?.cancel();
    _liveSub = null;
  }

  /// Starts or stops the live stream, the history read and the device list read to match the screen.
  void _sync() {
    if (!mounted) return;
    final wantLive = _resumed && mode == _Mode.live && !paused && !choosingDevice && !loggingDisabled && !exportOpen;
    final liveKey = wantLive ? 'on:$allowAddress:$_refresh' : '';
    if (liveKey != _liveKey) {
      _liveKey = liveKey;
      _stopLive();
      if (wantLive) {
        live = LiveQueryLog(items: live.items, status: LiveLogStatus.connecting, hasGap: live.hasGap);
        _liveSub = reader.live(live).listen((incoming) {
          if (!mounted) return;
          final atTop = !_scroll.hasClients || _scroll.offset <= 0;
          final changed = (live.items.isEmpty ? null : live.items.first.key) != (incoming.items.isEmpty ? null : incoming.items.first.key);
          setState(() => live = incoming);
          if (atTop && changed && _scroll.hasClients) _scroll.jumpTo(0);
        });
      }
    }
    final wantHistory = _resumed && mode == _Mode.history && !choosingDevice && !exportOpen;
    final f = historyFilter;
    final historyKey = wantHistory
        ? '${f.device?.identifier}|${f.search}|${f.result}|${cursors.last}|$allowAddress|$_refresh'
        : '';
    if (historyKey != _historyKey) {
      _historyKey = historyKey;
      _historyToken?.cancel();
      if (wantHistory) {
        final token = CancelToken();
        _historyToken = token;
        historyLoading = true;
        historyError = null;
        history = null;
        reader.history(f, cursors.last).then((page) {
          if (!token.isCancelled && mounted) setState(() => history = page);
        }, onError: (Object e) {
          if (!token.isCancelled && mounted) setState(() => historyError = queryLogMessage(e));
        }).whenComplete(() {
          if (!token.isCancelled && mounted) setState(() => historyLoading = false);
        });
      }
    }
  }

  int _refresh = 0;

  void _update(VoidCallback change) {
    setState(change);
    _sync();
  }

  Future<void> _loadDevices() async {
    setState(() {
      deviceReadFailed = false;
      loadingDevices = true;
    });
    try {
      final list = await widget.repository.loadQueryLogClients();
      if (mounted) setState(() => knownDevices = list);
    } catch (_) {
      if (mounted) setState(() => deviceReadFailed = true);
    }
    if (mounted) setState(() => loadingDevices = false);
  }

  void _openPicker() {
    _update(() => choosingDevice = true);
    _loadDevices();
  }

  void _closePicker() {
    if (pickerFromDashboard) {
      widget.onBack();
    } else {
      _update(() => choosingDevice = false);
    }
  }

  void _setFilterState(VoidCallback change) {
    _update(() {
      change();
      cursors = [null];
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _onRuleChange(AdGuardQueryLogItem item) {
    final domain = AgChanges.domainOrNull(item.questionName);
    if (domain == null) return;
    final action = item.isBlocked ? AgChanges.allowDomain(domain) : AgChanges.blockDomain(domain);
    _confirmRule(action);
  }

  Future<void> _confirmRule(AgAction action) async {
    final service = widget.caller;
    if (service == null || applyingRule) return;
    final ok = await confirmDialog(context, title: action.title, message: action.message, confirm: action.label);
    if (!ok || !mounted) return;
    setState(() => applyingRule = true);
    try {
      final result = await action.perform(service);
      if (mounted) setState(() => actionMessage = result ?? 'Done.');
    } catch (_) {
      if (mounted) setState(() => actionMessage = "AdGuard Home couldn't apply this rule.");
    } finally {
      if (mounted) setState(() => applyingRule = false);
    }
  }

  Future<void> _export(QueryLogFilter filter) async {
    _update(() => exportOpen = true);
    await showDialog<void>(context: context, builder: (_) => QueryLogExportDialog(reader: reader, currentFilter: filter));
    if (mounted) _update(() => exportOpen = false);
  }

  void _inspect(AdGuardQueryLogItem item, void Function(AdGuardQueryLogItem)? onRuleChange) => showDialog<void>(
        context: context,
        builder: (dialogContext) => AdGuardQueryInspector(
          query: item,
          onRuleChange: onRuleChange == null
              ? null
              : (q) {
                  Navigator.of(dialogContext).pop();
                  onRuleChange(q);
                },
        ),
      );

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    if (choosingDevice) {
      final seen = [...live.items, ...?history?.items].map((it) => it.logDevice(allowAddress: allowAddress)).whereType<AdGuardLogDevice>();
      final directory = knownDevices.where((d) => !d.isAddress || settings.anonymizeClientIp == false);
      final unique = <String, AdGuardLogDevice>{};
      for (final d in [...seen.where((d) => d.name != null), ...directory, ...seen]) {
        if (allowAddress || !d.isAddress) unique.putIfAbsent(d.identifier, () => d);
      }
      final devices = stableSorted(unique.values, (a, b) {
        final n = (a.name == null ? 1 : 0).compareTo(b.name == null ? 1 : 0);
        if (n != 0) return n;
        final l = a.label.toLowerCase().compareTo(b.label.toLowerCase());
        return l != 0 ? l : a.identifier.compareTo(b.identifier);
      });
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _closePicker();
        },
        child: _DevicePicker(
          devices: settingsRead ? devices : const [],
          selected: device,
          allowAddress: allowAddress,
          loading: !settingsRead || loadingDevices,
          allowManualEntry: settingsRead,
          loadFailed: deviceReadFailed,
          backLabel: pickerFromDashboard ? 'Back to AdGuard' : 'Back to query log',
          onBack: _closePicker,
          onChoose: (d) => _setFilterState(() {
            selectedDevice = d;
            pickerFromDashboard = false;
            choosingDevice = false;
          }),
        ),
      );
    }

    final onRuleChange = widget.caller == null || applyingRule ? null : _onRuleChange;
    final isLive = mode == _Mode.live;
    final currentFilter = QueryLogFilter(device, _search.text.trim(), resultFilter);
    final rows = isLive
        ? live.items.where((it) => currentFilter.matches(it) && resultFilter.matchesLive(it)).toList()
        : history?.items ?? const <AdGuardQueryLogItem>[];
    final header = <Widget>[
      Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        PageLink('Back to AdGuard', onTap: widget.onBack, back: true),
        TextButton(onPressed: () => _export(currentFilter), child: const Text('Export')),
      ]),
      PageHeading('DNS query log', status: widget.demo ? 'Demo' : null),
      Row(children: [
        for (final option in _Mode.values) ...[
          Pill(option == _Mode.live ? 'Live' : 'History',
              tone: mode == option ? PillTone.ok : PillTone.off, onTap: () => _setFilterState(() => mode = option)),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: OutlinedButton(
            onPressed: _openPicker,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Flexible(child: Text(device?.label ?? 'All devices', maxLines: 1, overflow: TextOverflow.ellipsis)),
              const Text(' ▾'),
            ]),
          ),
        ),
      ]),
      SfField(
        controller: _search,
        label: device == null ? 'Find a domain or device' : 'Find a domain',
        onChanged: (v) {
          setState(() {});
          _debounce?.cancel();
          _debounce = Timer(const Duration(milliseconds: 250), () {
            if (mounted) _setFilterState(() => historySearch = v.trim());
          });
        },
      ),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final result in AgQueryFilter.values)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Pill(result.label,
                  tone: result == resultFilter ? PillTone.ok : PillTone.off,
                  onTap: () => _setFilterState(() => resultFilter = result)),
            ),
        ]),
      ),
      if (actionMessage != null)
        Row(children: [
          Expanded(child: Text(actionMessage!, style: SfText.sub.copyWith(color: c.ink))),
          TextButton(onPressed: () => setState(() => actionMessage = null), child: const Text('Dismiss')),
        ]),
      if (isLive) ...[
        Row(children: [
          Expanded(
            child: Text(
                settings.enabled == false
                    ? 'Query logging is off in AdGuard Home.'
                    : paused
                        ? 'Live updates paused'
                        : switch (live.status) {
                            LiveLogStatus.connecting => 'Connecting…',
                            LiveLogStatus.retrying => 'Reconnecting · ${live.error ?? ''}',
                            LiveLogStatus.unavailable => live.error ?? '',
                            LiveLogStatus.live => 'Updating live',
                          },
                style: SfText.sub.copyWith(color: c.muted)),
          ),
          if (settings.enabled != false)
            live.status == LiveLogStatus.unavailable && !paused
                ? TextButton(onPressed: () => _update(() => _refresh++), child: const Text('Retry'))
                : TextButton(onPressed: () => _update(() => paused = !paused), child: Text(paused ? 'Resume' : 'Pause')),
        ]),
        if (live.hasGap) const Note('Some live queries may have been missed. Check History for retained records.'),
      ] else ...[
        Row(children: [
          Expanded(child: Text('Page ${cursors.length}', style: SfText.sub.copyWith(color: c.muted))),
          TextButton(
              onPressed: cursors.length > 1 ? () => _update(() => cursors = cursors.sublist(0, cursors.length - 1)) : null,
              child: const Text('Newer')),
          TextButton(
              onPressed: history?.olderThan != null && !historyLoading
                  ? () => _update(() => cursors = [...cursors, history!.olderThan])
                  : null,
              child: const Text('Older')),
        ]),
        if (historyLoading) const LinearProgressIndicator(),
        if (historyError != null)
          Row(children: [
            Expanded(child: Text(historyError!, style: SfText.sub.copyWith(color: c.bad))),
            TextButton(onPressed: () => _update(() => _refresh++), child: const Text('Retry')),
          ]),
      ],
    ];
    String? empty;
    if (rows.isEmpty) {
      if (isLive && settings.enabled == false) {
        empty = 'Open History to view queries AdGuard Home still retains.';
      } else if (isLive && live.status != LiveLogStatus.live) {
        empty = null;
      } else if (isLive && paused) {
        empty = 'Resume to see new queries.';
      } else if (isLive) {
        empty = 'Waiting for matching DNS queries.';
      } else if (historyLoading || historyError != null) {
        empty = null;
      } else if (history?.olderThan != null) {
        empty = 'No matching queries on this page. Tap Older to keep looking.';
      } else {
        empty = 'No matching queries in the retained log.';
      }
      if (isLive && paused && live.status != LiveLogStatus.live) empty = 'Resume to see new queries.';
    }
    return ColoredBox(
      color: c.bg,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: LayoutBuilder(builder: (context, box) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // On a short screen with large text the filters scroll, so the list keeps some room.
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: box.maxHeight * 0.6),
            child: SingleChildScrollView(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [...header.expand((w) => [w, const SizedBox(height: 6)])]),
            ),
          ),
          Expanded(
            child: rows.isEmpty
                ? (empty == null ? const SizedBox() : Center(child: Note(empty)))
                : ListView.separated(
                    controller: _scroll,
                    itemCount: rows.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (context, i) {
                      final item = rows[i];
                      final source = item.logDevice(allowAddress: allowAddress);
                      final t = item.timestamp?.toLocal();
                      return _QueryLogItemCard(
                        key: ValueKey(item.key),
                        item: item,
                        displayTime: t == null ? item.time : (isLive ? _clock(t) : _dateClock(t)),
                        onDevice: source == null || source.identifier == device?.identifier
                            ? null
                            : () => _setFilterState(() => selectedDevice = source),
                        onInspect: () => _inspect(item, onRuleChange),
                        onRuleChange: onRuleChange,
                      );
                    },
                  ),
          ),
        ])),
      ),
    );
  }
}

class _DevicePicker extends StatefulWidget {
  const _DevicePicker({
    required this.devices,
    required this.selected,
    required this.allowAddress,
    required this.loading,
    required this.allowManualEntry,
    required this.loadFailed,
    required this.backLabel,
    required this.onBack,
    required this.onChoose,
  });
  final List<AdGuardLogDevice> devices;
  final AdGuardLogDevice? selected;
  final bool allowAddress, loading, allowManualEntry, loadFailed;
  final String backLabel;
  final VoidCallback onBack;
  final ValueChanged<AdGuardLogDevice?> onChoose;
  @override
  State<_DevicePicker> createState() => _DevicePickerState();
}

class _DevicePickerState extends State<_DevicePicker> {
  final _search = TextEditingController();
  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final term = _search.text.trim();
    final lower = term.toLowerCase();
    final visible = widget.devices
        .where((d) => d.label.toLowerCase().contains(lower) || d.identifier.toLowerCase().contains(lower))
        .toList();
    AdGuardLogDevice? typed = widget.allowManualEntry ? AdGuardLogDevice.fromIdentifier(term) : null;
    if (typed != null &&
        (!(widget.allowAddress || !typed.isAddress) ||
            widget.devices.any((k) => k.identifier == typed!.identifier) ||
            visible.isNotEmpty)) {
      typed = null;
    }
    final selected = widget.selected;
    return ColoredBox(
      color: c.bg,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SizedBox(height: 6),
          PageLink(widget.backLabel, onTap: widget.onBack, back: true),
          const SizedBox(height: 8),
          const PageHeading('Choose a DNS device'),
          const SizedBox(height: 8),
          SfField(
              controller: _search,
              label: widget.allowAddress ? 'Find by name, IP or Client ID' : 'Find by name or Client ID',
              onChanged: (_) => setState(() {})),
          if (!widget.allowAddress) ...[const SizedBox(height: 8), const Note('IP anonymization is on. Choose a device with a Client ID.')],
          if (widget.loadFailed) ...[
            const SizedBox(height: 8),
            const Note("Couldn't load the device list. Recent DNS devices are still available."),
          ],
          if (widget.loading) ...[const SizedBox(height: 8), const LinearProgressIndicator()],
          const SizedBox(height: 8),
          Expanded(
            child: ListView(children: [
              Semantics(
                selected: selected == null,
                child: SfListRow(
                  title: 'All devices',
                  icon: SfIcons.globe,
                  hue: SfHue.green,
                  onTap: () => widget.onChoose(null),
                  trailing: selected == null ? const Pill('Selected') : null,
                ),
              ),
              for (final d in visible) ...[
                const SizedBox(height: 6),
                Semantics(
                  selected: selected?.identifier == d.identifier,
                  child: SfListRow(
                    title: d.label,
                    subtitle: d.name == null ? null : d.identifier,
                    icon: SfIcons.devices,
                    hue: SfHue.blue,
                    onTap: () => widget.onChoose(d),
                    trailing: selected?.identifier == d.identifier ? const Pill('Selected') : Text('›', style: TextStyle(color: c.muted)),
                  ),
                ),
              ],
              if (typed != null)
                SfListRow(
                    title: 'Use ${typed.identifier}',
                    subtitle: typed.isAddress ? 'IP address' : 'Client ID',
                    onTap: () => widget.onChoose(typed))
              else if (visible.isEmpty && !widget.loading)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Note(term.isEmpty
                      ? 'Recent devices will appear after AdGuard Home sees their queries.'
                      : 'No matching devices.'),
                ),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _QueryLogItemCard extends StatelessWidget {
  const _QueryLogItemCard({
    super.key,
    required this.item,
    required this.displayTime,
    required this.onDevice,
    required this.onInspect,
    required this.onRuleChange,
  });
  final AdGuardQueryLogItem item;
  final String displayTime;
  final VoidCallback? onDevice;
  final VoidCallback onInspect;
  final void Function(AdGuardQueryLogItem)? onRuleChange;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final identifier = item.clientId ?? item.client;
    final client = item.clientName == null ? identifier : '${item.clientName} · $identifier';
    final canRule = onRuleChange != null && AgChanges.domainOrNull(item.questionName) != null;
    return SfCard(spacing: 6, children: [
      Row(children: [
        HueTile(
            icon: item.isBlocked ? SfIcons.ban : SfIcons.check,
            hue: item.isBlocked ? SfHue.red : SfHue.green,
            size: 36,
            round: true),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(item.unicodeName ?? item.questionName,
                style: SfText.mono.copyWith(fontWeight: FontWeight.w600, color: c.ink),
                maxLines: 2,
                overflow: TextOverflow.ellipsis),
            Text(displayTime, style: SfText.mono.copyWith(color: c.muted)),
          ]),
        ),
        const SizedBox(width: 10),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Pill(item.questionType, tone: PillTone.off),
          const SizedBox(height: 4),
          Text(item.outcomeLabel, style: SfText.sub.copyWith(color: item.isBlocked ? c.bad : c.muted)),
        ]),
      ]),
      Row(children: [
        Expanded(
          child: onDevice == null
              ? Text(client, style: SfText.sub.copyWith(color: c.muted))
              : Align(alignment: Alignment.centerLeft, child: PageLink(client, onTap: onDevice!)),
        ),
        if (item.elapsedMs.trim().isNotEmpty) Text('${item.elapsedMs} ms', style: SfText.mono.copyWith(color: c.muted)),
      ]),
      Row(children: [
        if (canRule)
          Pill(item.isBlocked ? 'Allow this site' : 'Block this site',
              tone: item.isBlocked ? PillTone.ok : PillTone.bad, onTap: () => onRuleChange!(item)),
        const Spacer(),
        PageLink('Inspect', onTap: onInspect),
      ]),
    ]);
  }
}

/// Every detail AdGuard reported for one query.
class AdGuardQueryInspector extends StatelessWidget {
  const AdGuardQueryInspector({super.key, required this.query, required this.onRuleChange});
  final AdGuardQueryLogItem query;
  final void Function(AdGuardQueryLogItem)? onRuleChange;

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final canChangeRule = onRuleChange != null && AgChanges.domainOrNull(query.questionName) != null;
    Widget detail(String label, String? value) {
      if (value == null || value.trim().isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: SfText.sub.copyWith(color: c.muted)),
          const SizedBox(height: 2),
          Text(value, style: SfText.mono.copyWith(color: c.ink)),
        ]),
      );
    }

    return AlertDialog(
      title: const Text('DNS query details'),
      content: SingleChildScrollView(
        child: SelectionArea(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(query.unicodeName ?? query.questionName,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold, color: c.ink)),
            const SizedBox(height: 10),
            detail('Outcome', query.outcomeLabel),
            detail('Record type', query.questionType),
            detail('Time reported by AdGuard', query.time),
            detail('Device', query.clientName),
            detail('Client ID', query.clientId),
            detail('Address reported by AdGuard', query.client),
            detail('DNS result', query.responseStatus),
            detail('DNS response time', query.elapsedMs.trim().isEmpty ? null : '${query.elapsedMs} ms'),
            detail('Upstream resolver', query.upstream),
            if (query.cached == true) detail('Answer source', 'Cache'),
            detail('Filtering reason', query.reason),
            if (query.rules.isNotEmpty) detail('Matched rules', query.rules.join('\n')),
            if (query.answers.isNotEmpty) ...[
              Text('DNS answers', style: TextStyle(fontWeight: FontWeight.w600, color: c.ink)),
              for (final a in query.answers)
                Text('${a.type}  ${a.value}${a.ttlSeconds == null ? '' : ' · TTL ${a.ttlSeconds}s'}',
                    style: SfText.mono.copyWith(color: c.ink)),
            ],
          ]),
        ),
      ),
      actions: [
        if (canChangeRule)
          TextButton(
              onPressed: () => onRuleChange!(query), child: Text(query.isBlocked ? 'Allow this site' : 'Block this site')),
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Close')),
      ],
    );
  }
}

enum _ExportScope { all, device, filters }

/// Writes the retained log to a file in the cache and hands it to the share sheet.
class QueryLogExportDialog extends StatefulWidget {
  const QueryLogExportDialog({super.key, required this.reader, required this.currentFilter});
  final AdGuardQueryLogReader reader;
  final QueryLogFilter currentFilter;
  @override
  State<QueryLogExportDialog> createState() => _QueryLogExportDialogState();
}

class _QueryLogExportDialogState extends State<QueryLogExportDialog> {
  late final bool canFilter = widget.currentFilter.search.trim().isNotEmpty || widget.currentFilter.result != AgQueryFilter.all;
  late _ExportScope scope = canFilter
      ? _ExportScope.filters
      : widget.currentFilter.device != null
          ? _ExportScope.device
          : _ExportScope.all;
  QueryLogExportFormat format = QueryLogExportFormat.csv;
  bool exporting = false;
  int count = 0;
  QueryLogExport? completed;
  bool shareStarted = false;
  String? error;
  final _token = CancelToken();

  @override
  void dispose() {
    _token.cancel();
    if (!shareStarted) {
      try {
        completed?.file.deleteSync();
      } catch (_) {}
    }
    super.dispose();
  }

  Future<void> _create() async {
    if (exporting || completed != null) return;
    final device = widget.currentFilter.device;
    final filter = switch (scope) {
      _ExportScope.all => const QueryLogFilter(null, '', AgQueryFilter.all),
      _ExportScope.device => QueryLogFilter(device, '', AgQueryFilter.all),
      _ExportScope.filters => widget.currentFilter,
    };
    setState(() {
      exporting = true;
      error = null;
      count = 0;
    });
    try {
      final dir = Directory('${(await getTemporaryDirectory()).path}/adguard-exports');
      final result = await widget.reader.export(dir, filter, format, (n) {
        if (mounted) setState(() => count = n);
      }, token: _token);
      if (mounted) setState(() => completed = result);
    } on QueryLogExportException catch (e) {
      if (mounted && !_token.isCancelled) setState(() => error = e.message);
    } on FileSystemException {
      if (mounted) setState(() => error = "Couldn't write the export file.");
    } catch (e) {
      if (mounted) setState(() => error = queryLogMessage(e));
    } finally {
      if (mounted) setState(() => exporting = false);
    }
  }

  Future<void> _share(QueryLogExport export) async {
    try {
      shareStarted = true;
      await SharePlus.instance.share(ShareParams(
        files: [XFile(export.file.path, mimeType: format.mimeType)],
        title: 'Share DNS logs',
      ));
      if (mounted) Navigator.of(context).pop();
    } on PlatformException {
      shareStarted = false;
      if (mounted) setState(() => error = "Couldn't open sharing for this file.");
    }
  }

  Widget _choice(String label, bool selected, VoidCallback onSelect) => InkWell(
        onTap: onSelect,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            Icon(selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                color: selected ? SfTheme.of(context).accent : SfTheme.of(context).muted),
            const SizedBox(width: 12),
            Expanded(child: Text(label)),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final device = widget.currentFilter.device;
    final export = completed;
    final total = export?.count ?? 0;
    return AlertDialog(
      title: const Text('Export DNS logs'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (exporting) ...[
            const LinearProgressIndicator(),
            const SizedBox(height: 12),
            Text('Preparing export · $count queries written'),
          ] else if (export != null)
            Text(total == 1 ? '1 query ready to share.' : '$total queries ready to share.')
          else ...[
            Text('Scope', style: Theme.of(context).textTheme.titleSmall),
            _choice('All retained queries', scope == _ExportScope.all, () => setState(() => scope = _ExportScope.all)),
            if (device != null)
              _choice('Selected device · ${device.label}', scope == _ExportScope.device,
                  () => setState(() => scope = _ExportScope.device)),
            if (canFilter)
              _choice('Current filters', scope == _ExportScope.filters, () => setState(() => scope = _ExportScope.filters)),
            const SizedBox(height: 12),
            Text('File format', style: Theme.of(context).textTheme.titleSmall),
            for (final option in QueryLogExportFormat.values)
              _choice(option.label, format == option, () => setState(() => format = option)),
          ],
          if (error != null) ...[const SizedBox(height: 12), Text(error!, style: TextStyle(color: SfTheme.of(context).bad))],
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(export == null ? 'Cancel' : 'Close')),
        if (!exporting)
          export == null
              ? TextButton(onPressed: _create, child: const Text('Create export'))
              : TextButton(onPressed: () => _share(export), child: const Text('Share file')),
      ],
    );
  }
}
