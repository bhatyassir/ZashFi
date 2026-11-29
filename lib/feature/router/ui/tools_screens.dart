import 'dart:convert';

import 'package:material_ui/material_ui.dart' hide FormField;
import 'package:qr_flutter/qr_flutter.dart';

import '../../../core/platform/native_bridge.dart';
import '../../../core/util/json.dart';
import '../../../ui/components/sf_components.dart';
import '../../../ui/icons/sf_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../guestqr/guest_qr.dart';
import '../diagnostics.dart';
import '../router_changes.dart';
import '../router_reader.dart';
import '../wifi_radio.dart';

/// What a diagnostics run returned.
sealed class DiagResult {
  const DiagResult();
}

class DiagOutput extends DiagResult {
  const DiagOutput(this.text, this.ok);
  final String text;
  final bool ok;
}

class DiagNotPermitted extends DiagResult {
  const DiagNotPermitted();
}

class DiagFailed extends DiagResult {
  const DiagFailed(this.message);
  final String message;
}

/// Runs a diagnostic on the router with the read-only allowlist (or sample output in demo).
Future<DiagResult> runDiagnostic(RouterReader? reader, DiagnosticsTool tool, String host) async {
  if (reader == null) return DiagOutput(Diagnostics.demoOutput(tool, host), true);
  final commands = Diagnostics.commandsFor(tool, host);
  if (commands == null) return const DiagFailed('Type a host name like openwrt.org or an address like 1.1.1.1.');
  try {
    final r = await reader.execFirst(commands);
    if (r == null) return const DiagNotPermitted();
    final text = (r.stdout + (r.stderr.trim().isNotEmpty ? '\n${r.stderr}' : '')).trim();
    return DiagOutput(text.isEmpty ? '(no output)' : text, r.code == 0);
  } on FeatureLoadException {
    return const DiagFailed("Can't reach the router. Check that this phone is on its Wi-Fi or VPN.");
  } catch (e) {
    return DiagFailed('Could not run it (${e.runtimeType}).');
  }
}

/// Ping, trace route and DNS lookup from the router itself. Read-only: nothing is changed.
class DiagnosticsScreen extends StatefulWidget {
  const DiagnosticsScreen({super.key, required this.run});
  final Future<DiagResult> Function(DiagnosticsTool, String) run;
  @override
  State<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends State<DiagnosticsScreen> {
  final _host = TextEditingController(text: 'openwrt.org');
  DiagnosticsTool? _busy;
  (DiagnosticsTool, DiagResult)? _result;

  @override
  void dispose() {
    _host.dispose();
    super.dispose();
  }

  Future<void> _start(DiagnosticsTool t) async {
    setState(() => _busy = t);
    final r = await widget.run(t, _host.text.trim());
    if (mounted) {
      setState(() {
        _result = (t, r);
        _busy = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final host = _host.text;
    final valid = Diagnostics.isSafeHost(host.trim());
    final result = _result;
    return ColoredBox(
      color: c.bg,
      child: ListView(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8), children: [
        PageHero(
            icon: SfIcons.tools,
            hue: SfHue.orange,
            title: 'Diagnostics',
            kicker: 'Tools',
            summary: 'Tests run on the router itself, so they show what the router sees.'),
        const SizedBox(height: 10),
        SfCard(spacing: 10, children: [
          TextField(
            controller: _host,
            keyboardType: TextInputType.url,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Host name or address',
              border: const OutlineInputBorder(),
              errorText: host.trim().isNotEmpty && !valid ? 'Letters, numbers, dots and hyphens only.' : null,
            ),
          ),
          Row(children: [
            for (final (i, t) in DiagnosticsTool.values.indexed) ...[
              if (i > 0) const SizedBox(width: 8),
              Expanded(child: _toolTile(context, t, _busy == null && valid)),
            ],
          ]),
        ]),
        if (_busy == DiagnosticsTool.traceroute) ...[const SizedBox(height: 10), const Note('Trace route can take up to 20 seconds.')],
        if (result != null) ...[
          const SizedBox(height: 10),
          SfCard(spacing: 8, children: [
            Row(children: [
              Expanded(child: Text(result.$1.label, style: Theme.of(context).textTheme.titleMedium?.copyWith(color: c.ink))),
              switch (result.$2) {
                DiagOutput(:final ok) => Pill(ok ? 'Done' : 'Problem', tone: ok ? PillTone.ok : PillTone.warn),
                DiagNotPermitted() => const Pill('Not permitted', tone: PillTone.warn),
                DiagFailed() => const Pill('Failed', tone: PillTone.bad),
              },
            ]),
            switch (result.$2) {
              DiagOutput(:final text) => SingleChildScrollView(
                  scrollDirection: Axis.horizontal, child: SelectableText(text, style: SfText.mono.copyWith(color: c.ink))),
              DiagNotPermitted() => Text(
                  "The router's access rules do not allow this test, or the tool is missing. "
                  "Installing the app's router permission file (docs/router) allows it.",
                  style: SfText.sub.copyWith(color: c.muted)),
              DiagFailed(:final message) => Text(message, style: SfText.sub.copyWith(color: c.muted)),
            },
          ]),
        ],
        const SizedBox(height: 12),
      ]),
    );
  }

  Widget _toolTile(BuildContext context, DiagnosticsTool t, bool enabled) {
    final c = SfTheme.of(context);
    final (icon, hue) = switch (t) {
      DiagnosticsTool.ping => (SfIcons.bolt, SfHue.green),
      DiagnosticsTool.traceroute => (SfIcons.link, SfHue.blue),
      DiagnosticsTool.lookup => (SfIcons.globe, SfHue.violet),
    };
    final (fg, bg) = hue.colors(c);
    return Material(
      color: enabled ? bg : c.sunk,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: enabled ? () => _start(t) : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(children: [
            SfIcon(icon, color: enabled ? fg : c.muted, size: 24),
            const SizedBox(height: 6),
            Text(_busy == t ? 'Running...' : t.label,
                textAlign: TextAlign.center,
                style: TextStyle(color: enabled ? fg : c.muted, fontWeight: FontWeight.bold, fontSize: 13)),
          ]),
        ),
      ),
    );
  }
}

