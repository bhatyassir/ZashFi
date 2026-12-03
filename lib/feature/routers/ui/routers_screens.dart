import 'dart:async';

import 'package:material_ui/material_ui.dart' hide FormField;

import '../../../app_container.dart';
import '../../../core/platform/native_bridge.dart';
import '../../../core/session/secrets.dart';
import '../../../core/session/session_manager.dart';
import '../../../data/profile_repository.dart';
import '../../../ui/common/common.dart';
import '../../../ui/components/sf_components.dart';
import '../../../ui/icons/sf_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../quick/quick_action.dart';
import '../../settings/ui/settings_screens.dart' show appName;
import '../../web/ui/router_shell.dart';
import '../add_router_state.dart';
import '../router_discovery.dart';
import '../router_display.dart';
import 'find_router_sheet.dart';

/// Candidate addresses for "Find the router on this Wi-Fi": the gateway first, then 192.168.1.1.
Future<List<String>> gatewayCandidates() async {
  final gw = await NativeBridge.gatewayAddress();
  return [
    if (gw != null && gw != '0.0.0.0') ...['https://$gw', 'http://$gw'],
    if (gw != '192.168.1.1') 'https://192.168.1.1',
  ];
}

/// The saved routers. The list scrolls on top; the buttons sit at the bottom (one-hand use).
class RoutersScreen extends StatefulWidget {
  const RoutersScreen({super.key, required this.container, required this.onSelectProfile, this.onTryDemo});
  final AppContainer container;
  final ValueChanged<RouterProfile> onSelectProfile;
  final VoidCallback? onTryDemo;
  @override
  State<RoutersScreen> createState() => _RoutersScreenState();
}

class _RoutersScreenState extends State<RoutersScreen> {
  late final AddRouterStateHolder _add = AddRouterStateHolder(widget.container.sessionManager);

  @override
  void initState() {
    super.initState();
    _add.state.addListener(_onAddState);
  }

  @override
  void dispose() {
    _add.state.removeListener(_onAddState);
    _add.dispose();
    super.dispose();
  }

  bool _approvalOpen = false;

  void _onAddState() {
    final s = _add.state.value;
    if (s.showApprovalDialog && s.discoveredFingerprint != null && !_approvalOpen && mounted) {
      _approvalOpen = true;
      _approve().whenComplete(() => _approvalOpen = false);
    }
  }

