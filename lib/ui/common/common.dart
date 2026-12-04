import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide FormField;

import '../../feature/devices/device_kind.dart';
import '../../feature/devices/devices.dart';
import '../../feature/router/feature_models.dart';
import '../../feature/router/router_changes.dart';
import '../components/sf_components.dart';
import '../icons/sf_icons.dart';
import '../theme/theme.dart';

/// Runs [run] while this widget is on screen and the app is in the foreground (Compose's
/// repeatOnLifecycle(STARTED)). The token is cancelled when either stops.
class Poll extends StatefulWidget {
  const Poll({super.key, required this.run, required this.child, this.keyValue});
  final Future<void> Function(CancelToken) run;
  final Widget child;

  /// Restart the loop when this changes.
  final Object? keyValue;

  /// Polls a [LoadHolder] (its own refresh period).
  static Widget holder(LoadHolder<dynamic> holder, {required Widget child}) =>
      Poll(run: holder.pollWhileActive, keyValue: holder, child: child);

  @override
  State<Poll> createState() => _PollState();
}

class _PollState extends State<Poll> with WidgetsBindingObserver {
  CancelToken? _token;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  void _start() {
    _token?.cancel();
    final t = CancelToken();
    _token = t;
    // Start after this build: the first read changes holder state that ancestors may watch.
    scheduleMicrotask(() {
      if (!t.isCancelled && mounted) unawaited(widget.run(t).catchError((_) {}));
    });
  }

  void _stop() {
    _token?.cancel();
    _token = null;
  }

  @override
  void didUpdateWidget(Poll old) {
    super.didUpdateWidget(old);
    if (old.keyValue != widget.keyValue) _start();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_token == null) _start();
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      _stop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Listens to a [ValueListenable] (Compose's collectAsState).
class Watch<T> extends StatelessWidget {
  const Watch(this.listenable, this.builder, {super.key});
  final ValueListenable<T> listenable;
  final Widget Function(BuildContext, T) builder;
  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<T>(valueListenable: listenable, builder: (context, v, _) => builder(context, v));
}

/// A card in the middle of the screen with a title, a pill, a text and actions.
class StateCard extends StatelessWidget {
  const StateCard({super.key, required this.title, required this.body, required this.pill, required this.actions});
  final String title, body;
  final ViewPill pill;
  final List<Widget> actions;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: SfCard(spacing: 12, children: [
          Row(children: [
            Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium?.copyWith(color: c.ink))),
            Pill(pill.text, tone: pill.tone),
          ]),
          Text(body, style: SfText.sub.copyWith(color: c.muted)),
          ...actions,
        ]),
      ),
    );
  }
}

/// Shared frame for every native screen: shows the six states and hands the data to [content]
/// (the value and whether it is demo data). Polls the holder while visible.
class LoadStateView<T> extends StatelessWidget {
  const LoadStateView({super.key, required this.holder, required this.onSignInAgain, required this.content});
  final LoadHolder<T> holder;
  final VoidCallback onSignInAgain;
  final Widget Function(BuildContext, T value, bool isDemo) content;

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Poll.holder(
      holder,
      child: Watch<LoadState<T>>(holder.state, (context, s) {
        return switch (s) {
          Loading() => Center(child: CircularProgressIndicator(color: c.accent)),
          Loaded(:final value) => content(context, value, false),
          DemoData(:final value) => content(context, value, true),
          NotInstalled() => StateCard(
              title: 'Not on this router',
              body: 'This feature needs a package or setting the router does not have.',
              pill: const ViewPill('Not installed', PillTone.off),
              actions: [GhostButton('Check again', onPressed: holder.reload)],
            ),
          NotPermitted() => StateCard(
              title: 'The router does not allow this',
              body: "The router's access rules do not let the app read this. A permission file for the router comes with the next step.",
              pill: const ViewPill('Not permitted', PillTone.warn),
              actions: [GhostButton('Check again', onPressed: holder.reload)],
            ),
          Unreachable() => StateCard(
              title: "Can't reach the router",
              body: "Check that this phone is on the router's Wi-Fi or VPN.",
              pill: const ViewPill('Offline', PillTone.bad),
              actions: [GhostButton('Try again', onPressed: holder.reload)],
            ),
          SessionExpired() => StateCard(
              title: 'Signed out',
              body: 'The router ended the session. Sign in again to continue.',
              pill: const ViewPill('Signed out', PillTone.warn),
              actions: [PrimaryButton('Sign in again', onPressed: onSignInAgain)],
            ),
        };
      }),
    );
  }
}

