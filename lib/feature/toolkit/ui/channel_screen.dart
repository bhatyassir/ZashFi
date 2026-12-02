import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../../core/util/json.dart';
import '../../../ui/components/sf_components.dart';
import '../../../ui/icons/sf_icons.dart';
import '../../../ui/theme/theme.dart';
import '../../router/router_changes.dart';
import '../../router/router_reader.dart';
import '../../router/wifi_radio.dart';
import '../channel_advisor.dart';

/// Scans the air from each radio and suggests the quietest channel, with a one-tap switch that
/// goes through the usual confirm-and-undo path.
class ChannelScreen extends StatefulWidget {
  const ChannelScreen({super.key, required this.reader, required this.onPlan});

  /// Null in the demo: sample neighbours, nothing sent.
  final RouterReader? reader;
  final String? Function(PlanResult)? onPlan;

  @override
  State<ChannelScreen> createState() => _ChannelScreenState();
}

class _ChannelScreenState extends State<ChannelScreen> {
  List<ChannelAdvice>? advice;
  String? problem;
  bool busy = false;
  final Map<String, String> messages = {};

  @override
  void initState() {
    super.initState();
    _scan();
  }

  Future<void> _scan() async {
    setState(() {
      busy = true;
      problem = null;
      messages.clear();
    });
    List<ChannelAdvice>? found;
    String? failure;
    try {
      found = await _load();
    } on FeatureNotPermitted {
      failure = 'The router does not allow scanning (needs the rpcd iwinfo module and permission).';
    } on FeatureUnreachable {
      failure = "Can't reach the router. Check that this phone is on its Wi-Fi or VPN.";
    } on FeatureLoadException {
      failure = 'Scanning is not available on this router.';
    } catch (e) {
      failure = 'Scan failed (${e.runtimeType}).';
    }
    if (!mounted) return;
    setState(() {
      advice = found;
      problem = failure;
      busy = false;
    });
  }

  Future<List<ChannelAdvice>> _load() async {
    final reader = widget.reader;
    if (reader == null) return _demoAdvice();
    final wifi = await reader.required('luci-rpc', 'getWirelessDevices', const {}, true);
    final ids = wifi.keys.where(WifiRadio.isRadioName).toList();
    final freq = <String, JsonMap?>{};
    for (final id in ids) {
      freq[id] = await reader.optional('iwinfo', 'freqlist', {'device': id});
    }
    final radios = WifiRadio.radioInfos(wifi, freq, const {});
    final out = <ChannelAdvice>[];
    for (final r in radios) {
      final scan = WifiRadio.parseScan(await reader.required('iwinfo', 'scan', {'device': r.id}));
      final a = ChannelAdvisor.advise(r, scan);
      if (a != null) out.add(a);
    }
    return out;
  }

  void _apply(ChannelAdvice a) {
    final submit = widget.onPlan;
    if (submit == null) {
      setState(() => messages[a.radio.id] = 'Demo: nothing is sent.');
      return;
    }
    final m = submit(a.plan());
    setState(() => m == null ? messages.remove(a.radio.id) : messages[a.radio.id] = m);
  }

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final list = advice;
    return ColoredBox(
      color: c.bg,
      child: RefreshIndicator(
        onRefresh: _scan,
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 28), children: [
          PageHero(
            icon: SfIcons.wifi,
            hue: SfHue.teal,
            title: 'Best Wi-Fi channel',
            kicker: 'Wi-Fi',
            summary: 'The router listens for the Wi-Fi networks around you and finds the channel with the least '
                'competition. Fewer neighbours on your channel means faster, steadier Wi-Fi.',
          ),
          const SizedBox(height: 12),
          if (busy) const Padding(padding: EdgeInsets.all(32), child: LoadingView('Listening for nearby networks...')),
          if (!busy && problem != null) SfCard(spacing: 10, children: [
            Text(problem!, style: SfText.sub.copyWith(color: c.bad)),
            GhostButton('Try again', onPressed: _scan),
          ]),
          if (!busy && list != null && list.isEmpty)
            const Note('This router has no Wi-Fi radios with channels to choose from.'),
          if (!busy && list != null)
            for (final a in list) ...[
              _RadioAdvice(advice: a, message: messages[a.radio.id], onApply: () => _apply(a)),
              const SizedBox(height: 12),
            ],
          if (!busy && list != null && list.isNotEmpty) ...[
            GhostButton('Scan again', onPressed: _scan),
            const SizedBox(height: 12),
            const Note('Neighbours change through the day. If Wi-Fi feels slow in the evening, scan again then. '
                'Changing channel restarts Wi-Fi on that band for a few seconds, and the router undoes it by '
                'itself if the app loses contact.'),
          ],
        ]),
      ),
    );
  }

  static List<ChannelAdvice> _demoAdvice() {
    final scan24 = WifiRadio.parseScan(jsonDecode(_demo24) as JsonMap);
    final scan5 = WifiRadio.parseScan(jsonDecode(_demo5) as JsonMap);
    const r24 = RadioInfo(
        id: 'radio0', band: '2g', channel: '6', htmode: 'HE20', country: 'IN', txpower: null, htmodes: ['HE20', 'HE40'],
        channels: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13], powers: []);
    const r5 = RadioInfo(
        id: 'radio1', band: '5g', channel: 'auto', htmode: 'HE80', country: 'IN', txpower: null, htmodes: ['HE20', 'HE40', 'HE80'],
        channels: [36, 40, 44, 48, 52, 56, 60, 64, 149, 153, 157, 161], powers: []);
    return [ChannelAdvisor.advise(r24, scan24)!, ChannelAdvisor.advise(r5, scan5)!];
  }

  static const _demo24 = '{"results":['
      '{"ssid":"Sharma Home","bssid":"02:00:00:00:00:01","channel":6,"signal":-48},'
      '{"ssid":"JioFiber-7H2","bssid":"02:00:00:00:00:02","channel":6,"signal":-61},'
      '{"ssid":"Airtel_Xstream","bssid":"02:00:00:00:00:03","channel":1,"signal":-70},'
      '{"ssid":"TP-Link_5A1C","bssid":"02:00:00:00:00:04","channel":4,"signal":-77},'
      '{"ssid":"Office","bssid":"02:00:00:00:00:05","channel":6,"signal":-83}]}';
  static const _demo5 = '{"results":['
      '{"ssid":"Sharma Home 5G","bssid":"02:00:00:00:01:01","channel":36,"signal":-58},'
      '{"ssid":"JioFiber-7H2-5G","bssid":"02:00:00:00:01:02","channel":44,"signal":-66},'
      '{"ssid":"Office-5","bssid":"02:00:00:00:01:03","channel":149,"signal":-80}]}';
}

