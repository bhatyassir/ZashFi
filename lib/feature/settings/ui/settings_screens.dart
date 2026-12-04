import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart' hide FormField;

import '../../../app_container.dart';
import '../../../core/platform/native_bridge.dart';
import '../../../core/session/secrets.dart';
import '../../../data/profile_repository.dart';
import '../../../ui/common/common.dart';
import '../../../ui/components/sf_components.dart';
import '../../../ui/icons/sf_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../activity/activity.dart';
import '../../alerts/alerts.dart';
import '../../devices/device_kind.dart';
import '../../devices/makers.dart';
import '../../routers/router_display.dart';
import '../router_settings_handler.dart';

const appName = 'ZashFi';

/// This router's address and certificate, AdGuard Home, app security, alerts and "forget".
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.profile,
    required this.settingsHandler,
    required this.onForgetRouter,
    this.onProfileUpdated,
    this.probeCertificate,
    this.securitySection = const [],
  });
  final RouterProfile profile;
  final RouterSettingsHandler settingsHandler;
  final VoidCallback onForgetRouter;
  final ValueChanged<RouterProfile>? onProfileUpdated;

  /// Checks a VPN address's certificate. Null hides the VPN address row.
  final Future<String> Function(String)? probeCertificate;
  final List<Widget> securitySection;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late TextEditingController _host, _port, _user;
  late String _protocol;
  String? _ok, _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _fill();
  }

  void _fill() {
    final p = widget.profile;
    _host = TextEditingController(text: p.adguardHost ?? '');
    _port = TextEditingController(text: p.adguardPort?.toString() ?? '');
    _user = TextEditingController(text: p.adguardUsername);
    _protocol = p.adguardProtocol ?? 'http';
  }

  @override
  void didUpdateWidget(SettingsScreen old) {
    super.didUpdateWidget(old);
    if (old.profile != widget.profile) {
      _host.dispose();
      _port.dispose();
      _user.dispose();
      _fill();
    }
  }

  @override
  void dispose() {
    _host.dispose();
    _port.dispose();
    _user.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final p = widget.profile;
    setState(() {
      _saving = true;
      _ok = null;
      _error = null;
    });
    RouterProfile? updated;
    String? error;
    try {
      updated = await widget.settingsHandler
          .updateAdGuardConfig(p.id, p.adguardEnabled, _host.text, int.tryParse(_port.text.trim()), _protocol, _user.text);
    } catch (e) {
      error = 'Could not save: ${e.runtimeType}.';
    }
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (updated != null) {
        _ok = 'AdGuard Home settings saved.';
      } else {
        _error = error ?? 'Could not save: this router is not in the saved list.';
      }
    });
    if (updated != null) widget.onProfileUpdated?.call(updated);
  }

  Future<void> _forget() async {
    final p = widget.profile;
    final c = SfTheme.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Forget ${p.name}?'),
        content: Text(
            'This removes the router, its approved certificate and the stored data of its web pages from this phone. '
            'To use it again you add it and approve its certificate again. Nothing on the router changes.',
            style: SfText.sub),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Keep')),
          TextButton(onPressed: () => Navigator.of(context).pop(true), child: Text('Forget', style: TextStyle(color: c.bad))),
        ],
      ),
    );
    if (ok != true) return;
    await widget.settingsHandler.forgetRouter(p.id, p.address);
    widget.onForgetRouter();
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final p = widget.profile;
    void clearOk() {
      if (_ok != null) setState(() => _ok = null);
    }

    return PageScroll(spacing: 10, children: [
      PageHero(
          icon: SfIcons.settings,
          hue: SfHue.slate,
          title: 'Settings',
          kicker: p.name,
          summary: "This router's address and certificate, AdGuard Home, app security and alerts."),
      const SectionBar('This router', SfHue.iris),
      SfList(children: [
        SfListRow(
            title: 'Name',
            icon: SfIcons.router,
            hue: SfHue.iris,
            trailing: Text(p.name, style: SfText.sub.copyWith(color: c.muted))),
        SfListRow(
            title: 'Home address',
            icon: SfIcons.globe,
            hue: SfHue.blue,
            trailing: Text(RouterDisplay.hostLabel(p.address), style: SfText.mono.copyWith(color: c.muted))),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Gap(spacing: 4, [
            Row(children: [
              Expanded(child: Text('Certificate', style: TextStyle(fontWeight: FontWeight.w600, color: c.ink))),
              RouterDisplay.isPlainHttp(p) ? const Pill('HTTP', tone: PillTone.warn) : const Pill('Pinned'),
            ]),
            if (!RouterDisplay.isPlainHttp(p))
              for (final line in RouterDisplay.fingerprintLines(p.certificateFingerprint))
                Text(line, style: SfText.mono.copyWith(color: c.muted)),
          ]),
        ),
        if (widget.probeCertificate != null)
          VpnAddressRows(
              profile: p,
              handler: widget.settingsHandler,
              probeCertificate: widget.probeCertificate!,
              onProfileUpdated: widget.onProfileUpdated ?? (_) {}),
      ]),
      const SectionBar('AdGuard Home', SfHue.violet),
      SfCard(spacing: 10, children: [
        Text(
            "Where AdGuard Home runs. Leave the address empty to use the router's address. If the port is empty, the app tries 3000.",
            style: SfText.sub.copyWith(color: c.muted)),
        SfField(controller: _host, label: 'Address (optional)', hint: 'Router address', onChanged: (_) => clearOk()),
        SfField(
            controller: _port,
            label: 'Port (optional)',
            hint: '3000',
            keyboardType: TextInputType.number,
            onChanged: (_) => clearOk()),
        Row(children: [
          Text('Protocol', style: SfText.sub.copyWith(color: c.muted)),
          for (final option in ['http', 'https']) ...[
            const SizedBox(width: 8),
            Pill(option,
                tone: _protocol == option ? PillTone.ok : PillTone.off,
                onTap: () => setState(() {
                      _protocol = option;
                      _ok = null;
                    })),
          ],
        ]),
        SfField(controller: _user, label: 'AdGuard user name', hint: 'admin', onChanged: (_) => clearOk()),
        PrimaryButton(_saving ? 'Saving...' : 'Save AdGuard settings', enabled: !_saving, onPressed: _save),
        if (_error != null) Text(_error!, style: SfText.sub.copyWith(color: c.bad, fontWeight: FontWeight.w600)),
        if (_ok != null) Text('✓ $_ok', style: SfText.sub.copyWith(color: c.accent, fontWeight: FontWeight.w600)),
      ]),
      const SectionBar('Security', SfHue.blue),
      const Note('The app only talks to private addresses (your home network or VPN). '
          "It checks each router's certificate every time and never skips that check."),
      ...widget.securitySection,
      const SectionBar('Forget', SfHue.red),
      SfCard(spacing: 10, children: [
        Text(
            "Removes this router, its approved certificate and the router pages' stored data from this phone. Nothing on the router changes.",
            style: SfText.sub.copyWith(color: c.muted)),
        GhostButton('Forget this router', onPressed: _forget),
      ]),
      const SizedBox(height: 16),
    ]);
  }
}

