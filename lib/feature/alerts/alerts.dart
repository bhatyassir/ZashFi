import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:workmanager/workmanager.dart';

import '../../core/session/secrets.dart';
import '../../core/util/kv_store.dart';
import '../devices/devices.dart';
import '../home/home_parsers.dart';
import '../home/home_repository.dart';
import '../router/router_reader.dart';

/// What one background check saw. [devices] maps MAC address to name.
class AlertSnapshot {
  const AlertSnapshot({required this.internetUp, required this.devices});
  final bool internetUp;
  final Map<String, String> devices;
}

/// What the app remembers between checks (kept on the phone, in app storage).
class AlertMemory {
  const AlertMemory(this.knownMacs, this.internetUp);
  final Set<String> knownMacs;
  final bool internetUp;

  String encode() => '${internetUp ? '1' : '0'}|${(knownMacs.toList()..sort()).join(',')}';

  static AlertMemory? decode(String? s) {
    if (s == null) return null;
    final i = s.indexOf('|');
    if (i < 0) return null;
    final head = s.substring(0, i);
    if (head != '0' && head != '1') return null;
    final macs = s.substring(i + 1).split(',').where((m) => m.trim().isNotEmpty).toSet();
    return AlertMemory(macs, head == '1');
  }

  @override
  bool operator ==(Object o) => o is AlertMemory && o.internetUp == internetUp && setEquals(o.knownMacs, knownMacs);
  @override
  int get hashCode => Object.hash(internetUp, knownMacs.length);
}

sealed class Alert {
  const Alert();
}

class NewDeviceAlert extends Alert {
  const NewDeviceAlert(this.mac, this.name);
  final String mac, name;
  @override
  bool operator ==(Object o) => o is NewDeviceAlert && o.mac == mac && o.name == name;
  @override
  int get hashCode => Object.hash(mac, name);
}

class NewDevicesAlert extends Alert {
  const NewDevicesAlert(this.count);
  final int count;
  @override
  bool operator ==(Object o) => o is NewDevicesAlert && o.count == count;
  @override
  int get hashCode => count;
}

class InternetDownAlert extends Alert {
  const InternetDownAlert();
}

class InternetBackAlert extends Alert {
  const InternetBackAlert();
}

/// Alert rules: new device, internet down. The first check only learns; later checks alert on changes.
class AlertRules {
  AlertRules._();
  static const maxSingleDeviceAlerts = 3;

  static (List<Alert>, AlertMemory) evaluate(AlertMemory? previous, AlertSnapshot now) {
    final memory = AlertMemory({...?previous?.knownMacs, ...now.devices.keys}, now.internetUp);
    if (previous == null) return (const [], memory);
    final alerts = <Alert>[];
    if (previous.internetUp && !now.internetUp) alerts.add(const InternetDownAlert());
    if (!previous.internetUp && now.internetUp) alerts.add(const InternetBackAlert());
    final fresh = Map.fromEntries(now.devices.entries.where((e) => !previous.knownMacs.contains(e.key)));
    if (fresh.length > maxSingleDeviceAlerts) {
      alerts.add(NewDevicesAlert(fresh.length));
    } else {
      fresh.forEach((mac, name) => alerts.add(NewDeviceAlert(mac, name)));
    }
    return (alerts, memory);
  }

  /// Notification title and text. No addresses, passwords or tokens.
  static (String, String) text(Alert alert, String routerName) => switch (alert) {
        NewDeviceAlert(:final name) => (
            'New device on $routerName',
            '${name.trim().isEmpty ? 'An unnamed device' : name} joined your network.'
          ),
        NewDevicesAlert(:final count) => ('New devices on $routerName', '$count new devices joined your network.'),
        InternetDownAlert() => ('Internet is down', '$routerName lost its internet connection.'),
        InternetBackAlert() => ('Internet is back', '$routerName is online again.'),
      };
}

/// Which router has alerts on (one at a time), and what the last check saw.
class AlertSettings {
  AlertSettings(this.store);
  final KeyValueStore store;
  static const _profileKey = 'alerts_profile_id';
  static const _memoryKey = 'alerts_memory';

  String? profileId() => store.getString(_profileKey);
  AlertMemory? memory() => AlertMemory.decode(store.getString(_memoryKey));
  Future<void> saveMemory(AlertMemory m) => store.setString(_memoryKey, m.encode());

  Future<void> enable(String profileId) async {
    await store.setString(_profileKey, profileId);
    await store.remove(_memoryKey); // The first check learns again.
  }

  Future<void> disable() async {
    await store.remove(_profileKey);
    await store.remove(_memoryKey);
  }
}

/// Schedules the background check with WorkManager every 15 minutes (the shortest interval
/// WorkManager allows), only with a network connection.
class AlertScheduler {
  AlertScheduler._();
  static const workName = 'shaazifi-alerts';
  static const taskName = 'router-alert-check';

