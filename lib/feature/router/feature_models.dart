import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../ui/theme/tokens.dart';
import '../home/home_models.dart';
import 'bandwidth_meter.dart';
import 'phase3.dart';
import 'router_changes.dart';
import 'router_reader.dart';

/// A small label with a colour, as the mock's `.pill`.
class ViewPill {
  const ViewPill(this.text, this.tone);
  final String text;
  final PillTone tone;
  @override
  bool operator ==(Object o) => o is ViewPill && o.text == text && o.tone == tone;
  @override
  int get hashCode => Object.hash(text, tone);
  @override
  String toString() => 'ViewPill($text, $tone)';
}

/// One line of a feature screen: label, value, optional pill.
class ViewRow {
  const ViewRow(
    this.label, {
    this.value = '',
    this.sub,
    this.mono = false,
    this.pill,
    this.toggle,
    this.onToggle,
    this.extra,
    this.detail = false,
  });
  final String label;
  final String value;
  final String? sub;
  final bool mono;
  final ViewPill? pill;

  /// When set, the row shows a switch in this position; tapping it asks for [onToggle]'s plan.
  final bool? toggle;
  final PlanResult Function()? onToggle;

  /// A second action on the row, such as "Remove".
  final RowAction? extra;

  /// Technical detail: folded under "Details" in its card so the main rows stay short.
  final bool detail;

  ViewRow copyWith({String? label, String? value, String? sub, bool? detail, ViewPill? pill}) => ViewRow(
        label ?? this.label,
        value: value ?? this.value,
        sub: sub ?? this.sub,
        mono: mono,
        pill: pill ?? this.pill,
        toggle: toggle,
        onToggle: onToggle,
        extra: extra,
        detail: detail ?? this.detail,
      );

  @override
  String toString() => 'ViewRow($label, $value, sub=$sub, pill=$pill)';
}

/// A button-like action that produces a change plan (shown for confirmation before anything is sent).
class RowAction {
  const RowAction(this.label, this.build);
  final String label;
  final PlanResult Function() build;
}

/// What a device picker fills in: the device's hardware address or its IP address.
enum PickKind { deviceMac, deviceIp }

class FormField {
  const FormField(
    this.key,
    this.label, {
    this.initial = '',
    this.numeric = false,
    this.hint,
    this.secret = false,
    this.pick,
    this.choices = const [],
    this.multi = false,
  });
  final String key, label, initial;
  final bool numeric;
  final String? hint;

  /// Masked while typing (a password). Never pre-filled from the router.
  final bool secret;

  /// Offer the router's device list to fill this field.
  final PickKind? pick;

  /// Tappable answers; with [multi], several can be chosen (joined by spaces).
  final List<String> choices;
  final bool multi;
}

/// A short form on a feature screen (for example "Open a port"). [build] gets the typed values by key.
class FeatureForm {
  const FeatureForm(this.title, this.fields, this.submitLabel, this.build);
  final String title;
  final List<FormField> fields;
  final String submitLabel;
  final PlanResult Function(Map<String, String>) build;
}

/// A titled group of rows. [form] is the change for exactly this group.
class ViewSection {
  const ViewSection(this.heading, this.rows, {this.emptyText, this.form, this.moreForms = const []});
  final String heading;
  final List<ViewRow> rows;
  final String? emptyText;
  final FeatureForm? form;
  final List<FeatureForm> moreForms;

  ViewSection copyWith({List<ViewRow>? rows, String? heading}) =>
      ViewSection(heading ?? this.heading, rows ?? this.rows, emptyText: emptyText, form: form, moreForms: moreForms);
}

/// Everything one native feature screen shows. Built by pure functions in FeatureMappers.
class FeatureView {
  const FeatureView({
    required this.summary,
    this.pill,
    this.sections = const [],
    this.note,
    this.forms = const [],
    this.network,
    this.bandwidth,
    this.wifiNetworks = const [],
    this.services = const [],
    this.combinedTraffic,
    this.deviceTotals = const {},
    this.portTraffic = const {},
    this.internetPort,
  });
  final String summary;
  final ViewPill? pill;
  final List<ViewSection> sections;
  final String? note;

  /// Changes not tied to one section. Hidden in demo mode.
  final List<FeatureForm> forms;
  final NetworkPicture? network;
  final BandwidthPicture? bandwidth;
  final List<WifiNetworkDetail> wifiNetworks;
  final List<RouterService> services;
  final Map<String, double>? combinedTraffic;
  final Map<String, int> deviceTotals;
  final Map<String, Rates?> portTraffic;
  final String? internetPort;

  FeatureView copyWith({
    String? summary,
    ViewPill? pill,
    List<ViewSection>? sections,
    String? note,
    List<FeatureForm>? forms,
    List<WifiNetworkDetail>? wifiNetworks,
    List<RouterService>? services,
    Map<String, double>? combinedTraffic,
    Map<String, int>? deviceTotals,
  }) =>
      FeatureView(
        summary: summary ?? this.summary,
        pill: pill ?? this.pill,
        sections: sections ?? this.sections,
        note: note ?? this.note,
        forms: forms ?? this.forms,
        network: network,
        bandwidth: bandwidth,
        wifiNetworks: wifiNetworks ?? this.wifiNetworks,
        services: services ?? this.services,
        combinedTraffic: combinedTraffic ?? this.combinedTraffic,
        deviceTotals: deviceTotals ?? this.deviceTotals,
        portTraffic: portTraffic,
        internetPort: internetPort,
      );
}