/// The router's VPN address (for example Tailscale), inside the "This router" card. The app uses
/// it only when the home address cannot be reached. Its certificate is shown to the owner and
/// approved before it is saved, like a new router.
class VpnAddressRows extends StatefulWidget {
  const VpnAddressRows({
    super.key,
    required this.profile,
    required this.handler,
    required this.probeCertificate,
    required this.onProfileUpdated,
  });
  final RouterProfile profile;
  final RouterSettingsHandler handler;
  final Future<String> Function(String) probeCertificate;
  final ValueChanged<RouterProfile> onProfileUpdated;
  @override
  State<VpnAddressRows> createState() => _VpnAddressRowsState();
}

class _VpnAddressRowsState extends State<VpnAddressRows> {
  bool _open = false;
  late final _input = TextEditingController(text: widget.profile.vpnAddress ?? '');
  (String, String)? _checked;
  bool _busy = false;
  String? _message;

  @override
  void didUpdateWidget(VpnAddressRows old) {
    super.didUpdateWidget(old);
    if (old.profile.vpnAddress != widget.profile.vpnAddress) _input.text = widget.profile.vpnAddress ?? '';
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    setState(() => _busy = true);
    final r = await widget.handler.checkVpnAddress(widget.profile, _input.text);
    String? message;
    (String, String)? checked;
    switch (r) {
      case VpnAddressError(message: final m):
        message = m;
      case VpnAddressChecked(:final address):
        try {
          checked = (address, await widget.probeCertificate(address));
        } catch (_) {
          message = 'Could not reach ${RouterDisplay.hostLabel(address)}. Is the VPN on?';
        }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _message = message;
      _checked = checked;
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final p = widget.profile;
    final pending = _checked;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      InkWell(
        onTap: () => setState(() {
          _open = !_open;
          _message = null;
        }),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('VPN address', style: TextStyle(fontWeight: FontWeight.w600, color: c.ink)),
                Text(p.vpnAddress == null ? 'Used when you are away from home. Tap to add.' : RouterDisplay.hostLabel(p.vpnAddress!),
                    style: (p.vpnAddress != null ? SfText.mono : SfText.sub).copyWith(color: c.muted)),
              ]),
            ),
            const SizedBox(width: 12),
            p.vpnAddress != null
                ? const Pill('Approved')
                : Text('Add', style: TextStyle(color: c.accent, fontWeight: FontWeight.w600)),
          ]),
        ),
      ),
      if (_open)
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          child: pending == null
              ? Gap(spacing: 10, [
                  Text(
                      "The router's address on your VPN, for example its Tailscale address. The app tries the home address first and uses this one only when home cannot be reached.",
                      style: SfText.sub.copyWith(color: c.muted)),
                  SfField(
                      controller: _input,
                      label: 'VPN address',
                      hint: '100.64.0.7',
                      onChanged: (_) => setState(() => _message = null)),
                  if (_message != null) Text(_message!, style: SfText.sub.copyWith(color: c.bad)),
                  PrimaryButton(_busy ? 'Checking...' : 'Check the certificate',
                      enabled: !_busy && _input.text.trim().isNotEmpty, onPressed: _check),
                  if (p.vpnAddress != null)
                    GhostButton('Remove the VPN address', onPressed: () async {
                      final updated = await widget.handler.removeVpnAddress(p.id);
                      if (updated != null) widget.onProfileUpdated(updated);
                      if (!mounted) return;
                      setState(() {
                        _input.clear();
                        _open = false;
                      });
                    }),
                ])
              : Builder(builder: (context) {
                  final (address, fp) = pending;
                  final http = fp == RouterDisplay.httpNoPin || address.toLowerCase().startsWith('http://');
                  final same = fp == p.certificateFingerprint;
                  return Gap(spacing: 10, [
                    Text('Approve this certificate?', style: TextStyle(fontWeight: FontWeight.w600, color: c.ink)),
                    Text(RouterDisplay.hostLabel(address), style: SfText.mono.copyWith(color: c.muted)),
                    if (http)
                      Text('This address uses plain HTTP: there is no certificate to check.', style: SfText.sub.copyWith(color: c.warn))
                    else ...[
                      for (final line in RouterDisplay.fingerprintLines(fp)) Text(line, style: SfText.mono.copyWith(color: c.muted)),
                      Text(
                          same
                              ? 'This is the same certificate as the home address.'
                              : 'This is a different certificate from the home address. Approve only if you trust it.',
                          style: SfText.sub.copyWith(color: same ? c.muted : c.warn)),
                    ],
                    PrimaryButton('Approve and save', onPressed: () async {
                      final updated = await widget.handler.saveVpnAddress(p.id, address, fp);
                      if (updated != null) widget.onProfileUpdated(updated);
                      if (!mounted) return;
                      setState(() {
                        _checked = null;
                        _open = false;
                      });
                    }),
                    GhostButton('Cancel', onPressed: () => setState(() => _checked = null)),
                  ]);
                }),
        ),
    ]);
  }
}