  Future<void> _openAdd(String address, String name) async {
    _add.openDialog(initialAddress: address, initialName: name);
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => _AddRouterDialog(holder: _add),
    );
  }

  Future<void> _approve() async {
    final s = _add.state.value;
    final c = SfTheme.of(context);
    final fp = s.discoveredFingerprint!;
    final isHttp = s.isHttp || fp == RouterDisplay.httpNoPin;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(isHttp ? 'This router uses plain HTTP' : "Check the router's certificate"),
        content: SingleChildScrollView(
          child: Gap(spacing: 10, [
            Row(children: [
              isHttp ? const Pill('HTTP', tone: PillTone.warn) : const Pill('HTTPS'),
              const SizedBox(width: 8),
              Expanded(child: Text(RouterDisplay.hostLabel(s.address), style: SfText.mono.copyWith(color: c.ink))),
            ]),
            if (isHttp)
              Text(
                  'The password and router data travel unencrypted on your local network. There is no certificate to check. '
                  'Only continue if this is your own router.',
                  style: SfText.sub.copyWith(color: c.muted))
            else ...[
              Text(
                  "This is the first time the app sees this router. Compare this fingerprint with the one in the router's own "
                  'settings before you trust it. Your password has not been sent.',
                  style: SfText.sub.copyWith(color: c.muted)),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: c.sunk, borderRadius: BorderRadius.circular(8)),
                child: Gap(spacing: 2, [
                  const Eyebrow('SHA-256 fingerprint'),
                  for (final line in RouterDisplay.fingerprintLines(fp)) Text(line, style: SfText.mono.copyWith(color: c.ink)),
                ]),
              ),
            ],
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text("Don't trust")),
          TextButton(onPressed: () => Navigator.of(context).pop(true), child: Text(isHttp ? 'Use HTTP and save' : 'Trust and save')),
        ],
      ),
    );
    if (ok != true) {
      _add.dismissApproval();
      return;
    }
    final profile = RouterProfile(
        name: s.name.trim().isEmpty ? 'My Router' : s.name, address: s.address, certificateFingerprint: fp);
    final container = widget.container;
    await container.profileRepository.saveProfile(profile);
    if (fp != RouterDisplay.httpNoPin) container.trustStore.pin(profile.address, profile.certificateFingerprint);
    _add.dismissApproval();
    _add.dismissDialog();
    if (mounted) {
      Navigator.of(context).popUntil((r) => r.isFirst);
      widget.onSelectProfile(profile);
    }
  }

  Future<void> _forget(RouterProfile target) async {
    final ok = await confirmDialog(context,
        title: 'Forget ${target.name}?',
        message: 'This removes the router and its saved certificate from this phone. Nothing on the router changes. '
            'You can add it again later.',
        confirm: 'Forget',
        cancel: 'Keep',
        destructive: true);
    if (!ok) return;
    await widget.container.profileRepository.deleteProfile(target.id);
    widget.container.trustStore.clearPin(target.address);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Material(
      color: c.bg,
      child: SafeArea(
        child: Column(children: [
          Expanded(
            child: Watch<List<RouterProfile>>(
              widget.container.profileRepository.profiles,
              (context, profiles) => ListView(padding: const EdgeInsets.fromLTRB(16, 20, 16, 12), children: [
                PageHero(
                    icon: SfIcons.routerLive,
                    hue: SfHue.green,
                    title: 'Your routers',
                    kicker: appName,
                    summary: 'Saved on this phone. Tap one to sign in.'),
                const SizedBox(height: 14),
                if (profiles.isEmpty)
                  SfCard(spacing: 10, children: [
                    Text('No routers yet', style: Theme.of(context).textTheme.titleMedium?.copyWith(color: c.ink)),
                    Text('Find the router on the Wi-Fi this phone is connected to, or add one by its address.',
                        style: SfText.sub.copyWith(color: c.muted)),
                  ])
                else
                  SfList(children: [
                    for (final p in profiles)
                      RouterProfileRow(profile: p, onTap: () => widget.onSelectProfile(p), onForget: () => _forget(p)),
                  ]),
                const SizedBox(height: 14),
                const Note('Each router is remembered by its address and its security certificate. '
                    'The app only talks to private addresses: your home network or your VPN.'),
              ]),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Gap(spacing: 10, [
              if (widget.onTryDemo != null)
                Center(
                    child: TextButton(
                        onPressed: widget.onTryDemo, child: const Text('Try the demo (sample data, no router needed)'))),
              GhostButton('Add a router by address', onPressed: () => _openAdd('', 'My Router')),
              PrimaryButton('Find my router', onPressed: () async {
                final gw = await NativeBridge.gatewayAddress();
                if (!context.mounted) return;
                final found = await showFindRouterSheet(context, RouterDiscovery(IoDiscoveryNet(), gateway: gw));
                if (!mounted) return;
                if (found != null) {
                  await _openAdd(found.address, found.name == 'OpenWrt router' ? 'Home Gateway' : found.name);
                } else {
                  final list = await gatewayCandidates();
                  if (mounted) await _openAdd(list.isEmpty ? 'https://192.168.1.1' : list.first, 'Home Gateway');
                }
              }),
            ]),
          ),
        ]),
      ),
    );
  }
}

class _AddRouterDialog extends StatefulWidget {
  const _AddRouterDialog({required this.holder});
  final AddRouterStateHolder holder;
  @override
  State<_AddRouterDialog> createState() => _AddRouterDialogState();
}

