import 'package:path_provider/path_provider.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'core/adguard/adguard_client.dart';
import 'core/net/guarded_http.dart';
import 'core/net/trust_store.dart';
import 'core/session/secrets.dart';
import 'core/session/session_manager.dart';
import 'core/ubus/ubus_client.dart';
import 'core/util/kv_store.dart';
import 'data/profile_repository.dart';
import 'feature/activity/activity.dart';
import 'feature/alerts/alerts.dart';
import 'feature/home/home_repository.dart';
import 'feature/router/frequent_features.dart';
import 'feature/settings/router_settings_handler.dart';
import 'feature/toolkit/backup_store.dart';
import 'feature/web/ui/nav_styles.dart';
import 'feature/widget/router_widget.dart';

/// Hand-written dependency container (no DI framework), as in the Kotlin app.
class AppContainer {
  AppContainer._(this.store, this.secretBox, {this.pushWidget = true});

  /// Opens the app's storage. [secretBox] defaults to the platform secure store.
  static Future<AppContainer> open({SecretBox? secretBox}) async {
    final store = await PrefsKeyValueStore.open();
    return AppContainer._(store, secretBox ?? SecureSecretBox());
  }

  /// A container over in-memory storage (tests, previews).
  factory AppContainer.inMemory() => AppContainer._(InMemoryKeyValueStore(), InMemorySecretBox(), pushWidget: false);

  final KeyValueStore store;
  final SecretBox secretBox;
  final bool pushWidget;

  late final TrustStore trustStore = TrustStore();
  late final GuardedHttp http = GuardedHttp(trustStore);
  late final ProfileRepository profileRepository = StoredProfileRepository(store);
  late final UbusClient ubusClient = UbusClient(http);
  late final AdGuardClient adGuardClient = AdGuardClient(http);

  /// Saved router and AdGuard passwords (secure storage, fingerprint or PIN to open).
  late final SecretStore secretStore = SecretStore(secretBox);

  /// The background copy of the router password for alerts (owner's choice). Same storage,
  /// read without a fingerprint prompt.
  late final SecretStore backgroundSecrets = SecretStore(secretBox);

  /// The signed-in session, kept a week so the app does not ask again each time.
  late final SavedSessionStore savedSessions = SavedSessionStore(store, secretStore);

  late final SessionManager sessionManager = SessionManager(
    ubusClient,
    trustStore,
    http,
    loginTimeoutSeconds: SavedSession.timeoutSeconds,
    onSignedIn: (s) => savedSessions.save(
        SavedSession(s.profile.id, s.token, s.endpoint, s.viaVpn, DateTime.now().millisecondsSinceEpoch)),
    onSignedOut: () => savedSessions.clear(),
  );

  late final RouterSettingsHandler routerSettingsHandler = RouterSettingsHandler(
    profileRepository: profileRepository,
    trustStore: trustStore,
    clearWebStorage: clearWebStorage,
    forgetSecrets: (id) async {
      await secretStore.forget(id);
      await widgetStore.clearIf(id);
      await deviceCache.forget(id);
    },
  );

  /// App lock (off until the owner turns it on). Uses a monotonic clock.
  late final AppLock appLock = AppLock(now: () => _clock.elapsedMilliseconds);
  static final Stopwatch _clock = Stopwatch()..start();

  late final LockSettingsStore lockSettings = LockSettingsStore(store);
  late final BiometricGate biometricGate = BiometricGate();

  late final ActivityStore activityStore = ActivityStore(store);

  /// Router backups, in the app's private storage.
  late final BackupStore backupStore = BackupStore(getApplicationSupportDirectory);
  late final DeviceCacheStore deviceCache = DeviceCacheStore(store);
  late final ThemeStore themeStore = ThemeStore(store);
  late final NavStyleStore navStyle = NavStyleStore(store);
  late final WidgetStore widgetStore = WidgetStore(store, push: pushWidget);
  late final FeatureUsageStore featureUsage = FeatureUsageStore(store);
  late final AlertSettings alertSettings = AlertSettings(store);

  /// Pins every saved router's certificates (home and VPN address).
  void pinSavedRouters() {
    for (final p in profileRepository.profiles.value) {
      if (p.certificateFingerprint != httpNoPin && p.certificateFingerprint != 'DEMO') {
        trustStore.pin(p.address, p.certificateFingerprint);
      }
      final vpn = p.vpnAddress, vpnFp = p.vpnCertificateFingerprint;
      if (vpn != null && vpnFp != null && vpnFp != httpNoPin) trustStore.pin(vpn, vpnFp);
    }
  }

  static Future<void> clearWebStorage() async {
    try {
      await WebViewCookieManager().clearCookies();
      final controller = WebViewController();
      await controller.clearCache();
      await controller.clearLocalStorage();
    } catch (_) {
      // No web view on this platform (tests).
    }
  }

  /// What a background alert check needs.
  AlertCheckDeps alertDeps() => AlertCheckDeps(
        settings: alertSettings,
        findProfile: (id) async {
          final p = await profileRepository.getProfileById(id);
          return p == null ? null : (id: p.id, name: p.name, address: p.address, fingerprint: p.certificateFingerprint);
        },
        backgroundSecrets: backgroundSecrets,
        pin: (address, fp) {
          if (fp != httpNoPin) trustStore.pin(address, fp);
        },
        login: (address, password) async => (await ubusClient.login(address, password: password)).token,
        logout: (address, token) async => ubusClient.destroySession(address, token),
        caller: (address, token) => UbusClientCaller(ubusClient, address, token),
        updateWidget: (id, name, up, online) => widgetStore.update(id, name, internetUp: up, devicesOnline: online),
        stopSchedule: AlertScheduler.stop,
      );
}