/// App lock on/off, lock timing, and this router's saved passwords.
class LockSettingsSection extends StatefulWidget {
  const LockSettingsSection(
      {super.key, required this.lock, required this.settings, required this.secrets, required this.gate, required this.profileId});
  final AppLock lock;
  final LockSettingsStore settings;
  final SecretStore secrets;
  final BiometricGate gate;
  final String profileId;
  @override
  State<LockSettingsSection> createState() => _LockSettingsSectionState();
}

class _LockSettingsSectionState extends State<LockSettingsSection> {
  bool _canUnlock = false;
  late bool _enabled = widget.lock.enabled;
  late LockTimeout _timeout = widget.lock.timeout;
  String? _message;
  bool _savedRouter = false, _savedAdGuard = false;

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void didUpdateWidget(LockSettingsSection old) {
    super.didUpdateWidget(old);
    if (old.profileId != widget.profileId) _read();
  }

  Future<void> _read() async {
    final can = await widget.gate.canUnlock();
    var router = false, adguard = false;
    try {
      router = await widget.secrets.has(widget.profileId, SecretKind.router);
    } catch (_) {}
    try {
      adguard = await widget.secrets.has(widget.profileId, SecretKind.adguard);
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _canUnlock = can;
      _savedRouter = router;
      _savedAdGuard = adguard;
    });
  }

  Future<void> _apply(bool enabled, LockTimeout timeout) async {
    final lock = widget.lock;
    if (enabled && !lock.enabled) {
      // Prove the owner can unlock before turning the lock on.
      lock.authenticationStarted();
      UnlockResult r;
      try {
        r = await widget.gate.unlock('Turn on the app lock');
      } finally {
        lock.authenticationEnded();
      }
      if (r is! UnlockSuccess) {
        if (mounted) setState(() => _message = r is UnlockFailed ? r.message : null);
        return;
      }
      lock.configure(true, timeout);
      lock.unlocked();
    } else {
      lock.configure(enabled, timeout);
    }
    String? message;
    try {
      await widget.settings.save(enabled, timeout);
    } catch (e) {
      message = 'Could not save the lock setting (${e.runtimeType}).';
    }
    if (!mounted) return;
    setState(() {
      _enabled = enabled;
      _timeout = timeout;
      _message = message;
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Gap(spacing: 10, [
      SfList(children: [
        SwitchRow(
          title: 'App lock',
          subtitle: _canUnlock
              ? 'Ask for fingerprint, face or PIN to open the app'
              : 'Set a screen lock (PIN, pattern or password) on the phone first',
          checked: _enabled,
          enabled: _canUnlock || _enabled,
          onToggle: (v) => _apply(v, _timeout),
        ),
        if (_enabled)
          for (final t in LockTimeout.values)
            SfListRow(
              title: t.label,
              subtitle: t == LockTimeout.defaultTimeout ? 'Default' : null,
              onTap: () => _apply(true, t),
              trailing: t == _timeout ? Text('Selected', style: SfText.sub.copyWith(color: c.accent)) : null,
            ),
      ]),
      if (_message != null) Text(_message!, style: SfText.sub.copyWith(color: c.bad)),
      SfCard(spacing: 10, children: [
        Text('Saved passwords', style: SfText.sub.copyWith(color: c.ink)),
        Text(
            _savedRouter && _savedAdGuard
                ? 'Router and AdGuard passwords are saved on this phone, encrypted.'
                : _savedRouter
                    ? 'The router password is saved on this phone, encrypted.'
                    : _savedAdGuard
                        ? 'The AdGuard password is saved on this phone, encrypted.'
                        : 'No passwords saved for this router. Tick "Remember" when signing in to save one.',
            style: SfText.sub.copyWith(color: c.muted)),
        if (_savedRouter || _savedAdGuard)
          GhostButton('Delete saved passwords', onPressed: () async {
            try {
              await widget.secrets.forget(widget.profileId);
            } catch (_) {}
            if (mounted) {
              setState(() {
                _savedRouter = false;
                _savedAdGuard = false;
              });
            }
          }),
      ]),
      const Note("Saved passwords are encrypted with a key kept in the phone's secure hardware. "
          'They only open after your fingerprint, face or PIN, and they are never copied to backups or a new phone. '
          "If you remove the phone's screen lock, saved passwords stop working and must be typed again."),
    ]);
  }
}

/// Covers the whole app while it is locked. Opens with fingerprint, face or the phone's PIN.
class LockScreen extends StatefulWidget {
  const LockScreen({super.key, required this.lock, required this.gate});
  final AppLock lock;
  final BiometricGate gate;
  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  String? _message;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _unlock());
  }

  Future<void> _unlock() async {
    if (_busy) return;
    setState(() => _busy = true);
    widget.lock.authenticationStarted();
    UnlockResult r;
    try {
      r = await widget.gate.unlock('Unlock $appName');
    } finally {
      widget.lock.authenticationEnded();
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      switch (r) {
        case UnlockSuccess():
          widget.lock.unlocked();
        case UnlockCancelled():
          _message = null;
        case UnlockFailed(:final message):
          _message = message;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    // Back leaves the app instead of reaching the screens underneath.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) SystemNavigator.pop();
      },
      child: Material(
        color: c.bg,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: SfCard(spacing: 12, children: [
              Gap(spacing: 6, [
                Text('$appName is locked', style: Theme.of(context).textTheme.titleMedium?.copyWith(color: c.ink)),
                Text("Unlock with your fingerprint, face or the phone's PIN.", style: SfText.sub.copyWith(color: c.muted)),
                if (_message != null) Text(_message!, style: SfText.sub.copyWith(color: c.bad)),
              ]),
              PrimaryButton(_busy ? 'Waiting...' : 'Unlock', enabled: !_busy, onPressed: _unlock),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Light, dark or the phone's choice.
class AppearanceSection extends StatelessWidget {
  const AppearanceSection({super.key, required this.choice, required this.onChoose});
  final ThemeChoice choice;
  final ValueChanged<ThemeChoice> onChoose;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Gap(spacing: 10, [
      const SectionBar('Appearance', SfHue.pink),
      SfList(children: [
        for (final t in ThemeChoice.values)
          SfListRow(
            title: t.label,
            onTap: () => onChoose(t),
            icon: SfIcons.bulb,
            hue: t == choice ? SfHue.pink : SfHue.slate,
            trailing: t == choice ? Text('Selected', style: SfText.sub.copyWith(color: c.accent)) : null,
          ),
      ]),
    ]);
  }
}

/// Settings > Alerts. Off by default. Turning it on: notification permission (Android 13+), then
/// the router password for background checks (from the saved password with fingerprint, or
/// typed), kept as a second encrypted copy that opens without fingerprint (owner's choice).
class AlertsSection extends StatefulWidget {
  const AlertsSection({super.key, required this.container, required this.profile, required this.savedPassword});
  final AppContainer container;
  final RouterProfile profile;
  final SavedPassword savedPassword;
  @override
  State<AlertsSection> createState() => _AlertsSectionState();
}

class _AlertsSectionState extends State<AlertsSection> {
  bool _enabledHere = false, _otherRouter = false, _askPassword = false, _hasSaved = false;
  final _typed = TextEditingController();
  String? _message;

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void didUpdateWidget(AlertsSection old) {
    super.didUpdateWidget(old);
    if (old.profile.id != widget.profile.id) _read();
  }

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    String? id;
    try {
      id = widget.container.alertSettings.profileId();
    } catch (_) {}
    var saved = false;
    try {
      saved = await widget.savedPassword.has() && widget.savedPassword.usable;
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _enabledHere = id == widget.profile.id;
      _otherRouter = id != null && id != widget.profile.id;
      _hasSaved = saved;
    });
  }

  Future<void> _finishEnable(String password) async {
    final c = widget.container;
    try {
      await c.backgroundSecrets.save(widget.profile.id, SecretKind.routerBackground, password);
      await c.alertSettings.enable(widget.profile.id);
      await AlertNotifier.ensureChannel();
      await AlertScheduler.start();
      if (!mounted) return;
      setState(() {
        _enabledHere = true;
        _otherRouter = false;
        _askPassword = false;
        _message = 'Alerts are on. The first check only learns what is on your network.';
      });
    } catch (e) {
      if (mounted) setState(() => _message = 'Could not turn alerts on (${e.runtimeType}).');
    }
  }

  Future<void> _disable() async {
    final c = widget.container;
    try {
      await AlertScheduler.stop();
    } catch (_) {}
    try {
      await c.alertSettings.disable();
    } catch (_) {}
    try {
      await c.backgroundSecrets.delete(widget.profile.id, SecretKind.routerBackground);
    } catch (_) {}
    if (mounted) {
      setState(() {
        _enabledHere = false;
        _message = null;
      });
    }
  }

  Future<void> _toggle(bool on) async {
    setState(() => _message = null);
    if (!on) return _disable();
    if (!await AlertNotifier.canNotify() && !await AlertNotifier.requestPermission()) {
      if (mounted) setState(() => _message = 'Alerts need permission to show notifications.');
      return;
    }
    if (mounted) setState(() => _askPassword = true);
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return Gap(spacing: 10, [
      SfList(children: [
        SwitchRow(
          title: 'Alerts',
          subtitle: _enabledHere
              ? 'On: new devices and internet outages'
              : _otherRouter
                  ? 'On for another router; turning on here moves them'
                  : 'Off',
          checked: _enabledHere,
          onToggle: _toggle,
        ),
      ]),
      if (_askPassword && !_enabledHere)
        SfCard(spacing: 10, children: [
          Text('Router password for alerts', style: Theme.of(context).textTheme.titleMedium?.copyWith(color: c.ink)),
          Text(
              'Checks run without you, so they need the password without your fingerprint. The app keeps a second copy, '
              "encrypted with a key in the phone's secure hardware. Turning alerts off deletes it.",
              style: SfText.sub.copyWith(color: c.muted)),
          if (_hasSaved)
            PrimaryButton('Use the saved password', onPressed: () async {
              final r = await widget.savedPassword.load();
              switch (r) {
                case SavedPasswordValue(:final secret):
                  await _finishEnable(secret);
                case SavedPasswordMessage(:final text):
                  if (mounted) setState(() => _message = text);
                case SavedPasswordCancelled():
                  break;
              }
            }),
          SfField(controller: _typed, label: 'Router password', secret: true, onChanged: (_) => setState(() {})),
          GhostButton('Turn alerts on', enabled: _typed.text.isNotEmpty, onPressed: () {
            final pw = _typed.text;
            _typed.clear();
            _finishEnable(pw);
          }),
          GhostButton('Cancel',
              onPressed: () => setState(() {
                    _askPassword = false;
                    _typed.clear();
                  })),
        ]),
      if (_message != null) Text(_message!, style: SfText.sub.copyWith(color: c.muted)),
      const Note("Checked about every 15 minutes, only while this phone is on the router's Wi-Fi, using the router's home address. "
          'Android may delay checks to save battery. A wrong password is not reported; the check just skips.'),
    ]);
  }
}

String _timeText(int ms) {
  final t = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

/// Changes made from this app, newest first. Kept only on this phone.
class ActivityScreen extends StatelessWidget {
  const ActivityScreen({super.key, required this.store});
  final ActivityStore store;
  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    return ListenableBuilder(
      listenable: store.store,
      builder: (context, _) => FutureBuilder<List<ActivityEntry>>(
        future: store.entries(),
        builder: (context, snap) {
          final entries = snap.data ?? const <ActivityEntry>[];
          return PageScroll(spacing: 10, children: [
            PageHero(
                icon: SfIcons.chart,
                hue: SfHue.blue,
                title: 'Activity',
                kicker: 'This phone',
                summary: 'Changes made from this app, newest first. Kept only on this phone.'),
            if (entries.isEmpty)
              const Note('No changes made from the app yet.')
            else
              SfList(children: [
                for (final e in entries)
                  Builder(builder: (context) {
                    final ok = e.result == 'Saved';
                    final failed = e.result.startsWith('Failed');
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        HueTile(
                            icon: ok
                                ? SfIcons.check
                                : failed
                                    ? SfIcons.ban
                                    : SfIcons.arrows,
                            hue: ok
                                ? SfHue.iris
                                : failed
                                    ? SfHue.red
                                    : SfHue.orange,
                            size: 34,
                            round: true),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Gap(spacing: 3, [
                            Row(children: [
                              Expanded(
                                  child: Text(e.title, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: c.ink))),
                              Pill(ok ? 'Saved' : (failed ? 'Failed' : 'Undone'),
                                  tone: ok ? PillTone.ok : (failed ? PillTone.bad : PillTone.warn)),
                            ]),
                            Text('${e.router} · ${_timeText(e.time)}', style: SfText.sub.copyWith(color: c.muted)),
                            for (final line in e.lines) Text(line, style: SfText.mono.copyWith(color: c.muted)),
                            if (!ok) Text(e.result, style: SfText.sub.copyWith(color: c.muted)),
                          ]),
                        ),
                      ]),
                    );
                  }),
              ]),
            if (entries.isNotEmpty) GhostButton('Clear the activity log', onPressed: store.clear),
            const SizedBox(height: 12),
          ]);
        },
      ),
    );
  }
}