class _AddRouterDialogState extends State<_AddRouterDialog> {
  late final _name = TextEditingController(text: widget.holder.state.value.name);
  late final _address = TextEditingController(text: widget.holder.state.value.address);

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final h = widget.holder;
    return Watch<AddRouterUiState>(h.state, (context, s) {
      return AlertDialog(
        title: const Text('Add a router'),
        content: SingleChildScrollView(
          child: Gap(spacing: 10, [
            Text("The app first checks the router's security certificate. Your password is not sent at this step.",
                style: SfText.sub.copyWith(color: c.muted)),
            SfField(controller: _name, label: 'Name', onChanged: h.onNameChanged),
            SfField(
                controller: _address,
                label: 'Address, for example https://192.168.1.1',
                keyboardType: TextInputType.url,
                onChanged: h.onAddressChanged),
            if (s.errorMessage != null) Text(s.errorMessage!, style: SfText.sub.copyWith(color: c.bad)),
            if (s.diagnostic != null)
              Text(
                  '${s.diagnostic!.exceptionClass ?? 'Unknown'} · socket connected: ${s.diagnostic!.socketConnected ? 'yes' : 'no'}',
                  style: SfText.mono.copyWith(color: c.muted)),
            if (s.isProbing)
              Row(children: [
                SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: c.accent)),
                const SizedBox(width: 8),
                Expanded(child: Text('Checking the router (no password sent)...', style: SfText.sub.copyWith(color: c.muted))),
              ]),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: s.isProbing
                ? null
                : () {
                    h.dismissDialog();
                    Navigator.of(context).pop();
                  },
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: !s.isProbing && s.address.trim().isNotEmpty ? h.probe : null,
            child: const Text('Check router'),
          ),
        ],
      );
    });
  }
}

/// One saved router, as in the mock's "Your routers" list.
class RouterProfileRow extends StatelessWidget {
  const RouterProfileRow({super.key, required this.profile, required this.onTap, required this.onForget});
  final RouterProfile profile;
  final VoidCallback onTap, onForget;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final http = RouterDisplay.isPlainHttp(profile);
    return SfListRow(
      title: profile.name,
      subtitle: RouterDisplay.hostLabel(profile.address) + (http ? ' · HTTP' : ' · HTTPS'),
      subtitleMono: true,
      icon: SfIcons.routerSaved,
      onTap: onTap,
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        http ? const Pill('HTTP', tone: PillTone.warn) : const Pill('Saved', tone: PillTone.off),
        PopupMenuButton<int>(
          tooltip: 'Options for ${profile.name}',
          icon: SfIcon(SfIcons.moreVertical, color: c.muted, size: 20),
          onSelected: (_) => onForget(),
          itemBuilder: (_) => [PopupMenuItem(value: 0, child: Text('Forget this router', style: TextStyle(color: c.bad)))],
        ),
      ]),
    );
  }
}

/// Sign in to one router. Reopens a kept session when it is still fresh, offers the saved
/// password behind fingerprint / PIN, and shows the signed-in shell once logged in.
class SignInScreen extends StatefulWidget {
  const SignInScreen({
    super.key,
    required this.container,
    required this.profile,
    this.quickAction,
    this.onQuickActionUsed,
    required this.onBack,
  });
  final AppContainer container;
  final RouterProfile profile;
  final QuickAction? quickAction;
  final VoidCallback? onQuickActionUsed;
  final VoidCallback onBack;
  @override
  State<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends State<SignInScreen> with WidgetsBindingObserver {
  final _user = TextEditingController(text: 'root');
  final _password = TextEditingController();
  bool _visible = false, _remember = false, _hasSaved = false, _usable = false;
  String? _error;
  bool _restoreSaved = true;
  ResumeResult? _resumeStatus;
  int _resumeAttempt = 0;
  bool _autoPrompted = false, _showTyped = false;
  late SavedPassword _saved;

  AppContainer get c => widget.container;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _setup();
  }

  void _setup() {
    _saved = SavedPassword(
        store: c.secretStore,
        lock: c.appLock,
        gate: c.biometricGate,
        profileId: widget.profile.id,
        kind: SecretKind.router,
        usable: _usable);
    c.biometricGate.canUnlock().then((v) {
      if (!mounted) return;
      setState(() {
        _usable = v;
        _saved = SavedPassword(
            store: c.secretStore, lock: c.appLock, gate: c.biometricGate, profileId: widget.profile.id, kind: SecretKind.router, usable: v);
      });
      _maybeAutoPrompt();
    });
    _saved.has().then((v) {
      if (mounted) setState(() => _hasSaved = v);
      _maybeAutoPrompt();
    }, onError: (_) {});
    _resume();
  }