const _demoScan =
    '{"results":[{"ssid":"Cafe Wi-Fi","bssid":"02:00:00:00:00:01","channel":6,"signal":-58,"encryption":{"enabled":true,"wpa":[2],"authentication":["psk"]}},{"ssid":"Library","bssid":"02:00:00:00:00:02","channel":11,"signal":-74,"encryption":{"enabled":false}}]}';

/// Extend Wi-Fi: scan for nearby networks with one radio (`iwinfo scan`, as LuCI) and join one as
/// a client. The join is a [ChangePlan] shown for confirmation and run with the router's
/// automatic undo. [reader] null = demo (sample networks, nothing sent).
class WifiScanCard extends StatefulWidget {
  const WifiScanCard({super.key, required this.reader, required this.onPlan});
  final RouterReader? reader;
  final String? Function(PlanResult)? onPlan;
  @override
  State<WifiScanCard> createState() => _WifiScanCardState();
}

class _WifiScanCardState extends State<WifiScanCard> {
  List<(String, String)> radios = const [];
  String? radio;
  List<ScanEntry>? results;
  bool busy = false;
  String? message;
  ScanEntry? chosen;
  final _password = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadRadios();
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _loadRadios() async {
    final reader = widget.reader;
    List<(String, String)> list;
    if (reader == null) {
      list = const [('radio0', '2.4 GHz'), ('radio1', '5 GHz')];
    } else {
      try {
        final wifi = await reader.required('luci-rpc', 'getWirelessDevices');
        list = WifiRadio.radioInfos(wifi, const {}, const {}).map((it) => (it.id, WifiRadio.bandLabel(it.band))).toList();
      } catch (_) {
        list = const [];
      }
    }
    if (!mounted) return;
    setState(() {
      radios = list;
      radio = list.isEmpty ? null : list.first.$1;
    });
  }