/// The last device list seen on each saved router.
class AllDevicesScreen extends StatefulWidget {
  const AllDevicesScreen({super.key, required this.store});
  final DeviceCacheStore store;
  @override
  State<AllDevicesScreen> createState() => _AllDevicesScreenState();
}

class _AllDevicesScreenState extends State<AllDevicesScreen> {
  final _q = TextEditingController();
  Map<String, CachedRouterDevices> _cache = const {};
  MakerTable? _makers;

  @override
  void initState() {
    super.initState();
    widget.store.read().then((v) {
      if (mounted) setState(() => _cache = v);
    });
    Makers.load().then((t) {
      if (mounted) setState(() => _makers = t);
    }, onError: (_) {});
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final q = _q.text.trim();
    // Search also matches the maker (for example "Apple").
    final found = DeviceCache.search(_cache, '').where((pair) {
      final d = pair.$2;
      if (q.isEmpty) return true;
      if (DeviceCache.search({'x': CachedRouterDevices(routerName: '', time: 0, devices: [d])}, q).isNotEmpty) return true;
      return Makers.label(_makers, d.mac)?.toLowerCase().contains(q.toLowerCase()) ?? false;
    }).toList();
    return PageScroll(spacing: 10, children: [
      PageHero(
          icon: SfIcons.devices,
          hue: SfHue.violet,
          title: 'Devices on all routers',
          kicker: 'Every saved router',
          summary: "The last device list seen on each saved router. Open a router's Devices tab to update it."),
      SfField(controller: _q, label: 'Search name, address or hardware address', onChanged: (_) => setState(() {})),
      for (final r in _cache.values)
        Text('${r.routerName}: ${devicesText(r.devices.length)} · ${_timeText(r.time)}', style: SfText.sub.copyWith(color: c.muted)),
      if (found.isEmpty)
        Note(_cache.isEmpty ? 'No device lists yet.' : 'Nothing matches.')
      else
        SfList(children: [
          for (final (router, d) in found)
            Builder(builder: (context) {
              final maker = Makers.label(_makers, d.mac);
              final kind = DeviceKind.guess(d.name, maker);
              return SfListRow(
                title: d.name.trim().isEmpty ? d.mac : d.name,
                subtitle: [router, d.ip, d.mac, ?maker].where((s) => s.isNotEmpty).join(' · '),
                icon: kind.icon,
                hue: kind.hue,
                trailing: Pill(d.online ? 'Online' : 'Offline', tone: d.online ? PillTone.ok : PillTone.off),
              );
            }),
        ]),
      const SizedBox(height: 12),
    ]);
  }
}

