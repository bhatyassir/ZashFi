import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';

import '../util/json.dart';
import '../util/kv_store.dart';

/// Which secret is saved for a router.
enum SecretKind {
  router('router'),
  adguard('adguard'),

  /// Copy of the router password for background alert checks; opens without fingerprint.
  routerBackground('router_bg'),

  /// The signed-in session (token), kept for a week.
  session('session');

  const SecretKind(this.tag);
  final String tag;
}

/// Why a saved password could not be read.
sealed class SecretUnavailableException implements Exception {
  const SecretUnavailableException(this.message);
  final String message;
  @override
  String toString() => message;
}

class SecretNeedsUnlock extends SecretUnavailableException {
  const SecretNeedsUnlock() : super('Unlock with fingerprint or PIN first.');
}

class SecretKeyGone extends SecretUnavailableException {
  const SecretKeyGone()
      : super("Saved passwords were cleared because the phone's screen lock changed. Type the password again.");
}

class SecretTampered extends SecretUnavailableException {
  const SecretTampered() : super('The saved password could not be read. Type it again.');
}

/// Where secrets are kept. The app uses [SecureSecretBox] (Android Keystore-backed
/// encryption through flutter_secure_storage); tests use [InMemorySecretBox].
abstract class SecretBox {
  Future<String?> get(String key);
  Future<void> put(String key, String value);
  Future<void> remove(String key);
}

class SecureSecretBox implements SecretBox {
  SecureSecretBox([FlutterSecureStorage? storage]) : _storage = storage ?? const FlutterSecureStorage();
  final FlutterSecureStorage _storage;

  @override
  Future<String?> get(String key) async {
    try {
      return await _storage.read(key: key);
    } on PlatformException {
      // The Keystore key is gone (for example the screen lock was removed).
      throw const SecretKeyGone();
    }
  }

  @override
  Future<void> put(String key, String value) => _storage.write(key: key, value: value);
  @override
  Future<void> remove(String key) => _storage.delete(key: key);
}

class InMemorySecretBox implements SecretBox {
  final Map<String, String> values = {};
  @override
  Future<String?> get(String key) async => values[key];
  @override
  Future<void> put(String key, String value) async => values[key] = value;
  @override
  Future<void> remove(String key) async => values.remove(key);
}

/// Saved router and AdGuard passwords, one per router and kind. The value is bound to its
/// router and kind (associated data), so a saved password cannot be moved to another entry.
/// Nothing here is logged.
class SecretStore {
  SecretStore(this._box);
  final SecretBox _box;

  static String keyFor(String profileId, SecretKind kind) => 'secret_${kind.tag}_$profileId';
  static String _aad(String profileId, SecretKind kind) => 'shaazifi:${kind.tag}:$profileId';

  Future<void> save(String profileId, SecretKind kind, String secret) =>
      _box.put(keyFor(profileId, kind), jsonEncode({'aad': _aad(profileId, kind), 'v': secret}));

  /// The saved secret, or null when none. Throws [SecretUnavailableException] when one is
  /// saved but cannot be read.
  Future<String?> load(String profileId, SecretKind kind) async {
    final stored = await _box.get(keyFor(profileId, kind));
    if (stored == null) return null;
    try {
      final o = asObj(jsonDecode(stored));
      if (o == null || o['aad'] != _aad(profileId, kind) || o['v'] is! String) throw const SecretTampered();
      return o['v'] as String;
    } on SecretUnavailableException {
      rethrow;
    } catch (_) {
      throw const SecretTampered();
    }
  }

  Future<bool> has(String profileId, SecretKind kind) async {
    try {
      return await _box.get(keyFor(profileId, kind)) != null;
    } catch (_) {
      return false;
    }
  }

  Future<void> delete(String profileId, SecretKind kind) => _box.remove(keyFor(profileId, kind));

  /// Removes every saved secret of this router.
  Future<void> forget(String profileId) async {
    for (final k in SecretKind.values) {
      await delete(profileId, k);
    }
  }
}

/// How long the app may stay in the background before it asks again. No "Never".
enum LockTimeout {
  immediately(0, 'Immediately'),
  oneMinute(60000, 'After 1 minute'),
  fiveMinutes(300000, 'After 5 minutes'),
  fifteenMinutes(900000, 'After 15 minutes');

  const LockTimeout(this.millis, this.label);
  final int millis;
  final String label;

  static const defaultTimeout = LockTimeout.oneMinute;

  /// Accepts this app's names and the Kotlin app's (ONE_MINUTE ...).
  static LockTimeout fromName(String? name) {
    for (final t in values) {
      if (t.name == name || _kotlinName(t) == name) return t;
    }
    return defaultTimeout;
  }

  static String _kotlinName(LockTimeout t) => switch (t) {
        immediately => 'IMMEDIATELY',
        oneMinute => 'ONE_MINUTE',
        fiveMinutes => 'FIVE_MINUTES',
        fifteenMinutes => 'FIFTEEN_MINUTES',
      };
}