class _RadioAdvice extends StatelessWidget {
  const _RadioAdvice({required this.advice, required this.message, required this.onApply});
  final ChannelAdvice advice;
  final String? message;
  final VoidCallback onApply;

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final a = advice;
    final band = WifiRadio.bandLabel(a.radio.band);
    final current = a.onAuto ? 'Auto' : 'Channel ${a.radio.channel}';
    final showSwitch = a.worthChanging && a.networksHeard > 0;
    return SfCard(spacing: 12, children: [
      Row(children: [
        Expanded(child: Text(band, style: Theme.of(context).textTheme.titleMedium?.copyWith(color: c.ink))),
        Pill('Now: $current', tone: PillTone.off),
      ]),
      Text(a.headline, style: SfText.sub.copyWith(color: c.ink)),
      SizedBox(height: 120, child: _ChannelBars(advice: a)),
      Wrap(spacing: 12, runSpacing: 4, children: [
        _Key(color: SfHue.green.colors(c).$1, label: 'Suggested'),
        _Key(color: c.ink, label: 'Yours now', outline: true),
        Text('${a.networksHeard} network${a.networksHeard == 1 ? '' : 's'} heard', style: SfText.sub.copyWith(color: c.muted)),
      ]),
      if (a.best.dfs && showSwitch)
        const Note('This is a radar (DFS) channel: after switching, Wi-Fi on this band takes about a minute to '
            'come back while the router checks for radar.'),
      if (a.onAuto && showSwitch)
        Text('Auto picks a channel when the router starts and may not move later. Fixing it to channel '
            '${a.best.channel} keeps you off the busy ones.',
            style: SfText.sub.copyWith(color: c.muted)),
      if (showSwitch) PrimaryButton('Switch to channel ${a.best.channel}', onPressed: onApply),
      if (message != null) Text(message!, style: SfText.sub.copyWith(color: c.bad)),
    ]);
  }
}

class _Key extends StatelessWidget {
  const _Key({required this.color, required this.label, this.outline = false});
  final Color color;
  final String label;
  final bool outline;
  @override
  Widget build(BuildContext context) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: outline ? null : color,
            border: outline ? Border.all(color: color, width: 1.5) : null,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        const SizedBox(width: 5),
        Text(label, style: SfText.sub.copyWith(color: SfTheme.of(context).muted)),
      ]);
}

/// One bar per channel: taller = busier. The suggestion is green, the current channel outlined.
class _ChannelBars extends StatelessWidget {
  const _ChannelBars({required this.advice});
  final ChannelAdvice advice;

  @override
  Widget build(BuildContext context) {
    final c = SfTheme.of(context);
    final scores = advice.scores;
    final top = scores.fold<double>(1, (m, s) => s.load > m ? s.load : m);
    final (good, _) = SfHue.green.colors(c);
    final (busy, _) = SfHue.orange.colors(c);
    final current = advice.current?.channel;
    return LayoutBuilder(builder: (context, box) {
      final labelEvery = scores.length > 14 ? 2 : 1;
      return Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        for (final (i, s) in scores.indexed)
          Expanded(
            child: Semantics(
              label: 'Channel ${s.channel}: ${s.busy.label}',
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                  Container(
                    height: 6 + 84 * (s.load / top),
                    decoration: BoxDecoration(
                      color: s.channel == advice.best.channel
                          ? good
                          : Color.lerp(c.line, busy, (s.load / 6).clamp(0, 1).toDouble()),
                      border: s.channel == current ? Border.all(color: c.ink, width: 2) : null,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                  const SizedBox(height: 4),
                  SizedBox(
                    height: 14,
                    child: i % labelEvery == 0
                        ? FittedBox(child: Text('${s.channel}', style: SfText.mono.copyWith(color: c.muted, fontSize: 11)))
                        : null,
                  ),
                ]),
              ),
            ),
          ),
      ]);
    });
  }
}