  static Future<void> start() => Workmanager().registerPeriodicTask(
        workName,
        taskName,
        frequency: const Duration(minutes: 15),
        constraints: Constraints(networkType: NetworkType.connected),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
      );

  static Future<void> stop() => Workmanager().cancelByUniqueName(workName);
}

/// Posts alert notifications. Nothing is shown without the notification permission.
class AlertNotifier {
  AlertNotifier._();
  static const channelId = 'alerts';
  static final _plugin = FlutterLocalNotificationsPlugin();
  static bool _ready = false;

  static Future<void> ensureChannel() async {
    if (_ready) return;
    await _plugin.initialize(
      settings: const InitializationSettings(android: AndroidInitializationSettings('ic_tile_shield')),
    );
    await _plugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(const AndroidNotificationChannel(channelId, 'Router alerts',
            description: 'New devices and internet outages on your router', importance: Importance.defaultImportance));
    _ready = true;
  }

  static Future<bool> canNotify() async {
    try {
      await ensureChannel();
      return await _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.areNotificationsEnabled() ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Asks for POST_NOTIFICATIONS (Android 13+). True when notifications may be shown.
  static Future<bool> requestPermission() async {
    try {
      await ensureChannel();
      return await _plugin
              .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
              ?.requestNotificationsPermission() ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> show((String, String) text) async {
    if (!await canNotify()) return;
    try {
      await _plugin.show(
        id: (text.$1 + text.$2).hashCode & 0x7fffffff,
        title: text.$1,
        body: text.$2,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(channelId, 'Router alerts', autoCancel: true, icon: 'ic_tile_shield'),
        ),
      );
    } catch (_) {
      // Permission withdrawn between the check and the post.
    }
  }
}

/// True when the phone has a Wi-Fi interface with a private IPv4 address. Alerts poll only on
/// the router's own network, never over mobile data or the VPN address.
Future<bool> onWifi() async {
  try {
    final ifaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
    return ifaces.any((i) => (i.name.startsWith('wlan') || i.name.startsWith('wifi')) && i.addresses.isNotEmpty);
  } catch (_) {
    return false;
  }
}

/// Everything one alert check needs (built by the app container in the background isolate).
class AlertCheckDeps {
  AlertCheckDeps({
    required this.settings,
    required this.findProfile,
    required this.backgroundSecrets,
    required this.pin,
    required this.login,
    required this.logout,
    required this.caller,
    required this.updateWidget,
    this.isOnWifi = onWifi,
    this.notify = AlertNotifier.show,
    required this.stopSchedule,
  });
  final AlertSettings settings;
  final Future<({String id, String name, String address, String fingerprint})?> Function(String id) findProfile;
  final SecretStore backgroundSecrets;
  final void Function(String address, String fingerprint) pin;
  final Future<String> Function(String address, String password) login;
  final Future<void> Function(String address, String token) logout;
  final UbusCaller Function(String address, String token) caller;
  final Future<void> Function(String id, String name, bool? internetUp, int devicesOnline) updateWidget;
  final Future<bool> Function() isOnWifi;
  final Future<void> Function((String, String)) notify;
  final Future<void> Function() stopSchedule;
}

/// One background check. Runs only while the phone is on Wi-Fi, and only against the router's
/// home address (never the VPN address). Signs in with the background copy of the password,
/// reads the internet status and the device list (read-only allowlist), notifies on changes,
/// then signs out. Any failure just skips this round.
Future<void> runAlertCheck(AlertCheckDeps d) async {
  final profileId = d.settings.profileId();
  if (profileId == null) return;
  final profile = await d.findProfile(profileId);
  if (profile == null) {
    await d.settings.disable();
    await d.stopSchedule();
    return;
  }
  if (!await d.isOnWifi()) return;
  String? password;
  try {
    password = await d.backgroundSecrets.load(profileId, SecretKind.routerBackground);
  } catch (_) {}
  if (password == null) return;
  d.pin(profile.address, profile.fingerprint);
  String token;
  try {
    token = await d.login(profile.address, password);
  } catch (_) {
    return;
  }
  try {
    final reader = RouterReader(d.caller(profile.address, token));
    final previous = d.settings.memory();
    bool? wan;
    try {
      final dump = await reader.optional('network.interface', 'dump');
      wan = dump == null ? null : HomeParsers.parseWan(dump).up;
    } catch (_) {}
    DeviceList list;
    try {
      list = await loadDevices(reader);
    } catch (_) {
      return;
    }
    final devices = {for (final dev in list.devices) dev.mac: dev.name};
    final snapshot = AlertSnapshot(internetUp: wan ?? previous?.internetUp ?? true, devices: devices);
    final (alerts, memory) = AlertRules.evaluate(previous, snapshot);
    await d.settings.saveMemory(memory);
    for (final a in alerts) {
      await d.notify(AlertRules.text(a, profile.name));
    }
    try {
      await d.updateWidget(profile.id, profile.name, wan, list.online);
    } catch (_) {}
  } finally {
    try {
      await d.logout(profile.address, token);
    } catch (_) {}
  }
}