/// App lock. Off until the owner turns it on. When on, the app locks at start, when the
/// screen turns off, and when it comes back after [LockTimeout]. Time is measured with
/// [now] (a monotonic clock), so changing the phone's clock does not unlock it.
class AppLock {
  AppLock({required int Function() now}) : _now = now;
  final int Function() _now;
  final ValueNotifier<bool> locked = ValueNotifier(false);

  bool _enabled = false;
  bool get enabled => _enabled;
  LockTimeout _timeout = LockTimeout.defaultTimeout;
  LockTimeout get timeout => _timeout;

  int? _stoppedAt;
  bool _authenticating = false;

  void configure(bool enabled, LockTimeout timeout) {
    final wasEnabled = _enabled;
    _enabled = enabled;
    _timeout = timeout;
    if (!enabled) {
      locked.value = false;
    } else if (!wasEnabled) {
      locked.value = true;
    }
  }

  void onAppStopped() {
    if (!_authenticating) _stoppedAt = _now();
  }

  void onAppStarted() {
    final since = _stoppedAt;
    if (since == null) return;
    _stoppedAt = null;
    if (_enabled && _now() - since >= _timeout.millis) locked.value = true;
  }

  void onScreenOff() {
    if (_enabled) locked.value = true;
  }

  /// The system prompt pauses the app; leaving for it must not count as "away".
  void authenticationStarted() => _authenticating = true;
  void authenticationEnded() => _authenticating = false;

  void unlocked() {
    _authenticating = false;
    _stoppedAt = null;
    locked.value = false;
  }
}

/// The owner's app-lock choices.
class LockSettingsStore {
  LockSettingsStore(this._store);
  final KeyValueStore _store;
  static const _enabled = 'app_lock_enabled';
  static const _timeout = 'app_lock_timeout';

  (bool, LockTimeout) load() => (_store.getBool(_enabled) ?? false, LockTimeout.fromName(_store.getString(_timeout)));

  Future<void> save(bool enabled, LockTimeout timeout) async {
    await _store.setBool(_enabled, enabled);
    await _store.setString(_timeout, timeout.name);
  }
}

/// Result of a fingerprint or PIN prompt.
sealed class UnlockResult {
  const UnlockResult();
}

class UnlockSuccess extends UnlockResult {
  const UnlockSuccess();
}

class UnlockCancelled extends UnlockResult {
  const UnlockCancelled();
}

class UnlockFailed extends UnlockResult {
  const UnlockFailed(this.message);
  final String message;
}

/// Fingerprint, face or phone PIN, through the system prompt.
class BiometricGate {
  BiometricGate([LocalAuthentication? auth]) : _auth = auth ?? LocalAuthentication();
  final LocalAuthentication _auth;

  /// True when the phone has a screen lock and a usable prompt.
  Future<bool> canUnlock() async {
    try {
      return await _auth.isDeviceSupported();
    } catch (_) {
      return false;
    }
  }

  Future<UnlockResult> unlock(String reason) async {
    try {
      final ok = await _auth.authenticate(localizedReason: reason, biometricOnly: false, persistAcrossBackgrounding: true);
      return ok ? const UnlockSuccess() : const UnlockCancelled();
    } on LocalAuthException catch (e) {
      return switch (e.code) {
        LocalAuthExceptionCode.userCanceled ||
        LocalAuthExceptionCode.systemCanceled ||
        LocalAuthExceptionCode.timeout =>
          const UnlockCancelled(),
        _ => UnlockFailed(e.description ?? 'Unlock is not available on this phone.'),
      };
    } on PlatformException catch (e) {
      return UnlockFailed(e.message ?? 'Unlock is not available on this phone.');
    } catch (e) {
      return UnlockFailed('$e');
    }
  }
}

/// What happened when the app tried to read a saved password.
sealed class SavedPasswordResult {
  const SavedPasswordResult();
}

class SavedPasswordValue extends SavedPasswordResult {
  const SavedPasswordValue(this.secret);
  final String secret;
}

class SavedPasswordCancelled extends SavedPasswordResult {
  const SavedPasswordCancelled();
}

class SavedPasswordMessage extends SavedPasswordResult {
  const SavedPasswordMessage(this.text);
  final String text;
}

/// One saved password (router or AdGuard) for one router, behind the fingerprint / PIN prompt.
/// [usable] is false when the phone has no screen lock: the screens then hide "remember".
class SavedPassword {
  SavedPassword({
    required this.store,
    required this.lock,
    required this.gate,
    required this.profileId,
    required this.kind,
    required this.usable,
  });

  final SecretStore store;
  final AppLock lock;
  final BiometricGate? gate;
  final String profileId;
  final SecretKind kind;
  final bool usable;

  Future<bool> has() => store.has(profileId, kind);