/// The value of a loaded (or demo) state, else null.
T? loadedValue<T>(LoadState<T> s) => switch (s) { Loaded(:final value) => value, DemoData(:final value) => value, _ => null };

/// The router's devices, for pickers in change forms (provided by the signed-in shell).
class KnownDevices extends InheritedWidget {
  const KnownDevices({super.key, required this.devices, required super.child});
  final List<Device> devices;
  static List<Device> of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<KnownDevices>()?.devices ?? const [];
  @override
  bool updateShouldNotify(KnownDevices old) => !identical(old.devices, devices);
}

extension DeviceKindLook on DeviceKind {
  SfIconData get icon => switch (this) {
        DeviceKind.phone => SfIcons.phone,
        DeviceKind.computer => SfIcons.laptop,
        DeviceKind.tv => SfIcons.tv,
        DeviceKind.console => SfIcons.gamepad,
        DeviceKind.printer => SfIcons.printer,
        DeviceKind.speaker => SfIcons.speaker,
        DeviceKind.camera => SfIcons.camera,
        DeviceKind.smartHome => SfIcons.bulb,
        DeviceKind.network => SfIcons.router,
        DeviceKind.other => SfIcons.devices,
      };

  SfHue get hue => switch (this) {
        DeviceKind.phone => SfHue.blue,
        DeviceKind.computer => SfHue.violet,
        DeviceKind.tv => SfHue.pink,
        DeviceKind.console => SfHue.orange,
        DeviceKind.printer => SfHue.slate,
        DeviceKind.speaker => SfHue.steel,
        DeviceKind.camera => SfHue.red,
        DeviceKind.smartHome => SfHue.iris,
        DeviceKind.network => SfHue.steel,
        DeviceKind.other => SfHue.slate,
      };
}

/// Sorts a copy, keeping equal items in their order (Kotlin's sortedWith).
List<T> stableSorted<T>(Iterable<T> items, int Function(T a, T b) compare) {
  final indexed = [for (final (i, v) in items.indexed) (i, v)];
  indexed.sort((a, b) {
    final c = compare(a.$2, b.$2);
    return c != 0 ? c : a.$1.compareTo(b.$1);
  });
  return indexed.map((e) => e.$2).toList();
}

/// Tapping a device fills the field with its hardware address or IP address. Online devices first.
class DevicePicker extends StatefulWidget {
  const DevicePicker({super.key, required this.kind, required this.value, required this.onPick});
  final PickKind kind;
  final String value;
  final ValueChanged<String> onPick;
  @override
  State<DevicePicker> createState() => _DevicePickerState();
}