  Future<void> _scan() async {
    final r = radio;
    if (r == null) return;
    setState(() {
      busy = true;
      message = null;
      chosen = null;
    });
    List<ScanEntry>? found;
    String? problem;
    try {
      final reader = widget.reader;
      found = reader == null
          ? WifiRadio.parseScan(jsonDecode(_demoScan) as JsonMap)
          : WifiRadio.parseScan(await reader.required('iwinfo', 'scan', {'device': r}));
    } on FeatureNotPermitted {
      problem = 'The router does not allow scanning (needs the rpcd iwinfo module and permission).';
    } on FeatureUnreachable {
      problem = 'Lost the router during the scan. Try again.';
    } on FeatureLoadException {
      problem = 'Scanning is not available on this router.';
    } catch (e) {
      problem = 'Scan failed (${e.runtimeType}).';
    }
    if (!mounted) return;
    setState(() {
      results = found;
      message = problem;
      busy = false;
    });
  }

  Future<void> _join(ScanEntry b) async {
    final r = radio, submit = widget.onPlan, reader = widget.reader;
    if (r == null || submit == null) return;
    String? m;
    try {
      if (reader == null) {
        m = 'Demo: nothing is sent.';
      } else {
        final wifi = await reader.required('luci-rpc', 'getWirelessDevices');
        final fw = await reader.uci('firewall') ?? const UciConfig([]);
        final net = await reader.uci('network') ?? const UciConfig([]);
        m = submit(WifiRadio.join(r, b, _password.text, wifi, fw, net));
        if (m == null) {
          _password.clear();
          chosen = null;
        }
      }
    } catch (e) {
      m = 'Could not prepare the change (${e.runtimeType}).';
    }
    if (mounted) setState(() => message = m);
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final list = results;
    final b = chosen;
    return SfCard(spacing: 10, children: [
      Text('Find a network to join', style: Theme.of(context).textTheme.titleMedium?.copyWith(color: c.ink)),
      Text(
          "The router scans with one of its radios. Joining uses that radio, so its own Wi-Fi moves to the other network's channel.",
          style: SfText.sub.copyWith(color: c.muted)),
      if (radios.length > 1)
        Wrap(spacing: 8, children: [
          for (final (id, label) in radios)
            Pill(label,
                tone: id == radio ? PillTone.ok : PillTone.off,
                onTap: () => setState(() {
                      radio = id;
                      results = null;
                      chosen = null;
                    })),
        ]),
      PrimaryButton(busy ? 'Scanning...' : 'Scan', enabled: !busy && radio != null, onPressed: _scan),
      if (message != null) Text(message!, style: SfText.sub.copyWith(color: c.bad)),
      if (list != null)
        list.isEmpty
            ? Text('No networks found.', style: SfText.sub.copyWith(color: c.muted))
            : SfList(children: [
                for (final entry in list)
                  InkWell(
                    onTap: () => setState(() {
                      chosen = entry;
                      _password.clear();
                      message = null;
                    }),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                      child: Row(children: [
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text(entry.ssid.trim().isEmpty ? '(hidden network)' : entry.ssid,
                                style: TextStyle(color: c.ink, fontWeight: FontWeight.w600)),
                            Text('${entry.security} · channel ${entry.channel ?? '?'}', style: SfText.sub.copyWith(color: c.muted)),
                          ]),
                        ),
                        Text(entry.signal == null ? '' : '${entry.signal} dBm', style: SfText.mono.copyWith(color: c.muted)),
                      ]),
                    ),
                  ),
              ]),
      if (b != null) ...[
        Text('Join "${b.ssid}"', style: Theme.of(context).textTheme.titleSmall?.copyWith(color: c.ink)),
        if (b.encryption != 'none')
          TextField(
            controller: _password,
            obscureText: true,
            enableSuggestions: false,
            autocorrect: false,
            keyboardType: TextInputType.visiblePassword,
            decoration: InputDecoration(labelText: 'Password of "${b.ssid}"', border: const OutlineInputBorder()),
          ),
        PrimaryButton('Join', enabled: widget.onPlan != null, onPressed: () => _join(b)),
        GhostButton('Cancel',
            onPressed: () => setState(() {
                  chosen = null;
                  _password.clear();
                })),
      ],
    ]);
  }
}

