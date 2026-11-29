/// Small, never-throwing helpers over `jsonDecode` output. They mirror the
/// Kotlin app's JsonElement helpers: a string is only a JSON string, a number
/// only a JSON number (never a quoted number or a boolean).
library;

typedef JsonMap = Map<String, dynamic>;

JsonMap? asObj(Object? v) => v is Map ? v.cast<String, dynamic>() : null;

List<dynamic>? asArr(Object? v) => v is List ? v : null;

/// A JSON string, or null.
String? asStr(Object? v) => v is String ? v : null;

/// A JSON string that is not empty, or null.
String? asStrNe(Object? v) => (v is String && v.isNotEmpty) ? v : null;

/// A JSON number, or 0.
double asNum(Object? v) => v is num ? v.toDouble() : 0.0;

/// A JSON number, or null.
double? asNumOrNull(Object? v) => v is num ? v.toDouble() : null;

int? asIntOrNull(Object? v) => v is num ? v.toInt() : null;

bool isJsonNumber(Object? v) => v is num;

/// True only for the JSON literal `true`.
bool isTrue(Object? v) => v == true;

/// The JSON literal true/false, or null.
bool? asBoolOrNull(Object? v) => v is bool ? v : null;

/// Value as text: strings as they are, numbers and booleans printed, else null.
String? contentOf(Object? v) {
  if (v is String) return v;
  if (v is int) return v.toString();
  if (v is double) return v == v.roundToDouble() && v.abs() < 1e15 ? v.toInt().toString() : v.toString();
  if (v is bool) return v.toString();
  return null;
}

extension BlankString on String {
  bool get isBlank => trim().isEmpty;
  bool get isNotBlank => trim().isNotEmpty;
  String? get nullIfBlank => trim().isEmpty ? null : this;
  String? get nullIfEmpty => isEmpty ? null : this;
  String substringBefore(String delimiter) {
    final i = indexOf(delimiter);
    return i < 0 ? this : substring(0, i);
  }

  String substringAfter(String delimiter, [String? missing]) {
    final i = indexOf(delimiter);
    return i < 0 ? (missing ?? this) : substring(i + delimiter.length);
  }

  String substringAfterLast(String delimiter, [String? missing]) {
    final i = lastIndexOf(delimiter);
    return i < 0 ? (missing ?? this) : substring(i + delimiter.length);
  }

  String substringBeforeLast(String delimiter) {
    final i = lastIndexOf(delimiter);
    return i < 0 ? this : substring(0, i);
  }

  String removePrefix(String p) => startsWith(p) ? substring(p.length) : this;
  String removeSuffix(String s) => endsWith(s) ? substring(0, length - s.length) : this;
  String removeSurrounding(String a, String b) =>
      (length >= a.length + b.length && startsWith(a) && endsWith(b)) ? substring(a.length, length - b.length) : this;
  String take(int n) => length <= n ? this : substring(0, n);
  String takeLast(int n) => length <= n ? this : substring(length - n);
  String capitalize() => isEmpty ? this : this[0].toUpperCase() + substring(1);
  int count(String ch) => split(ch).length - 1;
}

extension NullableStringX on String? {
  bool get isNullOrBlank => this == null || this!.trim().isEmpty;
  bool get isNullOrEmpty => this == null || this!.isEmpty;
  String get orEmpty => this ?? '';
}

extension ListX<T> on List<T> {
  T? get firstOrNull => isEmpty ? null : first;
  T? get lastOrNull => isEmpty ? null : last;
  T? getOrNull(int i) => (i >= 0 && i < length) ? this[i] : null;
  List<List<T>> chunked(int size) {
    final out = <List<T>>[];
    for (var i = 0; i < length; i += size) {
      out.add(sublist(i, i + size > length ? length : i + size));
    }
    return out;
  }

  List<T> takeLastN(int n) => length <= n ? List.of(this) : sublist(length - n);
}

extension IterableX<T> on Iterable<T> {
  T? firstWhereOrNull(bool Function(T) test) {
    for (final e in this) {
      if (test(e)) return e;
    }
    return null;
  }

  T? singleWhereOrNull(bool Function(T) test) {
    T? found;
    var n = 0;
    for (final e in this) {
      if (test(e)) {
        found = e;
        n++;
        if (n > 1) return null;
      }
    }
    return n == 1 ? found : null;
  }

  List<R> mapNotNull<R>(R? Function(T) f) {
    final out = <R>[];
    for (final e in this) {
      final r = f(e);
      if (r != null) out.add(r);
    }
    return out;
  }

  List<T> distinctBy<K>(K Function(T) key) {
    final seen = <K>{};
    final out = <T>[];
    for (final e in this) {
      if (seen.add(key(e))) out.add(e);
    }
    return out;
  }

  Map<K, List<T>> groupBy<K>(K Function(T) key) {
    final out = <K, List<T>>{};
    for (final e in this) {
      out.putIfAbsent(key(e), () => <T>[]).add(e);
    }
    return out;
  }
}

String fmtFixed(double v, int digits) => v.toStringAsFixed(digits);