  @override
  void didUpdateWidget(SignInScreen old) {
    super.didUpdateWidget(old);
    if (old.profile.id != widget.profile.id) {
      _restoreSaved = true;
      _resumeStatus = null;
      _autoPrompted = false;
      _showTyped = false;
      _setup();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _user.dispose();
    _password.dispose();
    super.dispose();
  }

  bool get _loggedIn {
    final s = c.sessionManager.state.value;
    return s is LoggedIn && s.profile.id == widget.profile.id;
  }

  Future<void> _resume() async {
    final attempt = ++_resumeAttempt;
    if (!_restoreSaved || _loggedIn) return;
    SavedSession? kept;
    try {
      kept = await c.savedSessions.last();
    } catch (_) {}
    if (kept != null && kept.profileId != widget.profile.id) kept = null;
    if (kept != null) {
      while (kept.isFresh(DateTime.now().millisecondsSinceEpoch)) {
        if (!mounted || attempt != _resumeAttempt) return;
        final result = await c.sessionManager.resume(widget.profile, kept);
        if (!mounted || attempt != _resumeAttempt) return;
        switch (result) {
          case ResumeResult.restored:
            return;
          case ResumeResult.rejected:
            break;
          case ResumeResult.unavailable:
            setState(() => _resumeStatus = result);
            return;
          case ResumeResult.unreachable:
            setState(() => _resumeStatus = result);
            await Future<void>.delayed(const Duration(seconds: 5));
            continue;
        }
        break;
      }
      try {
        await c.savedSessions.clear(kept);
      } catch (_) {}
    }
    if (mounted && attempt == _resumeAttempt) {
      setState(() => _restoreSaved = false);
      _maybeAutoPrompt();
    }
  }

  // Fingerprint is the default once a password is saved (asked once per visit).
  void _maybeAutoPrompt() {
    if (!mounted || _restoreSaved || !_hasSaved || !_saved.usable || _autoPrompted) return;
    if (c.sessionManager.state.value is LoggingIn) return;
    _autoPrompted = true;
    _fingerprintSignIn();
  }

  Future<void> _fingerprintSignIn() async {
    setState(() => _error = null);
    final r = await _saved.load();
    switch (r) {
      case SavedPasswordValue(:final secret):
        try {
          await c.sessionManager.login(widget.profile, secret);
        } catch (e) {
          if (mounted) setState(() => _error = RouterDisplay.signInError(e));
        }
      case SavedPasswordCancelled():
        break;
      case SavedPasswordMessage(:final text):
        var has = false;
        try {
          has = await _saved.has();
        } catch (_) {}
        if (mounted) {
          setState(() {
            _error = text;
            _hasSaved = has;
          });
        }
    }
  }

  Future<void> _signIn() async {
    final pw = _password.text;
    if (pw.trim().isEmpty) {
      setState(() => _error = 'Enter the router password.');
      return;
    }
    _password.clear();
    setState(() => _error = null);
    try {
      await c.sessionManager.login(widget.profile, pw);
      if (_remember && _saved.usable) {
        final problem = await _saved.save(pw);
        if (mounted) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
              SnackBar(content: Text(problem ?? 'Password saved. Next time, sign in with your fingerprint.')));
        }
      }
    } catch (e) {
      if (mounted) setState(() => _error = RouterDisplay.signInError(e));
    }
  }

  @override
  Widget build(BuildContext context) => Watch<SessionState>(c.sessionManager.state, (context, s) {
        if (s is LoggedIn && s.profile.id == widget.profile.id) {
          return RouterShell(
            key: ValueKey('${widget.profile.id}:${s.token}'),
            container: c,
            profile: widget.profile,
            session: s,
            quickAction: widget.quickAction,
            onQuickActionUsed: widget.onQuickActionUsed,
            onSignOut: widget.onBack,
          );
        }
        return _form(context, s is LoggingIn);
      });

  Widget _form(BuildContext context, bool loggingIn) {
    final col = SfTheme.of(context);
    final p = widget.profile;
    final isHttp = RouterDisplay.isPlainHttp(p);
    final fingerprintFirst = _hasSaved && _saved.usable && !_showTyped;
    final err = _error == null
        ? null
        : Text(_error!, style: SfText.sub.copyWith(color: col.bad, fontWeight: FontWeight.w600));
    final bottom = <Widget>[];
    if (_restoreSaved) {
      bottom.addAll([
        Text(
            switch (_resumeStatus) {
              ResumeResult.unreachable => 'The router is unreachable. Retrying your saved sign-in…',
              ResumeResult.unavailable => 'The router couldn’t confirm your saved sign-in.',
              _ => 'Checking your saved sign-in…',
            },
            style: SfText.sub.copyWith(color: col.ink)),
        if (_resumeStatus != null) ...[
          PrimaryButton('Try again', onPressed: () {
            setState(() => _resumeStatus = null);
            _resume();
          }),
          TextButton(
              onPressed: () {
                _resumeAttempt++;
                setState(() => _restoreSaved = false);
                _maybeAutoPrompt();
              },
              child: const Text('Other sign-in options')),
        ],
        GhostButton('Back to routers', onPressed: widget.onBack),
      ]);
    } else {
      if (fingerprintFirst) {
        bottom.addAll([
          ?err,
          TextButton(onPressed: () => setState(() => _showTyped = true), child: const Text('Type the password instead')),
        ]);
      } else {
        bottom.addAll([
          SfField(controller: _user, label: 'User name', enabled: !loggingIn),
          TextField(
            controller: _password,
            enabled: !loggingIn,
            obscureText: !_visible,
            enableSuggestions: false,
            autocorrect: false,
            keyboardType: TextInputType.visiblePassword,
            onChanged: (_) => setState(() => _error = null),
            onSubmitted: (_) => _signIn(),
            decoration: InputDecoration(
              labelText: 'Router password',
              border: const OutlineInputBorder(),
              suffixIcon: TextButton(onPressed: () => setState(() => _visible = !_visible), child: Text(_visible ? 'Hide' : 'Show')),
            ),
          ),
          if (_saved.usable)
            Row(children: [
              Checkbox(value: _remember, onChanged: loggingIn ? null : (v) => setState(() => _remember = v ?? false)),
              Expanded(
                  child: Text('Remember the password on this phone (opens with fingerprint or PIN)',
                      style: SfText.sub.copyWith(color: col.ink))),
            ]),
          ?err,
          PrimaryButton(loggingIn ? 'Signing in...' : 'Sign in',
              enabled: !loggingIn && _password.text.trim().isNotEmpty, onPressed: _signIn),
        ]);
      }
      if (_hasSaved && _saved.usable) {
        if (!fingerprintFirst)
          bottom.add(TextButton(onPressed: () => setState(() => _showTyped = false), child: const Text('Use the fingerprint instead')));
        bottom.add(PrimaryButton(loggingIn ? 'Signing in...' : 'Sign in with fingerprint',
            enabled: !loggingIn, onPressed: _fingerprintSignIn));
      }
      bottom.add(GhostButton('Back to routers', onPressed: widget.onBack, enabled: !loggingIn));
      if (_hasSaved) {
        bottom.add(TextButton(
            onPressed: () async {
              try {
                await _saved.forget();
              } catch (_) {}
              if (mounted) {
                setState(() {
                  _hasSaved = false;
                  _showTyped = false;
                });
              }
            },
            child: const Text('Forget the saved password')));
      }
    }
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !loggingIn) widget.onBack();
      },
      child: Material(
        color: col.bg,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              PageHero(
                  icon: SfIcons.routerSaved, hue: SfHue.green, title: 'Sign in', kicker: p.name, summary: RouterDisplay.hostLabel(p.address)),
              if (isHttp) ...[
                const SizedBox(height: 14),
                Row(children: [
                  const Pill('HTTP', tone: PillTone.warn),
                  const SizedBox(width: 10),
                  Expanded(
                      child: Text('Not encrypted: the password crosses your home network as plain text.',
                          style: SfText.sub.copyWith(color: col.muted))),
                ]),
              ],
              // Everything you tap sits in the lower part of the screen, within thumb reach.
              const Spacer(),
              Flexible(
                flex: 0,
                child: SingleChildScrollView(child: Gap(spacing: 12, bottom)),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}
