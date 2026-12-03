import 'dart:async';

import 'package:material_ui/material_ui.dart' hide FormField;

import '../../../core/session/secrets.dart';
import '../../../ui/common/common.dart';
import '../../../ui/components/sf_components.dart';
import '../../../ui/icons/sf_icons.dart';
import '../../../ui/theme/theme.dart';
import '../adguard_models.dart';
import '../adguard_query_log.dart';
import '../adguard_repository.dart';
import '../adguard_state.dart';
import '../manage/adguard_manage.dart';

/// Saves the typed AdGuard address. Returns null on success or a message to show.
typedef SaveAdGuardAddress = Future<String?> Function(String host, String port, String protocol);

String formatCount(int n) {
  final s = n.abs().toString();
  final b = StringBuffer(n < 0 ? '-' : '');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return b.toString();
}

class AdGuardScreen extends StatefulWidget {
  const AdGuardScreen({
    super.key,
    required this.stateHolder,
    required this.onOpenQueryLog,
    this.showAddressForm = false,
    this.initialHost = '',
    this.initialPort = '',
    this.initialProtocol = 'http',
    this.onSaveAddress,
    this.onOpenPage,
    this.savedPassword,
    this.extra,
  });
  final AdGuardStateHolder stateHolder;

  /// An extra card under Protection, built from AdGuard's status (e.g. "Use AdGuard for every device").
  final Widget Function(AdGuardStatus status)? extra;
  final ValueChanged<AdGuardQueryEntry> onOpenQueryLog;
  final bool showAddressForm;
  final String initialHost, initialPort, initialProtocol;
  final SaveAdGuardAddress? onSaveAddress;
  final ValueChanged<String>? onOpenPage;

  /// The AdGuard password saved behind fingerprint / PIN. Null in demo mode.
  final SavedPassword? savedPassword;

  @override
  State<AdGuardScreen> createState() => _AdGuardScreenState();
}

class _AdGuardScreenState extends State<AdGuardScreen> {
  late final _host = TextEditingController(text: widget.initialHost);
  late final _port = TextEditingController(text: widget.initialPort);
  late String _protocol = widget.initialProtocol;
  String? _addressError;
  bool _saving = false;
  bool _hasSaved = false;
  String? _savedMessage;
  bool _dialogOpen = false;
  PendingConfirmation? _shownConfirmation;

  AdGuardStateHolder get h => widget.stateHolder;
  bool get _canSave => widget.savedPassword?.usable == true;

  @override
  void initState() {
    super.initState();
    _checkSaved();
    h.pendingConfirmation.addListener(_onPending);
    h.state.addListener(_onState);
  }

  @override
  void didUpdateWidget(AdGuardScreen old) {
    super.didUpdateWidget(old);
    if (old.savedPassword != widget.savedPassword) _checkSaved();
    if (old.stateHolder != widget.stateHolder) {
      old.stateHolder.pendingConfirmation.removeListener(_onPending);
      old.stateHolder.state.removeListener(_onState);
      h.pendingConfirmation.addListener(_onPending);
      h.state.addListener(_onState);
    }
  }

  @override
  void dispose() {
    h.pendingConfirmation.removeListener(_onPending);
    h.state.removeListener(_onState);
    _host.dispose();
    _port.dispose();
    super.dispose();
  }

  Future<void> _checkSaved() async {
    final p = widget.savedPassword;
    var has = false;
    if (p != null) {
      try {
        has = await p.has();
      } catch (_) {}
    }
    if (mounted) setState(() => _hasSaved = has);
  }

