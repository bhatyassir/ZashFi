import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart' hide FormField;

import '../../../core/adguard/adguard_api.dart';
import '../../../ui/common/common.dart';
import '../../../ui/components/sf_components.dart';
import '../../../ui/icons/sf_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../router/feature_models.dart';
import '../manage/adguard_manage.dart';

/// One AdGuard Home management page: rows, folded forms, actions, and the confirmation dialog.
class AgPageScreen extends StatefulWidget {
  const AgPageScreen({super.key, required this.holder, required this.page, required this.onSignIn});
  final AgPageHolder holder;
  final AgPage page;
  final VoidCallback onSignIn;
  @override
  State<AgPageScreen> createState() => _AgPageScreenState();
}

class _AgPageScreenState extends State<AgPageScreen> {
  AgAction? _shown;

  @override
  void initState() {
    super.initState();
    widget.holder.pending.addListener(_onPending);
    unawaited(widget.holder.refresh());
  }

  @override
  void didUpdateWidget(AgPageScreen old) {
    super.didUpdateWidget(old);
    if (old.holder != widget.holder) {
      old.holder.pending.removeListener(_onPending);
      widget.holder.pending.addListener(_onPending);
      unawaited(widget.holder.refresh());
    }
  }

  @override
  void dispose() {
    widget.holder.pending.removeListener(_onPending);
    super.dispose();
  }

  void _onPending() {
    final a = widget.holder.pending.value;
    if (a == null || identical(a, _shown) || !mounted) return;
    _shown = a;
    final c = SfTheme.of(context);
    showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(a.title, style: const TextStyle(fontWeight: FontWeight.bold)),
        content: a.message.trim().isEmpty ? null : Text(a.message),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(a.destructive ? 'Yes, ${a.label.toLowerCase()}' : a.label,
                style: TextStyle(color: a.destructive ? c.bad : c.accent)),
          ),
        ],
      ),
    ).then((ok) {
      _shown = null;
      if (ok == true) {
        unawaited(widget.holder.confirm());
      } else {
        widget.holder.dismiss();
      }
    });
  }

  void _request(AgAction a) => unawaited(widget.holder.request(a));

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final h = widget.holder;
    final (heroFg, heroBg) = SfHue.violet.colors(c);
    return Watch<AgState>(h.state, (context, state) {
      final loaded = state is AgLoaded ? state.view : null;
      return PageScroll(spacing: 10, children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: heroBg, borderRadius: BorderRadius.circular(20)),
          child: Gap(spacing: 8, [
            Row(children: [
              Container(
                width: 46,
                height: 46,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: c.surface, shape: BoxShape.circle),
                child: SfIcon(SfIcons.shield, color: heroFg, size: 24),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(widget.page.title,
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(color: c.ink, fontWeight: FontWeight.bold)),
                  Text('AdGuard Home', style: SfText.sub.copyWith(color: heroFg, fontWeight: FontWeight.w600)),
                ]),
              ),
            ]),
            if (loaded != null) Text(loaded.summary, style: SfText.sub.copyWith(color: c.ink)),
            if (h.demo || loaded?.pill != null)
              Wrap(spacing: 8, children: [
                if (loaded?.pill != null) Pill(loaded!.pill!.text, tone: loaded.pill!.tone),
                if (h.demo) const Pill('Demo', tone: PillTone.off),
              ]),
          ]),
        ),
        Watch<bool>(
            h.busy,
            (context, busy) => busy
                ? Row(children: [
                    SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: c.accent)),
                    const SizedBox(width: 8),
                    Text('Working...', style: SfText.sub.copyWith(color: c.muted)),
                  ])
                : const SizedBox.shrink()),
        Watch<String?>(
            h.message,
            (context, m) => m == null
                ? const SizedBox.shrink()
                : SfCard(spacing: 6, children: [
                    Text(m, style: SfText.mono.copyWith(color: c.ink)),
                    Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: h.clearMessage, child: const Text('OK'))),
                  ])),
        ...switch (state) {
          AgLoading() => [
              Padding(padding: const EdgeInsets.all(32), child: Center(child: CircularProgressIndicator(color: c.accent))),
            ],
          AgFailed(:final message, :final needsPassword) => [
              SfCard(spacing: 10, children: [
                Text(message, style: SfText.sub.copyWith(color: c.muted)),
                if (needsPassword) PrimaryButton('Go to AdGuard sign in', onPressed: widget.onSignIn),
                GhostButton('Try again', onPressed: h.refresh),
              ]),
            ],
          AgLoaded(:final view) => _viewContent(context, view),
        },
        const SizedBox(height: 12),
      ]);
    });
  }

  List<Widget> _viewContent(BuildContext context, AgView view) {
    final c = SfTheme.of(context);
    return [
      for (final section in view.sections) ...[
        Padding(padding: const EdgeInsets.only(top: 8), child: SectionBar(section.heading, SfHue.violet)),
        if (section.rows.isEmpty)
          Note(section.emptyText ?? 'Nothing here.')
        else
          SfList(children: [for (final r in section.rows) _AgRowView(row: r, request: _request)]),
      ],
      if (view.forms.isNotEmpty || view.actions.isNotEmpty) ...[
        const Padding(padding: EdgeInsets.only(top: 8), child: Eyebrow('Changes')),
        SfList(children: [
          for (final f in view.forms) _AgFormView(key: ValueKey(f.title), form: f, request: _request),
          for (final a in view.actions)
            InkWell(
              onTap: () => _request(a),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                child: Row(children: [
                  HueTile(
                      icon: a.destructive ? SfIcons.ban : SfIcons.bolt, hue: a.destructive ? SfHue.red : SfHue.orange, size: 34),
                  const SizedBox(width: 12),
                  Expanded(
                      child: Text(a.label,
                          style: TextStyle(color: a.destructive ? c.bad : c.ink, fontWeight: FontWeight.bold))),
                ]),
              ),
            ),
        ]),
      ],
      if (view.note != null) Note(view.note!),
      const Note('Every change is shown to you first. AdGuard Home applies it at once; there is no automatic undo.'),
    ];
  }
}

