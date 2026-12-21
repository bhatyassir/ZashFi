import '../../core/util/json.dart';

enum AdGuardQueryEntry { live, blockedHistory, devices }

class AdGuardStatus {
  const AdGuardStatus({
    this.version = 'unknown',
    this.protectionEnabled = false,
    this.protectionDisabledDurationMs = 0,
    this.dnsAddresses = const [],
    this.dnsPort = 53,
    this.httpPort = 3000,
    this.running = true,
  });
  final String version;
  final bool protectionEnabled;
  final int protectionDisabledDurationMs;
  final List<String> dnsAddresses;
  final int dnsPort;
  final int httpPort;
  final bool running;
}

typedef TopEntry = (String, int);

class AdGuardStats {
  const AdGuardStats({
    this.timeUnits = 'hours',
    this.numDnsQueries = 0,
    this.numBlockedFiltering = 0,
    this.numReplacedSafebrowsing = 0,
    this.numReplacedSafesearch = 0,
    this.numReplacedParental = 0,
    this.avgProcessingTimeSeconds = 0.0,
    this.dnsQueries = const [],
    this.topQueriedDomains = const [],
    this.topBlockedDomains = const [],
    this.topClients = const [],
  });
  final String timeUnits;
  final int numDnsQueries;
  final int numBlockedFiltering;
  final int numReplacedSafebrowsing;
  final int numReplacedSafesearch;
  final int numReplacedParental;
  final double avgProcessingTimeSeconds;
  final List<int> dnsQueries;
  final List<TopEntry> topQueriedDomains;
  final List<TopEntry> topBlockedDomains;
  final List<TopEntry> topClients;

  double get blockedPercentage => numDnsQueries > 0 ? numBlockedFiltering / numDnsQueries * 100.0 : 0.0;
  double get avgProcessingTimeMs => avgProcessingTimeSeconds * 1000.0;
}

class AdGuardStatsConfig {
  const AdGuardStatsConfig({this.intervalDays = 1.0, this.enabled = true, this.intervalKnown = true});
  final double intervalDays;
  final bool enabled;
  final bool intervalKnown;

  String get periodLabel {
    if (!intervalKnown) return 'Statistics period unavailable';
    final hours = (intervalDays * 24).round();
    if (hours == 1) return 'Last hour';
    if (hours <= 24 || hours % 24 != 0) return 'Last $hours hours';
    return 'Last ${hours ~/ 24} days';
  }
}

class AdGuardDnsAnswer {
  const AdGuardDnsAnswer(this.type, this.value, [this.ttlSeconds]);
  final String type;
  final String value;
  final int? ttlSeconds;
  @override
  bool operator ==(Object o) => o is AdGuardDnsAnswer && o.type == type && o.value == value && o.ttlSeconds == ttlSeconds;
  @override
  int get hashCode => Object.hash(type, value, ttlSeconds);
}

final _offsetTime = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:\d{2})$', caseSensitive: false);

/// An RFC 3339 time with an offset (as Java's OffsetDateTime.parse), or null.
DateTime? queryTimestamp(String time) {
  if (!_offsetTime.hasMatch(time)) return null;
  // Dart keeps at most microseconds; trim longer fractions.
  final trimmed = time.replaceFirstMapped(RegExp(r'\.(\d{6})\d+'), (m) => '.${m[1]}');
  return DateTime.tryParse(trimmed)?.toUtc();
}

/// Instant.toString() style: no fraction when it is zero.
String instantText(DateTime t) {
  final u = t.toUtc();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${u.year.toString().padLeft(4, '0')}-${two(u.month)}-${two(u.day)}T${two(u.hour)}:${two(u.minute)}:${two(u.second)}Z';
}

class AdGuardQueryLogItem {
  AdGuardQueryLogItem(
    this.time,
    this.questionName,
    this.questionType,
    this.client, {
    this.clientName,
    this.reason = 'NotFilteredNotFound',
    this.elapsedMs = '0',
    this.rules = const [],
    this.clientId,
    this.unicodeName,
    this.responseStatus,
    this.upstream,
    this.cached,
    this.answers = const [],
  })  : timestamp = queryTimestamp(time),
        key = [time, client, clientId ?? '', questionName, questionType, elapsedMs].join('\u0000');