/// Someone whose work the app uses or learned from. Shown in About and in CREDITS.md.
class Credit {
  const Credit(this.name, this.author, this.licence, this.url, this.how);
  final String name, author, licence, url, how;
}

const credits = [
  Credit('OpenWrt', 'The OpenWrt Project', 'GPL-2.0-or-later', 'https://openwrt.org',
      'The router system ZashFi talks to (ubus, rpcd, uci, fw4).'),
  Credit('LuCI', 'The OpenWrt Project and LuCI contributors', 'Apache-2.0', 'https://github.com/openwrt/luci',
      'Reference for router calls, page addresses and diagnostics (luci-rpc, access lists, menus).'),
  Credit('UnTangled', 'Krish Paul', 'GPL-2.0-or-later', 'https://github.com/bidhata/untangled',
      'The web interface ZashFi was first built around; reference for features and router calls.'),
  Credit('LuCI Mobile', 'cogwheel0 and contributors', 'GPL-3.0', 'https://github.com/cogwheel0/luci-mobile',
      'Reference for features and router calls (Wi-Fi scan, services, interfaces, capability checks).'),
  Credit('OpenWrtManager', 'hagaygo', 'GPL-3.0', 'https://github.com/hagaygo/OpenWrtManager',
      'Early inspiration for LuCI Mobile, credited by it; acknowledged here too.'),
  Credit('AdGuard Home', 'AdGuard Software Ltd', 'GPL-3.0', 'https://github.com/AdguardTeam/AdGuardHome',
      'The ad blocker ZashFi manages; API definition and server code used as the reference.'),
  Credit('AdGuard Home Manager', 'JGeek00', 'Apache-2.0', 'https://github.com/JGeek00/adguard-home-manager',
      'Reference list of AdGuard Home features and API calls.'),
  Credit('Wireshark (device maker list)', 'The Wireshark developers; data from the IEEE Registration Authority',
      'GPL-2.0-or-later', 'https://www.wireshark.org', 'Device makers by hardware address (assets/oui/makers.tsv).'),
  Credit('Flutter and Dart', 'Google and the Flutter authors', 'BSD-3-Clause', 'https://flutter.dev',
      'App framework, screens and programming language.'),
  Credit('qr_flutter', 'Luke Freeman and contributors', 'BSD-3-Clause', 'https://github.com/theyakka/qr.flutter',
      'Guest Wi-Fi QR codes.'),
  Credit('Flutter plugins (secure storage, local auth, notifications, WorkManager, home widget, share, WebView)',
      'Their authors', 'BSD-3-Clause / MIT / Apache-2.0', 'https://pub.dev',
      'Encrypted passwords, fingerprint prompt, alerts, background checks, home screen widget, sharing, router pages.'),
  Credit('Bricolage Grotesque', 'The Bricolage Grotesque Project Authors', 'OFL-1.1', 'https://github.com/ateliertriay/bricolage',
      'Heading font.'),
  Credit('IBM Plex Sans and Mono', 'IBM Corp.', 'OFL-1.1', 'https://github.com/IBM/plex', 'Text and number fonts.'),
];