class _AgRowView extends StatelessWidget {
  const _AgRowView({required this.row, required this.request});
  final AgRow row;
  final void Function(AgAction) request;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final r = row;
    final tone = r.pill?.tone ?? (r.toggle == null ? null : (r.toggle! ? PillTone.ok : PillTone.off));
    final multiline = r.value.isNotEmpty && r.value.contains('\n');
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(children: [
        if (tone != null) ...[
          switch (tone) {
            PillTone.ok => HueTile(icon: SfIcons.check, hue: SfHue.green, size: 34, round: true),
            PillTone.warn => HueTile(icon: SfIcons.bolt, hue: SfHue.orange, size: 34, round: true),
            PillTone.bad => HueTile(icon: SfIcons.ban, hue: SfHue.red, size: 34, round: true),
            PillTone.off => HueTile(icon: SfIcons.more, hue: SfHue.slate, size: 34, round: true),
          },
          const SizedBox(width: 12),
        ],
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(r.label,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: (r.mono ? SfText.mono : Theme.of(context).textTheme.bodyMedium!)
                    .copyWith(color: c.ink, fontWeight: FontWeight.w600)),
            if (r.sub != null)
              Text(r.sub!, maxLines: 2, overflow: TextOverflow.ellipsis, style: SfText.sub.copyWith(color: c.muted)),
            if (multiline) Text(r.value, style: SfText.mono.copyWith(color: c.muted)),
          ]),
        ),
        if (r.value.isNotEmpty && !multiline) ...[
          const SizedBox(width: 12),
          Flexible(
            child: Text(r.value,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: (r.mono ? SfText.mono : SfText.sub).copyWith(color: c.muted)),
          ),
        ],
        if (r.pill != null) ...[const SizedBox(width: 12), Pill(r.pill!.text, tone: r.pill!.tone)],
        if (r.extra != null) ...[const SizedBox(width: 12), Pill(r.extra!.label, tone: PillTone.bad, onTap: () => request(r.extra!))],
        if (r.toggle != null) ...[const SizedBox(width: 12), SfSwitch(checked: r.toggle!, enabled: r.onToggle != null)],
      ]),
    );
    return r.onToggle == null ? content : InkWell(onTap: () => request(r.onToggle!), child: content);
  }
}

class _AgFormView extends StatefulWidget {
  const _AgFormView({super.key, required this.form, required this.request});
  final AgForm form;
  final void Function(AgAction) request;
  @override
  State<_AgFormView> createState() => _AgFormViewState();
}

class _AgFormViewState extends State<_AgFormView> {
  bool _open = false;
  String? _error;
  late final Map<String, TextEditingController> _values = {
    for (final f in widget.form.fields) f.key: TextEditingController(text: f.initial),
  };

  @override
  void dispose() {
    for (final v in _values.values) {
      v.dispose();
    }
    super.dispose();
  }

