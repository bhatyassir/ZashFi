import 'dart:convert';

import '../../core/util/kv_store.dart';

/// A "Frequently used" group at the top of More. The app counts how often each feature is opened,
/// on this phone only (nothing is sent anywhere), and shows the top few.
class FrequentFeatures {
  FrequentFeatures._();

  /// Shown before anything has been opened.
  static const starters = ['bandwidth', 'services', 'live', 'parental'];

  static List<String> top(Map<String, int> counts, bool Function(String) isKnown, int n) {
    final used = counts.entries.where((e) => e.value > 0 && isKnown(e.key)).toList()
      ..sort((a, b) {
        final c = b.value.compareTo(a.value);
        return c != 0 ? c : a.key.compareTo(b.key);
      });
    final out = <String>[];
    for (final id in [...used.map((e) => e.key), ...starters.where(isKnown)]) {
      if (!out.contains(id)) out.add(id);
    }
    return out.take(n).toList();
  }
}

/// How many times each feature was opened (kept in the app's own storage).
class FeatureUsageStore {
  FeatureUsageStore(this._store);
  final KeyValueStore _store;
  static const _key = 'feature_opens';

  Map<String, int> get counts => _decode(_store.getString(_key));

  Future<void> record(String id) async {
    final now = Map.of(counts);
    now[id] = (now[id] ?? 0) + 1;
    await _store.setString(_key, jsonEncode(now));
  }

  static Map<String, int> _decode(String? s) {
    if (s == null) return const {};
    try {
      final m = jsonDecode(s);
      if (m is! Map) return const {};
      return {
        for (final e in m.entries)
          if (e.value is int) e.key as String: e.value as int
      };
    } catch (_) {
      return const {};
    }
  }
}