/// About: licence and credits (GPL-3.0). Works in demo; no router needed.
class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  Future<void> _open(BuildContext context, String url) async {
    if (await NativeBridge.openUrl(url)) return;
    await Clipboard.setData(ClipboardData(text: url));
    if (context.mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text('Link copied: $url')));
  }

  @override
  Widget build(BuildContext context) {
    const hues = [SfHue.blue, SfHue.violet, SfHue.pink, SfHue.steel, SfHue.orange, SfHue.iris];
    return PageScroll(spacing: 10, children: [
      PageHero(
          icon: SfIcons.routerLive,
          hue: SfHue.iris,
          title: appName,
          kicker: 'Free software · GPL-3.0',
          summary: 'A free app for managing OpenWrt routers with LuCI, and AdGuard Home. Free software under the GNU General Public '
              'License version 3: you may use, study, share and change it under the same licence.'),
      SfList(children: [
        SfListRow(
            title: 'Licence',
            subtitle: 'GNU GPL version 3',
            icon: SfIcons.lock,
            hue: SfHue.blue,
            onTap: () => _open(context, 'https://www.gnu.org/licenses/gpl-3.0.html')),
      ]),
      const SectionBar('Credits', SfHue.violet),
      SfList(children: [
        for (final (i, cr) in credits.indexed)
          SfListRow(
              title: cr.name,
              subtitle: '${cr.author} · ${cr.licence}\n${cr.how}',
              icon: SfIcons.bulb,
              hue: hues[i % hues.length],
              onTap: () => _open(context, cr.url)),
      ]),
      const Note('Names of other projects belong to their owners and only say what $appName works with. '
          '$appName is not affiliated with them.'),
      const SizedBox(height: 12),
    ]);
  }
}