  void _onState() {
    // A wrong password opens the sign-in dialog, unless a saved password can be offered first.
    if (h.state.value is AdGuardWrongPassword && !(_hasSaved && _canSave) && !_dialogOpen && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_dialogOpen) _passwordDialog();
      });
    }
  }

  void _onPending() {
    final conf = h.pendingConfirmation.value;
    if (conf == null || identical(conf, _shownConfirmation) || !mounted) return;
    _shownConfirmation = conf;
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(conf.title, style: const TextStyle(fontWeight: FontWeight.bold)),
        content: Text(conf.message),
        actions: [
          OutlinedButton(
              onPressed: () {
                Navigator.of(context).pop();
                h.dismissPendingAction();
              },
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () {
                Navigator.of(context).pop();
                unawaited(h.confirmPendingAction());
              },
              child: const Text('Confirm')),
        ],
      ),
    ).then((_) {
      _shownConfirmation = null;
      if (h.pendingConfirmation.value != null) h.dismissPendingAction();
    });
  }

  Future<void> _passwordDialog() async {
    _dialogOpen = true;
    final input = TextEditingController();
    var remember = false;
    final typed = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AlertDialog(
          title: const Text('AdGuard Home Sign In', style: TextStyle(fontWeight: FontWeight.bold)),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('Enter administrator password for AdGuard Home:'),
            const SizedBox(height: 8),
            SfField(controller: input, label: 'Password', secret: true, autofocus: true),
            if (_canSave)
              Row(children: [
                Checkbox(value: remember, onChanged: (v) => setDialog(() => remember = v ?? false)),
                const Expanded(child: Text('Remember on this phone (opens with fingerprint or PIN)')),
              ]),
          ]),
          actions: [
            OutlinedButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.of(context).pop(input.text), child: const Text('Sign In')),
          ],
        ),
      ),
    );
    input.dispose();
    _dialogOpen = false;
    if (typed == null) return;
    h.setPassword(typed);
    await h.refresh();
    // Save only a password AdGuard accepted.
    if (remember && _canSave && h.state.value is! AdGuardWrongPassword) {
      final message = await widget.savedPassword?.save(typed);
      if (mounted) setState(() => _savedMessage = message ?? 'AdGuard password saved.');
      await _checkSaved();
    }
  }

  Future<void> _useSaved() async {
    final r = await widget.savedPassword?.load();
    switch (r) {
      case SavedPasswordValue(:final secret):
        h.setPassword(secret);
        await h.refresh();
      case SavedPasswordMessage(:final text):
        if (mounted) setState(() => _savedMessage = text);
        await _checkSaved();
      default:
        break;
    }
  }

  Future<void> _saveAddress() async {
    setState(() {
      _saving = true;
      _addressError = null;
    });
    final error = await (widget.onSaveAddress?.call(_host.text, _port.text, _protocol) ?? Future.value(null));
    if (!mounted) return;
    setState(() {
      _saving = false;
      _addressError = error;
    });
    if (error == null) await h.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return ColoredBox(
      color: c.bg,
      child: Poll(
        run: h.pollWhileActive,
        keyValue: h,
        child: Watch<AdGuardUiState>(h.state, (context, state) => switch (state) {
              AdGuardLoading() => const LoadingView('Connecting to AdGuard Home...'),
              AdGuardFeatureNotInstalled(:final diagnostic) => _centered(context, [
                  _titleRow(context, 'AdGuard Home not found', const Pill('Not found', tone: PillTone.off)),
                  Text(
                      widget.showAddressForm
                          ? 'AdGuard Home did not answer at this address. Enter the address and port you use '
                              'to open AdGuard Home in a browser, then tap Save and check again.'
                          : 'AdGuard Home is not installed on this router or is not listening on the configured port.',
                      style: SfText.sub.copyWith(color: c.muted)),
                  if (diagnostic != null)
                    Text(
                        'Tried ${diagnostic.targetHostPort} · ${diagnostic.httpCodeOrException} · '
                        'socket connected: ${diagnostic.socketConnected ? 'yes' : 'no'}',
                        style: SfText.mono.copyWith(color: c.muted)),
                  if (widget.showAddressForm) ...[
                    SfField(
                        controller: _host,
                        label: 'Address (for example 192.168.1.1)',
                        keyboardType: TextInputType.url,
                        onChanged: (_) => setState(() => _addressError = null)),
                    SfField(
                        controller: _port,
                        label: 'Port (for example 90)',
                        keyboardType: TextInputType.number,
                        onChanged: (v) {
                          final digits = v.replaceAll(RegExp(r'\D'), '');
                          final clipped = digits.length > 5 ? digits.substring(0, 5) : digits;
                          if (clipped != v) _port.text = clipped;
                          setState(() => _addressError = null);
                        }),
                    Row(children: [
                      Text('Protocol', style: SfText.sub.copyWith(color: c.muted)),
                      for (final option in ['http', 'https']) ...[
                        const SizedBox(width: 8),
                        Pill(option,
                            tone: _protocol == option ? PillTone.ok : PillTone.off,
                            onTap: () => setState(() {
                                  _protocol = option;
                                  _addressError = null;
                                })),
                      ],
                    ]),
                    if (_addressError != null) Text(_addressError!, style: SfText.sub.copyWith(color: c.bad)),
                    PrimaryButton(_saving ? 'Saving...' : 'Save and check again', enabled: !_saving, onPressed: _saveAddress),
                  ],
                  GhostButton('Check again', onPressed: h.refresh),
                ]),
              AdGuardRateLimitedState(:final message) => _centered(context, [
                  _titleRow(context, 'Too many sign-in attempts', const Pill('Locked', tone: PillTone.bad)),
                  Text(message, style: SfText.sub.copyWith(color: c.muted)),
                  GhostButton('Try again', onPressed: h.refresh),
                ]),
              AdGuardWrongPassword(:final message) => _centered(context, [
                  _titleRow(context, 'Sign in to AdGuard Home', const Pill('Password', tone: PillTone.warn)),
                  Text(message, style: SfText.sub.copyWith(color: c.muted)),
                  if (_savedMessage != null) Text(_savedMessage!, style: SfText.sub.copyWith(color: c.muted)),
                  if (_hasSaved && _canSave) ...[
                    PrimaryButton('Use saved password', onPressed: _useSaved),
                    GhostButton('Type the password', onPressed: _passwordDialog),
                  ] else
                    PrimaryButton('Enter password', onPressed: _passwordDialog),
                ]),
              AdGuardRouterUnreachable(:final message) => _centered(context, [
                  _titleRow(context, "Can't reach AdGuard Home", const Pill('Offline', tone: PillTone.bad)),
                  Text(message, style: SfText.sub.copyWith(color: c.muted)),
                  GhostButton('Try again', onPressed: h.refresh),
                ]),
              AdGuardLoaded(:final dashboard) || AdGuardDemoData(:final dashboard) => AdGuardDashboardContent(
                  dashboard: dashboard,
                  repository: h.repository,
                  onProtectionToggle: (enabled) => h.requestProtectionToggle(enabled),
                  onPauseTenMinutes: () => h.requestProtectionToggle(false, 600000),
                  onSafeBrowsingToggle: h.requestSafeBrowsingToggle,
                  onOpenQueryLog: widget.onOpenQueryLog,
                  onOpenPage: widget.onOpenPage ?? (_) {},
                  extra: widget.extra,
                ),
            }),
      ),
    );
  }

  Widget _titleRow(BuildContext context, String title, Widget pill) => Row(children: [
        Expanded(
            child: Text(title, style: Theme.of(context).textTheme.titleMedium?.copyWith(color: SfTheme.of(context).ink))),
        pill,
      ]);

  /// A single card centred on the screen, for the non-dashboard states.
  Widget _centered(BuildContext context, List<Widget> children) => LayoutBuilder(
        builder: (context, box) => SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: box.maxHeight - 32),
            child: Center(child: SfCard(spacing: 12, children: children)),
          ),
        ),
      );
}