class _DevicePickerState extends State<DevicePicker> {
  bool _showAll = false;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final ip = widget.kind == PickKind.deviceIp;
    final devices = stableSorted(
      KnownDevices.of(context).where((d) => ip ? d.ip.trim().isNotEmpty : d.mac.trim().isNotEmpty),
      (a, b) => a.online != b.online ? (a.online ? -1 : 1) : a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );
    if (devices.isEmpty) {
      return Text('Open the Devices tab once to choose from a list, or type below.', style: TextStyle(color: c.muted, fontSize: 12));
    }
    final shown = _showAll ? devices : devices.take(6).toList();
    return Container(
      decoration: BoxDecoration(border: Border.all(color: c.line), borderRadius: BorderRadius.circular(14)),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          child: Text('Choose a device', style: TextStyle(color: c.muted, fontSize: 12, fontWeight: FontWeight.w600)),
        ),
        for (final d in shown) _row(context, d, ip),
        if (devices.length > 6)
          InkWell(
            onTap: () => setState(() => _showAll = !_showAll),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(_showAll ? 'Show fewer' : 'Show all ${devices.length} devices',
                  style: TextStyle(color: c.accent, fontWeight: FontWeight.w600, fontSize: 13)),
            ),
          ),
      ]),
    );
  }

  Widget _row(BuildContext context, Device d, bool ip) {
    final c = SfTheme.of(context);
    final pickValue = ip ? d.ip : d.mac;
    final selected = widget.value.toLowerCase() == pickValue.toLowerCase() || widget.value.toLowerCase() == d.name.toLowerCase();
    final dk = DeviceKind.guess(d.name, null);
    return Material(
      color: selected ? c.accentSoft : c.surface,
      child: InkWell(
        onTap: () => widget.onPick(pickValue),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(children: [
            HueTile(icon: dk.icon, hue: d.online ? dk.hue : SfHue.slate, size: 32, round: true),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(d.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: c.ink, fontWeight: FontWeight.w600, fontSize: 13.5)),
                Text([d.ip, d.online ? 'online' : 'offline'].where((s) => s.trim().isNotEmpty).join(' · '),
                    style: TextStyle(color: c.muted, fontSize: 11.5)),
              ]),
            ),
            if (selected) SfIcon(SfIcons.check, size: 20, color: c.accent),
          ]),
        ),
      ),
    );
  }
}

/// Tappable answers for a field (single choice, or several joined by spaces).
class ChoiceChips extends StatelessWidget {
  const ChoiceChips({super.key, required this.choices, required this.multi, required this.value, required this.onChange});
  final List<String> choices;
  final bool multi;
  final String value;
  final ValueChanged<String> onChange;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final chosen = value.split(RegExp(r'[\s,]+')).where((s) => s.trim().isNotEmpty).map((s) => s.toLowerCase()).toSet();
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: [
        for (final ch in choices) ...[
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: Material(
              color: chosen.contains(ch.toLowerCase()) ? c.accent : c.sunk,
              shape: const StadiumBorder(),
              child: InkWell(
                customBorder: const StadiumBorder(),
                onTap: () {
                  final on = chosen.contains(ch.toLowerCase());
                  if (!multi) {
                    onChange(ch);
                  } else {
                    final next = on
                        ? choices.where((x) => chosen.contains(x.toLowerCase()) && x != ch)
                        : choices.where((x) => chosen.contains(x.toLowerCase()) || x == ch);
                    onChange(next.join(' '));
                  }
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  child: Text(ch,
                      style: TextStyle(
                          color: chosen.contains(ch.toLowerCase()) ? c.accentInk : c.ink, fontWeight: FontWeight.w600, fontSize: 13)),
                ),
              ),
            ),
          ),
        ],
      ]),
    );
  }
}

/// An outlined text field in the app's style.
class SfField extends StatelessWidget {
  const SfField({
    super.key,
    required this.controller,
    required this.label,
    this.hint,
    this.secret = false,
    this.numeric = false,
    this.onChanged,
    this.enabled = true,
    this.mono = false,
    this.maxLines = 1,
    this.keyboardType,
    this.autofocus = false,
    this.onSubmitted,
  });
  final TextEditingController controller;
  final String label;
  final String? hint;
  final bool secret, numeric, enabled, mono, autofocus;
  final int maxLines;
  final TextInputType? keyboardType;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  @override
  Widget build(BuildContext context) => TextField(
        controller: controller,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        enabled: enabled,
        autofocus: autofocus,
        obscureText: secret,
        enableSuggestions: !secret,
        autocorrect: !secret,
        maxLines: secret ? 1 : maxLines,
        style: mono ? SfText.mono.copyWith(color: SfTheme.of(context).ink) : null,
        keyboardType: keyboardType ??
            (secret ? TextInputType.visiblePassword : (numeric ? const TextInputType.numberWithOptions(decimal: true) : null)),
        decoration: InputDecoration(labelText: label, hintText: hint, border: const OutlineInputBorder()),
      );
}

