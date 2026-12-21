// A log of changes made from the app, and the last device list of every router, kept on the
// phone only (excluded from backups). Idea from LuCI Mobile's activity feed and multi-router
// client list (GPL-3.0; idea only, no code).

import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../core/util/json.dart';
import '../../core/util/kv_store.dart';
import '../../ui/theme/tokens.dart';
import '../router/router_changes.dart';

/// One change made from the app. [lines] are the confirmation's lines (passwords there are always "hidden").
class ActivityEntry {
  const ActivityEntry({required this.time, required this.router, required this.title, required this.result, required this.lines});
  final int time;
  final String router;
  final String title;
  final String result;
  final List<String> lines;

  Map<String, Object?> toJson() => {'time': time, 'router': router, 'title': title, 'result': result, 'lines': lines};

  static ActivityEntry? fromJson(Object? v) {
    final o = asObj(v);
    if (o == null) return null;
    final time = o['time'], router = o['router'], title = o['title'], result = o['result'], lines = o['lines'];
    if (time is! num || router is! String || title is! String || result is! String || lines is! List) return null;
    return ActivityEntry(time: time.toInt(), router: router, title: title, result: result, lines: lines.whereType<String>().toList());
  }
}

class ActivityLog {
  ActivityLog._();
  static const max = 200;

  static List<ActivityEntry> add(List<ActivityEntry> log, ActivityEntry e) => [e, ...log].take(max).toList();

  static ActivityEntry entry(ChangePlan plan, ChangeOutcome outcome, String router, int time) => ActivityEntry(
        time: time,
        router: router,
        title: plan.title,
        result: switch (outcome) {
          ChangeKept() => 'Saved',
          ChangeLostConnection() => 'Undone by the router (lost contact)',
          ChangeInternetNotBack() => 'Undone by the router (internet did not come back)',
          ChangeDnsNotWorking() => 'Undone by the router (name lookups stopped working)',
          ChangeFailed(:final message) => 'Failed: $message',
        },
        lines: plan.lines.map((l) {
          if (l.before.isNotBlank && l.after.isNotBlank) return '${l.label}: ${l.before} → ${l.after}';
          if (l.after.isNotBlank) return '${l.label}: ${l.after}';
          return l.label;
        }).toList(),
      );

  static String encode(List<ActivityEntry> log) => jsonEncode(log.map((e) => e.toJson()).toList());

  static List<ActivityEntry> decode(String? s) {
    if (s == null) return const [];
    try {
      return (asArr(jsonDecode(s)) ?? const []).mapNotNull(ActivityEntry.fromJson);
    } catch (_) {
      return const [];
    }
  }
}

class ActivityStore {
  ActivityStore(this.store);
  final KeyValueStore store;
  static const _key = 'activity_log';

  Future<List<ActivityEntry>> entries() async => ActivityLog.decode(store.getString(_key));
  Future<void> add(ActivityEntry e) async =>
      store.setString(_key, ActivityLog.encode(ActivityLog.add(ActivityLog.decode(store.getString(_key)), e)));
  Future<void> clear() => store.remove(_key);
}

class CachedDevice {
  const CachedDevice({required this.name, required this.ip, required this.mac, required this.online});
  final String name, ip, mac;
  final bool online;

  Map<String, Object?> toJson() => {'name': name, 'ip': ip, 'mac': mac, 'online': online};
  static CachedDevice? fromJson(Object? v) {
    final o = asObj(v);
    if (o == null || o['name'] is! String || o['ip'] is! String || o['mac'] is! String || o['online'] is! bool) return null;
    return CachedDevice(name: o['name'], ip: o['ip'], mac: o['mac'], online: o['online']);
  }
}

class CachedRouterDevices {
  const CachedRouterDevices({required this.routerName, required this.time, required this.devices});
  final String routerName;
  final int time;
  final List<CachedDevice> devices;

  Map<String, Object?> toJson() => {'routerName': routerName, 'time': time, 'devices': devices.map((d) => d.toJson()).toList()};
  static CachedRouterDevices? fromJson(Object? v) {
    final o = asObj(v);
    if (o == null || o['routerName'] is! String || o['time'] is! num) return null;
    return CachedRouterDevices(
      routerName: o['routerName'],
      time: (o['time'] as num).toInt(),
      devices: (asArr(o['devices']) ?? const []).mapNotNull(CachedDevice.fromJson),
    );
  }
}

class DeviceCache {
  DeviceCache._();

  static Map<String, CachedRouterDevices> put(
          Map<String, CachedRouterDevices> cache, String routerId, String routerName, int time, List<CachedDevice> devices) =>
      {...cache, routerId: CachedRouterDevices(routerName: routerName, time: time, devices: devices)};

  static Map<String, CachedRouterDevices> forget(Map<String, CachedRouterDevices> cache, String routerId) =>
      Map.of(cache)..remove(routerId);

  /// Router name and device, matching name, address or hardware address; all when [q] is blank.
  static List<(String, CachedDevice)> search(Map<String, CachedRouterDevices> cache, String q) {
    final t = q.trim().toLowerCase();
    final all = [
      for (final r in cache.values)
        for (final d in r.devices) (r.routerName, d)
    ].where((p) {
      final d = p.$2;
      return t.isEmpty || d.name.toLowerCase().contains(t) || d.ip.contains(q.trim()) || d.mac.toLowerCase().contains(t);
    }).toList();
    final indexed = [for (var i = 0; i < all.length; i++) (i, all[i])];
    indexed.sort((a, b) {
      final oa = a.$2.$2.online ? 0 : 1, ob = b.$2.$2.online ? 0 : 1;
      if (oa != ob) return oa.compareTo(ob);
      final c = a.$2.$2.name.toLowerCase().compareTo(b.$2.$2.name.toLowerCase());
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
    return indexed.map((e) => e.$2).toList();
  }

  static String encode(Map<String, CachedRouterDevices> cache) => jsonEncode(cache.map((k, v) => MapEntry(k, v.toJson())));

  static Map<String, CachedRouterDevices> decode(String? s) {
    if (s == null) return const {};
    try {
      final o = asObj(jsonDecode(s)) ?? const {};
      final out = <String, CachedRouterDevices>{};
      o.forEach((k, v) {
        final r = CachedRouterDevices.fromJson(v);
        if (r != null) out[k] = r;
      });
      return out;
    } catch (_) {
      return const {};
    }
  }
}

class DeviceCacheStore {
  DeviceCacheStore(this.store);
  final KeyValueStore store;
  static const _key = 'device_cache';

  Future<Map<String, CachedRouterDevices>> read() async => DeviceCache.decode(store.getString(_key));

  Future<void> put(String routerId, String routerName, List<CachedDevice> devices) async => store.setString(
      _key, DeviceCache.encode(DeviceCache.put(await read(), routerId, routerName, DateTime.now().millisecondsSinceEpoch, devices)));

  Future<void> forget(String routerId) async => store.setString(_key, DeviceCache.encode(DeviceCache.forget(await read(), routerId)));
}

/// Remembers the theme choice.
class ThemeStore {
  ThemeStore(this.store);
  final KeyValueStore store;
  static const _key = 'theme_choice';

  Future<ThemeChoice> choice() async => ThemeChoice.parse(store.getString(_key));

  /// The choice now, for the app's theme (updates on [set]).
  late final ValueNotifier<ThemeChoice> current = ValueNotifier(ThemeChoice.parse(store.getString(_key)));

  Future<void> set(ThemeChoice c) async {
    current.value = c;
    await store.setString(_key, c.name.toUpperCase());
  }
}