SfIconData agIcon(String id) {
  if (id.contains('client')) return SfIcons.devices;
  if (id.contains('service')) return SfIcons.ban;
  if (id.contains('rewrite')) return SfIcons.link;
  if (id.contains('dns') || id.contains('upstream')) return SfIcons.globe;
  if (id.contains('access')) return SfIcons.lock;
  if (id.contains('log') || id.contains('stat')) return SfIcons.chart;
  if (id.contains('check')) return SfIcons.check;
  return SfIcons.settings;
}

SfHue agHue(String id) {
  if (id.contains('client')) return SfHue.violet;
  if (id.contains('service')) return SfHue.red;
  if (id.contains('rewrite')) return SfHue.teal;
  if (id.contains('dns') || id.contains('upstream')) return SfHue.blue;
  if (id.contains('access')) return SfHue.pink;
  if (id.contains('log') || id.contains('stat')) return SfHue.orange;
  return SfHue.slate;
}

class _ControlTile extends StatelessWidget {
  const _ControlTile({required this.icon, required this.title, required this.state, required this.hue, required this.onTap});
  final SfIconData icon;
  final String title, state;
  final SfHue hue;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final (fg, bg) = hue.colors(c);
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SfIcon(icon, color: fg, size: 24),
            const SizedBox(height: 8),
            Text(title, style: TextStyle(color: c.ink, fontWeight: FontWeight.bold, fontSize: 14)),
            const SizedBox(height: 8),
            Text(state, style: TextStyle(color: fg, fontSize: 12.5, fontWeight: FontWeight.w600)),
          ]),
        ),
      ),
    );
  }
}