  final String time;
  final String questionName;
  final String questionType;
  final String client;
  final String? clientName;
  final String reason;
  final String elapsedMs;
  final List<String> rules;
  final String? clientId;
  final String? unicodeName;
  final String? responseStatus;
  final String? upstream;
  final bool? cached;
  final List<AdGuardDnsAnswer> answers;

  final DateTime? timestamp;
  final String key;

  bool get isBlocked {
    final r = reason.toLowerCase();
    return r.contains('block') || r.contains('blacklist') || r.contains('safebrowsing') || r.contains('parental');
  }

  AdGuardQueryLogItem copyWith({String? time}) => AdGuardQueryLogItem(
        time ?? this.time, questionName, questionType, client,
        clientName: clientName, reason: reason, elapsedMs: elapsedMs, rules: rules, clientId: clientId,
        unicodeName: unicodeName, responseStatus: responseStatus, upstream: upstream, cached: cached,
        answers: answers,
      );

  @override
  bool operator ==(Object o) =>
      o is AdGuardQueryLogItem &&
      o.key == key &&
      o.clientName == clientName &&
      o.reason == reason &&
      sameItems(o.rules, rules) &&
      o.unicodeName == unicodeName &&
      o.responseStatus == responseStatus &&
      o.upstream == upstream &&
      o.cached == cached &&
      sameItems(o.answers, answers);
  @override
  int get hashCode => key.hashCode;
}

bool sameItems<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

class AdGuardQueryLog {
  const AdGuardQueryLog({this.oldest = '', this.items = const []});
  final String oldest;
  final List<AdGuardQueryLogItem> items;
}

class AdGuardQueryLogSettings {
  const AdGuardQueryLogSettings({this.enabled, this.anonymizeClientIp});
  final bool? enabled;
  final bool? anonymizeClientIp;
}

class AdGuardFilteringStatus {
  const AdGuardFilteringStatus({this.enabled = true, this.activeFilterCount = 0, this.userRuleCount = 0});
  final bool enabled;
  final int activeFilterCount;
  final int userRuleCount;
}

class AdGuardSafeSearchStatus {
  const AdGuardSafeSearchStatus({
    this.enabled = false,
    this.google = false,
    this.bing = false,
    this.duckduckgo = false,
    this.ecosia = false,
    this.pixabay = false,
    this.yandex = false,
    this.youtube = false,
  });
  final bool enabled, google, bing, duckduckgo, ecosia, pixabay, yandex, youtube;
}

class AdGuardDashboard {
  const AdGuardDashboard({
    required this.status,
    required this.stats,
    required this.statsConfig,
    required this.filtering,
    required this.safeSearch,
    this.isCleartextHttp = false,
    this.safeBrowsingEnabled,
    this.parentalEnabled,
  });
  final AdGuardStatus status;
  final AdGuardStats stats;
  final AdGuardStatsConfig statsConfig;
  final AdGuardFilteringStatus filtering;
  final AdGuardSafeSearchStatus safeSearch;
  final bool isCleartextHttp;

  /// From GET /control/safebrowsing/status; null when it could not be read.
  final bool? safeBrowsingEnabled;

  /// From GET /control/parental/status; null when it could not be read.
  final bool? parentalEnabled;
}

/// Lenient readers matching kotlinx.serialization's `jsonPrimitive.*OrNull` (which read
/// the text of quoted values too).
bool? agBool(Object? v) {
  if (v is bool) return v;
  if (v is String) return v == 'true' ? true : (v == 'false' ? false : null);
  return null;
}

int? agLong(Object? v) {
  if (v is int) return v;
  if (v is double) return v == v.truncateToDouble() ? v.toInt() : null;
  if (v is String) return int.tryParse(v);
  return null;
}

double? agDouble(Object? v) {
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v);
  return null;
}

/// `jsonPrimitive.content`: strings as they are, numbers and booleans printed.
String? agContent(Object? v) => contentOf(v);