class WifiNetworkDetail {
  const WifiNetworkDetail(
      {required this.key,
      required this.name,
      required this.band,
      required this.view,
      this.channel = '',
      this.security = '',
      this.enabled,
      this.macfilter,
      this.maclist = const []});
  final WifiNetworkKey key;
  final String name, band;
  final FeatureView view;
  final String channel, security;
  final bool? enabled;

  /// Who may join (wireless `macfilter` and `maclist`).
  final String? macfilter;
  final List<String> maclist;
}

class RouterService {
  const RouterService(this.name, this.start, this.enabled, this.running);
  final String name;
  final int start;
  final bool enabled;
  final bool? running;
}

/// What a network port is for.
enum PortKind { internet, lan, wireless, bridge, other }

/// One port or network device of the router (`luci-rpc getNetworkDevices`).
class NetPort {
  const NetPort(
      {required this.name,
      required this.kind,
      required this.connected,
      required this.speedMbps,
      required this.duplex,
      required this.rxBytes,
      required this.txBytes});
  final String name;
  final PortKind kind;

  /// Cable plugged in / link up (`link.carrier`).
  final bool connected;

  /// Link speed in Mb/s; null when unknown or virtual.
  final int? speedMbps;
  final String? duplex;
  final int rxBytes, txBytes;
}

/// One logical network (`network.interface dump`): lan, wan, a VPN...
class NetLink {
  const NetLink(
      {required this.name,
      required this.protocol,
      required this.up,
      required this.device,
      required this.address,
      required this.rxBytes,
      required this.txBytes,
      required this.uptimeSec});
  final String name, protocol;
  final bool up;
  final String? device, address;
  final int? rxBytes, txBytes, uptimeSec;
}

class NetworkPicture {
  const NetworkPicture(this.links, this.ports);
  final List<NetLink> links;
  final List<NetPort> ports;
}

/// The six screen states the blueprint requires (plus session expired).
sealed class LoadState<T> {
  const LoadState();
}

class Loading<T> extends LoadState<T> {
  const Loading();
}

class Loaded<T> extends LoadState<T> {
  const Loaded(this.value);
  final T value;
}

class DemoData<T> extends LoadState<T> {
  const DemoData(this.value);
  final T value;
}

class NotInstalled<T> extends LoadState<T> {
  const NotInstalled();
}

class NotPermitted<T> extends LoadState<T> {
  const NotPermitted();
}

class Unreachable<T> extends LoadState<T> {
  const Unreachable();
}

class SessionExpired<T> extends LoadState<T> {
  const SessionExpired();
}

/// Lets a poll loop stop when the screen leaves.
class CancelToken {
  bool _cancelled = false;
  bool get isCancelled => _cancelled;
  void cancel() => _cancelled = true;
}

/// Holds one native screen's data. Reads only while the screen is visible ([pollWhileActive]
/// stops when its token is cancelled). In demo mode it never touches the network.
class LoadHolder<T> {
  LoadHolder(this._load, {T? demo, this.refresh = Duration.zero}) : _demo = demo;

  final Future<T> Function() _load;
  T? _demo;
  final Duration refresh;

  final ValueNotifier<LoadState<T>> state = ValueNotifier(Loading<T>());
  Future<void>? _inFlight;

  Future<void> reload() {
    // One read at a time, like the Kotlin mutex: a second caller waits for the current one, then reads again.
    final previous = _inFlight;
    final next = () async {
      if (previous != null) {
        try {
          await previous;
        } catch (_) {}
      }
      await _readOnce();
    }();
    _inFlight = next;
    return next;
  }

  final Stopwatch _sinceRead = Stopwatch();

  Future<void> _readOnce() async {
    _sinceRead
      ..reset()
      ..start();
    final demo = _demo;
    if (demo != null) {
      state.value = DemoData(demo);
      return;
    }
    try {
      state.value = Loaded(await _load());
    } on FeatureLoadException catch (e) {
      state.value = switch (e) {
        FeatureSessionExpired() => SessionExpired<T>(),
        FeatureNotPermitted() => NotPermitted<T>(),
        FeatureNotInstalled() => NotInstalled<T>(),
        FeatureUnreachable() => Unreachable<T>(),
      };
    }
  }

  /// One read, then (for live screens) a read every [refresh] while the screen stays visible.
  Future<void> pollWhileActive(CancelToken token) async {
    await reload();
    if (refresh <= Duration.zero || _demo != null) return;
    while (!token.isCancelled && (state.value is Loaded || state.value is Unreachable)) {
      // Count the period from when the last read started, so a slow read does not stretch it.
      final wait = refresh - _sinceRead.elapsed;
      await Future<void>.delayed(wait < const Duration(milliseconds: 100) ? const Duration(milliseconds: 100) : wait);
      if (token.isCancelled) return;
      // Two visible widgets can poll the same holder (the Devices tree and its desk): read once per period.
      if (_sinceRead.elapsed < refresh * 0.75) continue;
      await reload();
    }
  }

  void updateDemo(T Function(T) update) {
    final old = _demo;
    if (old == null) return;
    final value = update(old);
    _demo = value;
    state.value = DemoData(value);
  }

  bool get isDemo => _demo != null;

  void dispose() => state.dispose();
}

/// Runs [body] repeatedly while [token] is live; helper for live screens.
Future<void> repeatWhile(CancelToken token, Duration every, Future<void> Function() body) async {
  while (!token.isCancelled) {
    await body();
    if (token.isCancelled) return;
    await Future<void>.delayed(every);
  }
}