/// "Share with a QR code" on the guest network screen. The guest password is read only after the
/// owner taps, kept only in this card's memory, and dropped when the card is hidden, the screen is
/// left or the app goes to the background. While shown, screenshots and the recent-apps preview
/// are blocked (FLAG_SECURE). A Dart String cannot be wiped from memory; it is simply not kept.
class GuestQrCard extends StatefulWidget {
  const GuestQrCard({super.key, required this.load});
  final Future<List<GuestCredential>> Function() load;
  @override
  State<GuestQrCard> createState() => _GuestQrCardState();
}

class _GuestQrCardState extends State<GuestQrCard> with WidgetsBindingObserver {
  List<GuestCredential>? creds;
  int index = 0;
  bool showPassword = false, busy = false;
  String? message;
  bool _secure = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) _hide();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _setSecure(false);
    super.dispose();
  }

  void _setSecure(bool on) {
    if (on == _secure) return;
    _secure = on;
    on ? NativeBridge.holdSecure() : NativeBridge.releaseSecure();
  }

  void _hide() {
    if (!mounted) return;
    setState(() {
      creds = null;
      showPassword = false;
      index = 0;
    });
    _setSecure(false);
  }

  Future<void> _show() async {
    setState(() {
      busy = true;
      message = null;
    });
    try {
      final list = await widget.load();
      if (!mounted) return;
      if (list.isEmpty) {
        setState(() => message = 'No guest network on this router yet.');
      } else {
        _setSecure(true);
        setState(() => creds = list);
      }
    } on FeatureLoadException {
      if (mounted) setState(() => message = 'Could not read the guest network. Check the connection and try again.');
    } catch (e) {
      if (mounted) setState(() => message = 'Could not read the guest network (${e.runtimeType}).');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final shown = creds;
    final title = Row(children: [
      Expanded(child: Text('Share with a QR code', style: Theme.of(context).textTheme.titleMedium?.copyWith(color: c.ink))),
      if (shown != null) const Pill('Showing', tone: PillTone.warn),
    ]);
    if (shown == null) {
      return SfCard(spacing: 10, children: [
        title,
        Text('Visitors point their phone camera at the code to join. The guest password is read from the router only when you tap.',
            style: SfText.sub.copyWith(color: c.muted)),
        if (message != null) Text(message!, style: SfText.sub.copyWith(color: c.bad)),
        PrimaryButton(busy ? 'Reading...' : 'Show QR code', enabled: !busy, onPressed: _show),
      ]);
    }
    final g = shown[index.clamp(0, shown.length - 1)];
    return SfCard(spacing: 10, children: [
      title,
      if (shown.length > 1)
        Wrap(spacing: 8, children: [
          for (final (i, cred) in shown.indexed)
            Pill(cred.band,
                tone: i == index ? PillTone.ok : PillTone.off,
                onTap: () => setState(() {
                      index = i;
                      showPassword = false;
                    })),
        ]),
      Text(g.ssid, style: Theme.of(context).textTheme.titleMedium?.copyWith(color: c.ink)),
      if (g.qrType == null)
        Text(
            'This guest network uses a security type that a QR code cannot share (enterprise or enhanced open). Visitors join it by name.',
            style: SfText.sub.copyWith(color: c.muted))
      else ...[
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 280),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              // Always black on white so cameras read it in dark mode too.
              child: QrImageView(
                data: GuestQr.payload(g),
                backgroundColor: Colors.white,
                eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: Colors.black),
                dataModuleStyle: const QrDataModuleStyle(dataModuleShape: QrDataModuleShape.square, color: Colors.black),
                padding: const EdgeInsets.all(12),
              ),
            ),
          ),
        ),
        if (g.qrType == 'nopass')
          Text('Open network: no password.', style: SfText.sub.copyWith(color: c.muted))
        else
          Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Password', style: SfText.sub.copyWith(color: c.muted)),
                Text(showPassword ? g.key ?? '' : '••••••••', style: SfText.mono.copyWith(color: c.ink)),
              ]),
            ),
            TextButton(onPressed: () => setState(() => showPassword = !showPassword), child: Text(showPassword ? 'Hide' : 'Show')),
          ]),
      ],
      Text('Screenshots are blocked while the code is shown.', style: SfText.sub.copyWith(color: c.muted)),
      GhostButton('Hide the code', onPressed: _hide),
    ]);
  }
}