  void _set(String key, String v) => setState(() {
        _values[key]!.text = v;
        _error = null;
      });

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final form = widget.form;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      InkWell(
        onTap: () => setState(() {
          _open = !_open;
          _error = null;
        }),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(children: [
            HueTile(icon: SfIcons.pencil, hue: SfHue.blue, size: 34),
            const SizedBox(width: 12),
            Expanded(child: Text(form.title, style: TextStyle(color: c.ink, fontWeight: FontWeight.bold))),
            Chevron(open: _open),
          ]),
        ),
      ),
      if (_open)
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          child: Gap(spacing: 10, [
            for (final f in form.fields) ...[
              if (f.pick != null) DevicePicker(kind: f.pick!, value: _values[f.key]!.text, onPick: (v) => _set(f.key, v)),
              if (f.choices.isNotEmpty)
                ChoiceChips(choices: f.choices, multi: f.multi, value: _values[f.key]!.text, onChange: (v) => _set(f.key, v)),
              SfField(
                controller: _values[f.key]!,
                label: f.label,
                hint: f.hint,
                keyboardType: f.numeric ? TextInputType.number : TextInputType.url,
                onChanged: (_) => setState(() => _error = null),
              ),
            ],
            if (_error != null) Text(_error!, style: SfText.sub.copyWith(color: c.bad)),
            PrimaryButton(form.submitLabel, onPressed: () {
              final b = form.build({for (final e in _values.entries) e.key: e.value.text});
              switch (b) {
                case AgInvalid(:final message):
                  setState(() => _error = message);
                case AgReady(:final action):
                  setState(() => _error = null);
                  widget.request(action);
              }
            }),
          ]),
        ),
    ]);
  }
}

/// Offline demo answers for every page. Writes are not sent anywhere.
class DemoAdGuardCaller implements AdGuardCaller {
  static const _replies = {
    '/filtering/status':
        '{"enabled":true,"interval":24,"filters":[{"id":1,"name":"AdGuard DNS filter","url":"https://adguardteam.github.io/HostlistsRegistry/assets/filter_1.txt","enabled":true,"rules_count":61234,"last_updated":"2026-11-17T08:00:00Z"},{"id":2,"name":"AdAway Default Blocklist","url":"https://adaway.org/hosts.txt","enabled":false,"rules_count":6540}],"whitelist_filters":[],"user_rules":["||ads.example.com^","@@||bank.example.com^"]}',
    '/blocked_services/all':
        '{"blocked_services":[{"id":"tiktok","name":"TikTok","group_id":"social_network"},{"id":"youtube","name":"YouTube","group_id":"video"},{"id":"steam","name":"Steam","group_id":"gaming"}],"groups":[]}',
    '/blocked_services/get': '{"ids":["tiktok"],"schedule":{"time_zone":"Local"}}',
    '/clients':
        '{"clients":[{"name":"Living room TV","ids":["192.168.1.40"],"use_global_settings":true}],"auto_clients":[{"ip":"192.168.1.23","name":"phone.lan","source":"rDNS"}],"supported_tags":[]}',
    '/access/list': '{"allowed_clients":[],"disallowed_clients":[],"blocked_hosts":["version.bind","id.server","hostname.bind"]}',
    '/rewrite/list': '[{"domain":"nas.lan","answer":"192.168.1.20","enabled":true}]',
    '/rewrite/settings': '{"enabled":true}',
    '/dns_info':
        '{"upstream_dns":["https://dns10.quad9.net/dns-query"],"bootstrap_dns":["9.9.9.10"],"fallback_dns":[],"upstream_mode":"load_balance","blocking_mode":"default","ratelimit":20,"cache_enabled":true,"cache_size":4194304,"dnssec_enabled":false,"edns_cs_enabled":false,"disable_ipv6":false}',
    '/querylog/config': '{"enabled":true,"interval":7776000000,"anonymize_client_ip":false,"ignored":[],"ignored_enabled":false}',
    '/stats/config': '{"enabled":true,"interval":86400000,"ignored":[],"ignored_enabled":false}',
    '/safesearch/status':
        '{"enabled":false,"bing":true,"duckduckgo":true,"ecosia":true,"google":true,"pixabay":true,"yandex":true,"youtube":true}',
    '/filtering/check_host': '{"reason":"NotFilteredNotFound","rules":[]}',
  };

  @override
  Future<Object?> get(String path, [Map<String, String> query = const {}]) async => jsonDecode(_replies[path] ?? '{}');

  @override
  Future<Object?> send(String method, String path, [Object? body]) async => null;
}

