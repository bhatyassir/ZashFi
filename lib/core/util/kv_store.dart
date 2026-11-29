import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Plain app storage on this phone (the Kotlin app's DataStore preferences).
/// Holds no secrets: passwords and session tokens go to the secure store.
abstract class KeyValueStore extends ChangeNotifier {
  String? getString(String key);
  bool? getBool(String key);
  int? getInt(String key);
  Future<void> setString(String key, String value);
  Future<void> setBool(String key, bool value);
  Future<void> setInt(String key, int value);
  Future<void> remove(String key);

  /// Notifies on every change of [key].
  ValueListenable<String?> watchString(String key) => _KeyListenable(this, () => getString(key));
}

class _KeyListenable extends ValueNotifier<String?> {
  _KeyListenable(this._store, this._read) : super(_read()) {
    _store.addListener(_update);
  }
  final KeyValueStore _store;
  final String? Function() _read;
  void _update() => value = _read();
  @override
  void dispose() {
    _store.removeListener(_update);
    super.dispose();
  }
}

class InMemoryKeyValueStore extends KeyValueStore {
  InMemoryKeyValueStore([Map<String, Object>? initial]) : _values = {...?initial};
  final Map<String, Object> _values;

  @override
  String? getString(String key) => _values[key] as String?;
  @override
  bool? getBool(String key) => _values[key] as bool?;
  @override
  int? getInt(String key) => _values[key] as int?;
  @override
  Future<void> setString(String key, String value) async {
    _values[key] = value;
    notifyListeners();
  }

  @override
  Future<void> setBool(String key, bool value) async {
    _values[key] = value;
    notifyListeners();
  }

  @override
  Future<void> setInt(String key, int value) async {
    _values[key] = value;
    notifyListeners();
  }

  @override
  Future<void> remove(String key) async {
    _values.remove(key);
    notifyListeners();
  }
}

/// SharedPreferences-backed store with an in-memory copy for synchronous reads.
class PrefsKeyValueStore extends KeyValueStore {
  PrefsKeyValueStore._(this._prefs);
  final SharedPreferencesWithCache _prefs;

  static Future<PrefsKeyValueStore> open() async {
    final prefs = await SharedPreferencesWithCache.create(
      cacheOptions: const SharedPreferencesWithCacheOptions(),
    );
    return PrefsKeyValueStore._(prefs);
  }

  @override
  String? getString(String key) => _prefs.getString(key);
  @override
  bool? getBool(String key) => _prefs.getBool(key);
  @override
  int? getInt(String key) => _prefs.getInt(key);
  @override
  Future<void> setString(String key, String value) async {
    await _prefs.setString(key, value);
    notifyListeners();
  }

  @override
  Future<void> setBool(String key, bool value) async {
    await _prefs.setBool(key, value);
    notifyListeners();
  }

  @override
  Future<void> setInt(String key, int value) async {
    await _prefs.setInt(key, value);
    notifyListeners();
  }

  @override
  Future<void> remove(String key) async {
    await _prefs.remove(key);
    notifyListeners();
  }
}

/// Serialises async work (Kotlin's Mutex.withLock).
class AsyncLock {
  Future<void> _last = Future.value();
  Future<T> run<T>(Future<T> Function() body) {
    final completer = Completer<T>();
    final prev = _last;
    _last = completer.future.then((_) {}, onError: (_) {});
    prev.whenComplete(() async {
      try {
        completer.complete(await body());
      } catch (e, s) {
        completer.completeError(e, s);
      }
    });
    return completer.future;
  }
}