/// Ranked names with a coloured badge and a bar.
class _RankList extends StatelessWidget {
  const _RankList(this.items, this.hue);
  final List<TopEntry> items;
  final SfHue hue;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final (fg, bg) = hue.colors(c);
    var max = 1;
    for (final (_, n) in items) {
      if (n > max) max = n;
    }
    return SfList(children: [
      for (final (idx, (name, count)) in items.indexed)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(children: [
            Container(
              width: 28,
              height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
              child: Text('${idx + 1}', style: TextStyle(color: fg, fontWeight: FontWeight.bold, fontSize: 13)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(name, style: SfText.mono.copyWith(color: c.ink), maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 5),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(value: count / max, minHeight: 5, backgroundColor: c.sunk, color: fg),
                ),
              ]),
            ),
            const SizedBox(width: 12),
            Text(formatCount(count), style: SfText.mono.copyWith(color: c.muted)),
          ]),
        ),
    ]);
  }
}

class _QueryShortcut extends StatelessWidget {
  const _QueryShortcut(this.title, this.value, this.action, this.icon, this.hue, this.onTap);
  final String title;
  final String? value;
  final String action;
  final SfIconData icon;
  final SfHue hue;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final (accent, _) = hue.colors(c);
    return SfCard(onTap: onTap, spacing: 6, children: [
      Align(alignment: Alignment.centerLeft, child: HueTile(icon: icon, hue: hue, size: 28)),
      Text(title, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: c.ink)),
      if (value != null) Text(value!, style: Theme.of(context).textTheme.titleLarge?.copyWith(color: accent)),
      Row(children: [
        Expanded(child: Text(action, style: SfText.sub.copyWith(color: accent))),
        SfIcon(SfIcons.chevronRight, color: accent, size: 15),
      ]),
    ]);
  }
}

/// AdGuard Home dashboard laid out as in the approved mock (screen 8).
class AdGuardDashboardContent extends StatefulWidget {
  const AdGuardDashboardContent({
    super.key,
    required this.dashboard,
    required this.repository,
    required this.onProtectionToggle,
    required this.onPauseTenMinutes,
    required this.onSafeBrowsingToggle,
    required this.onOpenQueryLog,
    required this.onOpenPage,
    this.extra,
  });
  final AdGuardDashboard dashboard;
  final Widget Function(AdGuardStatus status)? extra;
  final AdGuardRepository repository;
  final ValueChanged<bool> onProtectionToggle, onSafeBrowsingToggle;
  final VoidCallback onPauseTenMinutes;
  final ValueChanged<AdGuardQueryEntry> onOpenQueryLog;
  final ValueChanged<String> onOpenPage;
  @override
  State<AdGuardDashboardContent> createState() => _AdGuardDashboardContentState();
}

class _AdGuardDashboardContentState extends State<AdGuardDashboardContent> {
  List<AdGuardQueryLogItem>? _recent;
  bool _unavailable = false;

  @override
  void initState() {
    super.initState();
    _loadRecent();
  }