  /// Asks for fingerprint or PIN, then saves. Null when saved, or a message for the screen.
  Future<String?> save(String secret) async {
    final r = await _prompt('Unlock to keep the password on this phone, encrypted');
    switch (r) {
      case UnlockSuccess():
        break;
      case UnlockCancelled():
        return 'Password not saved.';
      case UnlockFailed(:final message):
        return 'Password not saved: $message';
    }
    try {
      await store.save(profileId, kind, secret);
      return null;
    } on SecretUnavailableException catch (e) {
      return 'Password not saved. ${e.message}';
    } catch (e) {
      return 'Password not saved (${e.runtimeType}).';
    }
  }

  /// Asks for fingerprint or PIN, then reads the saved password.
  Future<SavedPasswordResult> load() async {
    final r = await _prompt('Sign in with fingerprint, or use your phone\'s PIN');
    switch (r) {
      case UnlockSuccess():
        break;
      case UnlockCancelled():
        return const SavedPasswordCancelled();
      case UnlockFailed(:final message):
        return SavedPasswordMessage(message);
    }
    try {
      final v = await store.load(profileId, kind);
      return v != null ? SavedPasswordValue(v) : const SavedPasswordMessage('No saved password. Type it instead.');
    } on SecretNeedsUnlock {
      return const SavedPasswordMessage(
          'The phone did not open saved passwords. Try again with a fingerprint or your PIN.');
    } on SecretUnavailableException catch (e) {
      await store.delete(profileId, kind);
      return SavedPasswordMessage(e.message);
    } catch (e) {
      return SavedPasswordMessage('Could not read the saved password (${e.runtimeType}). Type it instead.');
    }
  }

  Future<void> forget() => store.delete(profileId, kind);

  Future<UnlockResult> _prompt(String reason) async {
    final g = gate;
    if (g == null) return const UnlockFailed('Fingerprint is not available here.');
    lock.authenticationStarted();
    try {
      return await g.unlock(reason);
    } finally {
      lock.authenticationEnded();
    }
  }
}

/// "Stay signed in for a week". The router keeps a sign-in for [timeoutSeconds] of no use
/// (rpcd login `timeout`); the phone keeps the token in the secure store so it survives
/// Android closing the app. Sign out, Forget router and the week running out delete it.
@immutable
class SavedSession {
  const SavedSession(this.profileId, this.token, this.endpoint, this.viaVpn, this.savedAt);
  final String profileId;
  final String token;
  final String endpoint;
  final bool viaVpn;
  final int savedAt;

  static const timeoutSeconds = 7 * 24 * 3600;

  bool isFresh(int now) => now - savedAt < timeoutSeconds * 1000;

  String encode() => jsonEncode(
      {'profileId': profileId, 'token': token, 'endpoint': endpoint, 'viaVpn': viaVpn, 'savedAt': savedAt});

  static SavedSession? decode(String? s) {
    if (s == null) return null;
    try {
      final o = asObj(jsonDecode(s))!;
      return SavedSession(o['profileId'] as String, o['token'] as String, o['endpoint'] as String,
          o['viaVpn'] as bool, (o['savedAt'] as num).toInt());
    } catch (_) {
      return null;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is SavedSession &&
      other.profileId == profileId &&
      other.token == token &&
      other.endpoint == endpoint &&
      other.viaVpn == viaVpn &&
      other.savedAt == savedAt;

  @override
  int get hashCode => Object.hash(profileId, token, endpoint, viaVpn, savedAt);

  @override
  String toString() => 'SavedSession(profileId=$profileId, endpoint=$endpoint, viaVpn=$viaVpn, savedAt=$savedAt)';
}

/// The token in [secrets], the router id in plain app storage.
class SavedSessionStore {
  SavedSessionStore(this._store, this._secrets);
  final KeyValueStore _store;
  final SecretStore _secrets;
  static const _lastKey = 'last_session_router';
  final _lock = AsyncLock();

  Future<void> save(SavedSession s) => _lock.run(() async {
        await _secrets.save(s.profileId, SecretKind.session, s.encode());
        await _store.setString(_lastKey, s.profileId);
      });

  Future<SavedSession?> last() => _lock.run(() async {
        final id = _store.getString(_lastKey);
        return id == null ? null : _read(id);
      });

  Future<SavedSession?> _read(String id) async {
    try {
      final s = SavedSession.decode(await _secrets.load(id, SecretKind.session));
      return s?.profileId == id ? s : null;
    } catch (_) {
      return null;
    }
  }

  /// A stale resume check must never delete a newer sign-in.
  Future<void> clear([SavedSession? expected]) => _lock.run(() async {
        final id = _store.getString(_lastKey);
        if (id == null) return;
        if (expected != null && (id != expected.profileId || await _read(id) != expected)) return;
        try {
          await _secrets.delete(id, SecretKind.session);
        } catch (_) {
          // Remove the pointer even when the encrypted copy is already inaccessible.
        }
        await _store.remove(_lastKey);
      });
}