/// A small chevron that turns when open.
class Chevron extends StatelessWidget {
  const Chevron({super.key, this.open = false, this.size = 18});
  final bool open;
  final double size;
  @override
  Widget build(BuildContext context) => Transform.rotate(
        angle: open ? 1.5708 : 0,
        child: SfIcon(SfIcons.chevronRight, size: size, color: SfTheme.of(context).muted),
      );
}

/// A row that opens to show more rows underneath, inside the same card.
class FoldRow extends StatefulWidget {
  const FoldRow({super.key, required this.title, this.summary, required this.children});
  final String title;
  final String? summary;
  final List<Widget> children;
  @override
  State<FoldRow> createState() => _FoldRowState();
}

class _FoldRowState extends State<FoldRow> {
  bool _open = false;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      InkWell(
        onTap: () => setState(() => _open = !_open),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(widget.title, style: TextStyle(color: c.ink, fontWeight: FontWeight.w600)),
                if (!_open && (widget.summary?.trim().isNotEmpty ?? false))
                  Text(widget.summary!, maxLines: 1, overflow: TextOverflow.ellipsis, style: SfText.mono.copyWith(color: c.muted)),
              ]),
            ),
            Chevron(open: _open),
          ]),
        ),
      ),
      if (_open) ...widget.children,
    ]);
  }
}

/// A change form folded into one row of its card. Opening shows the fields; values are checked
/// when the plan is built, and the plan is shown for confirmation before anything is sent.
class FoldForm extends StatefulWidget {
  const FoldForm({super.key, required this.form, required this.submit, this.showHeader = true});
  final FeatureForm form;

  /// Returns the reason the values are not valid, or null when the plan was handed over.
  final String? Function(PlanResult) submit;
  final bool showHeader;
  @override
  State<FoldForm> createState() => _FoldFormState();
}

class _FoldFormState extends State<FoldForm> {
  late bool _open = !widget.showHeader;
  String? _error;
  late Map<String, TextEditingController> _values = _controllers();

  Map<String, TextEditingController> _controllers() =>
      {for (final f in widget.form.fields) f.key: TextEditingController(text: f.initial)};

  @override
  void didUpdateWidget(FoldForm old) {
    super.didUpdateWidget(old);
    if (!identical(old.form, widget.form) && old.form.title != widget.form.title) {
      for (final c in _values.values) {
        c.dispose();
      }
      _values = _controllers();
    }
  }

  @override
  void dispose() {
    for (final c in _values.values) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (widget.showHeader)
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
              Expanded(child: Text(widget.form.title, style: TextStyle(color: c.ink, fontWeight: FontWeight.w700))),
              Chevron(open: _open),
            ]),
          ),
        ),
      if (_open)
        Container(
          margin: const EdgeInsets.fromLTRB(10, 0, 10, 10),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: c.sunk, borderRadius: BorderRadius.circular(14)),
          child: Gap(spacing: 10, [
            for (final f in widget.form.fields) ...[
              if (f.pick != null)
                DevicePicker(
                  kind: f.pick!,
                  value: _values[f.key]!.text,
                  onPick: (v) => setState(() {
                    _values[f.key]!.text = v;
                    _error = null;
                  }),
                ),
              if (f.choices.isNotEmpty)
                ChoiceChips(
                  choices: f.choices,
                  multi: f.multi,
                  value: _values[f.key]!.text,
                  onChange: (v) => setState(() {
                    _values[f.key]!.text = v;
                    _error = null;
                  }),
                ),
              SfField(
                controller: _values[f.key]!,
                label: f.label,
                hint: f.hint,
                secret: f.secret,
                numeric: f.numeric,
                onChanged: (_) => setState(() => _error = null),
              ),
            ],
            if (_error != null) Text(_error!, style: SfText.sub.copyWith(color: c.bad)),
            PrimaryButton(widget.form.submitLabel, onPressed: () {
              final err = widget.submit(widget.form.build({for (final e in _values.entries) e.key: e.value.text}));
              setState(() {
                _error = err;
                if (err == null) {
                  _open = !widget.showHeader;
                  // Typed passwords are not kept once the change has been handed over.
                  for (final f in widget.form.fields.where((f) => f.secret)) {
                    _values[f.key]!.text = '';
                  }
                }
              });
            }),
          ]),
        ),
    ]);
  }
}

