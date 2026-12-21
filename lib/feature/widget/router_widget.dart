import 'dart:convert';

import 'package:home_widget/home_widget.dart';

import '../../core/util/json.dart';
import '../../core/util/kv_store.dart';

/// What the home-screen widget shows. Only a router name, three status values and a time:
/// no address, MAC, token or password.
class WidgetSnapshot {
  const WidgetSnapshot({
    required this.routerId,
    required this.routerName,
    this.internetUp,
    this.devicesOnline,
    this.adguardOn,
    required this.updatedAt,
  });
  final String routerId;
  final String routerName;
  final bool? internetUp;
  final int? devicesOnline;
  final bool? adguardOn;
  final int updatedAt;

  Map<String, Object?> toJson() => {
        'routerId': routerId,
        'routerName': routerName,
        'internetUp': internetUp,
        'devicesOnline': devicesOnline,
        'adguardOn': adguardOn,
        'updatedAt': updatedAt,
      };

  String encode() => jsonEncode(toJson());

  static WidgetSnapshot? decode(String? s) {
    if (s == null) return null;
    try {
      final o = asObj(jsonDecode(s));
      if (o == null || o['routerId'] is! String || o['routerName'] is! String || o['updatedAt'] is! num) return null;
      return WidgetSnapshot(
        routerId: o['routerId'],
        routerName: o['routerName'],
        internetUp: asBoolOrNull(o['internetUp']),
        devicesOnline: asIntOrNull(o['devicesOnline']),
        adguardOn: asBoolOrNull(o['adguardOn']),
        updatedAt: (o['updatedAt'] as num).toInt(),
      );
    } catch (_) {
      return null;
    }
  }

  /// Applies new values; another router starts from empty values.
  static WidgetSnapshot merge(WidgetSnapshot? old, String routerId, String routerName, int now,
      {bool? internetUp, int? devicesOnline, bool? adguardOn}) {
    final base = old?.routerId == routerId ? old : null;
    return WidgetSnapshot(
      routerId: routerId,
      routerName: routerName,
      internetUp: internetUp ?? base?.internetUp,
      devicesOnline: devicesOnline ?? base?.devicesOnline,
      adguardOn: adguardOn ?? base?.adguardOn,
      updatedAt: now,
    );
  }

  bool sameValues(WidgetSnapshot o) =>
      o.routerId == routerId && o.routerName == routerName && o.internetUp == internetUp &&
      o.devicesOnline == devicesOnline && o.adguardOn == adguardOn;
}

class WidgetText {
  WidgetText._();

  static List<String> lines(WidgetSnapshot? s, String emptyMessage, String Function(int) time) {
    if (s == null) return [emptyMessage];
    return [
      'Internet: ${switch (s.internetUp) { true => 'online', false => 'down', null => 'unknown' }}',
      if (s.devicesOnline != null) s.devicesOnline == 1 ? '1 device online' : '${s.devicesOnline} devices online',
      if (s.adguardOn != null) 'AdGuard: ${s.adguardOn! ? 'on' : 'off'}',
      'Updated ${time(s.updatedAt)}',
    ];
  }
}

const widgetEmptyMessage = 'Open ZashFi to show your router here.';

/// Keeps the last snapshot in app storage and pushes it to the home-screen widget (drawn by
/// the native RouterWidget provider from the text it is given).
class WidgetStore {
  WidgetStore(this.store, {this.push = true});
  final KeyValueStore store;
  final bool push;
  static const _key = 'widget_snapshot';

  Future<WidgetSnapshot?> read() async => WidgetSnapshot.decode(store.getString(_key));

  Future<void> update(String routerId, String routerName, {bool? internetUp, int? devicesOnline, bool? adguardOn}) async {
    final old = await read();
    final now = DateTime.now().millisecondsSinceEpoch;
    final merged = WidgetSnapshot.merge(old, routerId, routerName, now,
        internetUp: internetUp, devicesOnline: devicesOnline, adguardOn: adguardOn);
    // Home refreshes every few seconds: write only on a change, or at most once a minute.
    if (old == null || !merged.sameValues(old) || now - old.updatedAt >= 60000) {
      await store.setString(_key, merged.encode());
      await refreshWidget(merged);
    }
  }

  /// Forgetting a router empties the widget if it showed that router.
  Future<void> clearIf(String routerId) async {
    if ((await read())?.routerId == routerId) await store.remove(_key);
    await refreshWidget(await read());
  }

  Future<void> refreshWidget(WidgetSnapshot? s) async {
    if (!push) return;
    String time(int ms) {
      final t = DateTime.fromMillisecondsSinceEpoch(ms);
      return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    }

    try {
      await HomeWidget.saveWidgetData<String>('widget_title', s?.routerName ?? 'ZashFi');
      await HomeWidget.saveWidgetData<String>('widget_body', WidgetText.lines(s, widgetEmptyMessage, time).join('\n'));
      await HomeWidget.updateWidget(qualifiedAndroidName: 'com.shaazifi.app.RouterWidget');
    } catch (_) {
      // No widget host (tests, or a platform without widgets).
    }
  }
}