  @override
  void didUpdateWidget(AdGuardDashboardContent old) {
    super.didUpdateWidget(old);
    if (old.repository != widget.repository) {
      _recent = null;
      _unavailable = false;
      _loadRecent();
    }
  }

  Future<void> _loadRecent() async {
    final repo = widget.repository;
    try {
      final log = await repo.loadQueryLog(limit: 3);
      if (mounted && repo == widget.repository) setState(() => _recent = log.items.take(3).toList());
    } catch (_) {
      if (mounted && repo == widget.repository) setState(() => _unavailable = true);
    }
  }

  Widget _pair(Widget a, Widget? b) => IntrinsicHeight(
        child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(child: a),
          const SizedBox(width: 8),
          Expanded(child: b ?? const SizedBox()),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final d = widget.dashboard;
    final status = d.status;
    final stats = d.stats;
    final paused = !status.protectionEnabled && status.protectionDisabledDurationMs > 0;
    final statsEnabled = d.statsConfig.enabled;
    final avg = stats.avgProcessingTimeMs;
    final responseTime =
        statsEnabled && stats.numDnsQueries > 0 && avg.isFinite && avg > 0 ? '${avg.toStringAsFixed(1)} ms' : null;
    final queries = _recent;
    final bars = stats.dnsQueries.length > 24 ? stats.dnsQueries.sublist(stats.dnsQueries.length - 24) : stats.dnsQueries;
    final unit = stats.timeUnits.startsWith('day') ? 'days' : 'hours';
    final pages = AgPage.values;
    String onOff(bool? v) => switch (v) { true => 'On', false => 'Off', null => 'Unavailable' };
    return PageScroll(children: [
      PageHeading('AdGuard Home',
          subtitle: 'DNS protection and recent activity.',
          status: status.protectionEnabled ? 'Protection on' : 'Protection off',
          tone: status.protectionEnabled ? PillTone.ok : PillTone.warn),
      SfCard(spacing: 10, children: [
        Row(children: [
          const Expanded(child: SectionTitle('Protection')),
          const SizedBox(width: 8),
          OutlinedButton(
              onPressed: () => widget.onProtectionToggle(!status.protectionEnabled),
              child: Text(status.protectionEnabled ? 'Pause protection' : 'Enable protection')),
        ]),
        if (paused)
          Text('Paused for ${status.protectionDisabledDurationMs ~/ 60000} more minutes', style: SfText.sub.copyWith(color: c.warn)),
        if (status.protectionEnabled) PageLink('Pause 10 min', onTap: widget.onPauseTenMinutes),
      ]),
      if (widget.extra != null) widget.extra!(status),
      Gap(spacing: 8, [
        Text(statsEnabled ? d.statsConfig.periodLabel : 'Statistics off', style: SfText.sub.copyWith(color: c.muted)),
        _pair(
          _QueryShortcut('Live queries', statsEnabled ? formatCount(stats.numDnsQueries) : null, 'Open live log', SfIcons.chart,
              SfHue.green, () => widget.onOpenQueryLog(AdGuardQueryEntry.live)),
          _QueryShortcut('Blocked', statsEnabled ? formatCount(stats.numBlockedFiltering) : null, 'View blocked history',
              SfIcons.ban, SfHue.red, () => widget.onOpenQueryLog(AdGuardQueryEntry.blockedHistory)),
        ),
        _pair(
          _QueryShortcut('Devices', null, 'Choose a DNS device', SfIcons.devices, SfHue.blue,
              () => widget.onOpenQueryLog(AdGuardQueryEntry.devices)),
          _QueryShortcut('Average response', responseTime, 'Open DNS settings', SfIcons.bolt, SfHue.orange,
              () => widget.onOpenPage(AgPage.dns.id)),
        ),
      ]),
      SfCard(spacing: 6, children: [
        Row(children: [
          const Expanded(child: SectionTitle('Recent queries')),
          PageLink('Query log', onTap: () => widget.onOpenQueryLog(AdGuardQueryEntry.live)),
        ]),
        if (queries == null || queries.isEmpty)
          Text(
              _unavailable
                  ? 'Recent queries unavailable.'
                  : queries == null
                      ? 'Reading recent queries...'
                      : 'No recent queries.',
              style: SfText.sub.copyWith(color: c.muted))
        else
          for (final q in queries)
            SfListRow(
              title: q.questionName,
              subtitle: q.clientName ?? q.client,
              onTap: () => widget.onOpenQueryLog(AdGuardQueryEntry.live),
              trailing: Pill(q.outcomeLabel, tone: q.isBlocked ? PillTone.warn : PillTone.off),
            ),
      ]),
      const SectionTitle('AdGuard settings'),
      for (var i = 0; i < pages.length; i += 2)
        _pair(
          _ControlTile(
              icon: agIcon(pages[i].id),
              title: pages[i].title,
              state: pages[i].subtitle,
              hue: agHue(pages[i].id),
              onTap: () => widget.onOpenPage(pages[i].id)),
          i + 1 < pages.length
              ? _ControlTile(
                  icon: agIcon(pages[i + 1].id),
                  title: pages[i + 1].title,
                  state: pages[i + 1].subtitle,
                  hue: agHue(pages[i + 1].id),
                  onTap: () => widget.onOpenPage(pages[i + 1].id))
              : null,
        ),
      if (bars.isNotEmpty)
        SfCard(spacing: 10, children: [
          Row(children: [
            Expanded(
                child: Text(unit == 'days' ? 'Queries by day' : 'Queries by hour',
                    style: TextStyle(fontWeight: FontWeight.bold, color: c.ink))),
            Text('last ${bars.length} $unit', style: SfText.sub.copyWith(color: c.muted)),
          ]),
          SizedBox(
            height: 90,
            child: Builder(builder: (context) {
              final maxVal = bars.fold<int>(1, (m, v) => v > m ? v : m);
              final (barFg, _) = SfHue.blue.colors(c);
              return Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                for (final (i, count) in bars.indexed) ...[
                  if (i > 0) const SizedBox(width: 3),
                  Expanded(
                    child: FractionallySizedBox(
                      heightFactor: (count / maxVal).clamp(0.04, 1.0),
                      child: Container(
                        decoration: BoxDecoration(
                          color: i == bars.length - 1 ? barFg : barFg.withValues(alpha: 0.55),
                          borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                        ),
                      ),
                    ),
                  ),
                ],
              ]);
            }),
          ),
          Row(children: [
            Expanded(child: Text('${bars.length} $unit ago', style: SfText.sub.copyWith(color: c.muted))),
            Text('now', style: SfText.sub.copyWith(color: c.muted)),
          ]),
        ]),
      SfList(children: [
        SfListRow(
            title: 'Safe browsing',
            subtitle: onOff(d.safeBrowsingEnabled),
            icon: SfIcons.shield,
            hue: SfHue.green,
            onTap: d.safeBrowsingEnabled == null ? null : () => widget.onSafeBrowsingToggle(!d.safeBrowsingEnabled!)),
        SfListRow(title: 'Parental filter', subtitle: onOff(d.parentalEnabled), icon: SfIcons.lock, hue: SfHue.violet),
      ]),
      if (stats.topBlockedDomains.isNotEmpty) ...[
        const SectionBar('Most blocked', SfHue.red),
        _RankList(stats.topBlockedDomains.take(5).toList(), SfHue.red),
      ],
      if (stats.topQueriedDomains.isNotEmpty) ...[
        const SectionBar('Most visited', SfHue.blue),
        _RankList(stats.topQueriedDomains.take(5).toList(), SfHue.blue),
      ],
      if (stats.topClients.isNotEmpty) ...[
        const SectionBar('Busiest devices', SfHue.violet),
        _RankList(stats.topClients.take(5).toList(), SfHue.violet),
      ],
      if (d.isCleartextHttp)
        const Note('AdGuard Home is reached over plain HTTP, so its password crosses your home network unencrypted. '
            'The app only does this on private addresses.'),
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text('AdGuard Home ${status.version}', style: SfText.mono.copyWith(color: c.muted)),
      ),
    ]);
  }
}