/// Sends a ready plan for confirmation, or returns the reason it is not valid.
String? submitPlan(PlanResult result, ChangeController changes) => changes.requestResult(result);

/// Shows a [ChangeController]'s plan for confirmation, the progress, and the result.
/// Nothing is sent to the router before the user taps "Apply".
class ChangeHost extends StatefulWidget {
  const ChangeHost({super.key, required this.controller, this.demo = false, required this.child});
  final ChangeController controller;
  final bool demo;
  final Widget child;
  @override
  State<ChangeHost> createState() => _ChangeHostState();
}

class _ChangeHostState extends State<ChangeHost> {
  ChangeUiState? _shown;
  bool _dialogOpen = false;

  @override
  void initState() {
    super.initState();
    widget.controller.state.addListener(_onState);
  }

  @override
  void didUpdateWidget(ChangeHost old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, widget.controller)) {
      old.controller.state.removeListener(_onState);
      widget.controller.state.addListener(_onState);
    }
  }

  @override
  void dispose() {
    widget.controller.state.removeListener(_onState);
    super.dispose();
  }

  void _onState() {
    final s = widget.controller.state.value;
    if (identical(s, _shown)) return;
    _shown = s;
    if (_dialogOpen) {
      _dialogOpen = false;
      Navigator.of(context, rootNavigator: true).pop();
    }
    if (s is ChangeIdle || !mounted) return;
    _dialogOpen = true;
    showDialog<void>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: s is! ChangeRunning,
      builder: (context) => PopScope(canPop: s is! ChangeRunning, child: _dialogFor(context, s)),
    ).then((_) {
      if (identical(_shown, s) && _dialogOpen) {
        _dialogOpen = false;
        // Dismissed by tapping outside or back.
        if (s is ChangeConfirming) widget.controller.cancel();
        if (s is ChangeDone) widget.controller.dismiss();
      }
    });
  }

  Widget _dialogFor(BuildContext context, ChangeUiState s) {
    final c = SfTheme.of(context);
    final demo = widget.demo;
    switch (s) {
      case ChangeConfirming(:final plan):
        return AlertDialog(
          title: Text(plan.title),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 380),
            child: SingleChildScrollView(
              child: Gap(spacing: 10, [
                for (final line in plan.lines)
                  Row(children: [
                    Expanded(child: Text(line.label, style: TextStyle(fontWeight: FontWeight.w600, color: c.ink))),
                    if (line.before.trim().isNotEmpty) ...[
                      Flexible(child: Text(line.before, style: SfText.mono.copyWith(color: c.muted))),
                      Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: Text('→', style: TextStyle(color: c.muted))),
                    ],
                    Flexible(child: Text(line.after, style: SfText.mono.copyWith(color: c.ink))),
                  ]),
                if (plan.note != null) Text(plan.note!, style: SfText.sub.copyWith(color: c.muted)),
                if (!demo && plan.checkInternet)
                  Text(
                    "The app also checks that the internet comes back. If it doesn't, the old settings return by themselves within 2 minutes.",
                    style: SfText.sub.copyWith(color: c.muted),
                  ),
                if (!demo && plan.command == null && plan.ubusCall == null)
                  Text(
                    'Safety: if the app cannot reach the router after this change, the router puts the old setting back by itself within 2 minutes.',
                    style: SfText.sub.copyWith(color: c.muted),
                  ),
              ]),
            ),
          ),
          actions: [
            TextButton(onPressed: widget.controller.cancel, child: const Text('Cancel')),
            TextButton(onPressed: () => unawaited(widget.controller.confirm()), child: const Text('Apply')),
          ],
        );
      case ChangeRunning(:final plan):
        return AlertDialog(
          title: const Text('Applying...'),
          content: Row(children: [
            CircularProgressIndicator(color: c.accent),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                demo
                    ? 'Updating demo data.'
                    : (plan.ubusCall != null || plan.command != null)
                        ? 'Sending the action to the router.'
                        : 'Making the change, then checking the app can still reach the router before keeping it.',
                style: SfText.sub.copyWith(color: c.muted),
              ),
            ),
          ]),
        );
      case ChangeDone(:final outcome):
        final (title, body, pill) = switch (outcome) {
          ChangeKept() => (
              'Done',
              demo ? 'The change was applied to demo data.' : 'The router accepted the change.',
              const ViewPill('Applied', PillTone.ok)
            ),
          ChangeInternetNotBack() => (
              'Internet did not come back',
              'The router answered, but the internet connection did not come back up, so the app did not keep the change. The router will put the old settings back by itself within 2 minutes.',
              const ViewPill('Undoing', PillTone.warn)
            ),
          ChangeDnsNotWorking() => (
              'Name lookups stopped working',
              'The router answered, but it could no longer look up websites, so the app did not keep the change. The router will put the old settings back by itself within 2 minutes.',
              const ViewPill('Undoing', PillTone.warn)
            ),
          ChangeLostConnection() => (
              'Lost the router',
              'The app could not reach the router after the change, so it did not keep it. The router will put the old setting back by itself within 2 minutes.',
              const ViewPill('Undoing', PillTone.warn)
            ),
          ChangeFailed(:final message) => ("Couldn't complete the change", message, const ViewPill('Check status', PillTone.bad)),
        };
        return AlertDialog(
          title: Row(children: [Expanded(child: Text(title)), Pill(pill.text, tone: pill.tone)]),
          content: Text(body, style: SfText.sub.copyWith(color: c.muted)),
          actions: [TextButton(onPressed: widget.controller.dismiss, child: const Text('OK'))],
        );
      case ChangeIdle():
        return const SizedBox.shrink();
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// A confirmation dialog. Resolves to true on [confirm].
Future<bool> confirmDialog(BuildContext context,
    {required String title, String? message, String confirm = 'OK', String cancel = 'Cancel', bool destructive = false}) async {
  final c = SfTheme.of(context);
  final r = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: message == null || message.isEmpty ? null : Text(message, style: SfText.sub.copyWith(color: c.muted)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(cancel)),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(confirm, style: destructive ? TextStyle(color: c.bad) : null),
        ),
      ],
    ),
  );
  return r ?? false;
}

/// A scrolling page with the app's background and padding.
class PageScroll extends StatelessWidget {
  const PageScroll({super.key, required this.children, this.spacing = 14, this.controller});
  final List<Widget> children;
  final double spacing;
  final ScrollController? controller;
  @override
  Widget build(BuildContext context) => ColoredBox(
        color: SfTheme.of(context).bg,
        child: SingleChildScrollView(
          controller: controller,
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
          child: Gap(spacing: spacing, children),
        ),
      );
}

/// Copies [text] and shows a short note.
Future<void> copyText(BuildContext context, String text, [String done = 'Copied']) async {
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(done)));
}

/// "1 device", "3 devices".
String devicesText(int n) => n == 1 ? '1 device' : '$n devices';
