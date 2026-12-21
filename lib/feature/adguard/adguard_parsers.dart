import 'dart:convert';

import '../../core/util/json.dart';
import 'adguard_models.dart';
import 'adguard_query_log.dart';

class AdGuardParsers {
  AdGuardParsers._();

  static JsonMap _root(String text) {
    final v = jsonDecode(text);
    final o = asObj(v);
    if (o == null) throw const FormatException('Expected a JSON object');
    return o;
  }

  static AdGuardStatus parseStatus(String jsonStr) {
    final root = _root(jsonStr);
    return AdGuardStatus(
      version: agContent(root['version']) ?? 'unknown',
      protectionEnabled: agBool(root['protection_enabled']) ?? false,
      protectionDisabledDurationMs: agLong(root['protection_disabled_duration']) ?? 0,
      dnsAddresses: (asArr(root['dns_addresses']) ?? const []).mapNotNull(agContent),
      dnsPort: agLong(root['dns_port']) ?? 53,
      httpPort: agLong(root['http_port']) ?? 3000,
      running: agBool(root['running']) ?? true,
    );
  }

  static AdGuardStats parseStats(String jsonStr) {
    final root = _root(jsonStr);
    return AdGuardStats(
      timeUnits: agContent(root['time_units']) ?? 'hours',
      numDnsQueries: agLong(root['num_dns_queries']) ?? 0,
      numBlockedFiltering: agLong(root['num_blocked_filtering']) ?? 0,
      numReplacedSafebrowsing: agLong(root['num_replaced_safebrowsing']) ?? 0,
      numReplacedSafesearch: agLong(root['num_replaced_safesearch']) ?? 0,
      numReplacedParental: agLong(root['num_replaced_parental']) ?? 0,
      avgProcessingTimeSeconds: agDouble(root['avg_processing_time']) ?? 0.0,
      dnsQueries: (asArr(root['dns_queries']) ?? const []).mapNotNull(agLong),
      topQueriedDomains: _parseTopArray(root['top_queried_domains']),
      topBlockedDomains: _parseTopArray(root['top_blocked_domains']),
      topClients: _parseTopArray(root['top_clients']),
    );
  }

  static List<TopEntry> _parseTopArray(Object? element) {
    final array = asArr(element);
    if (array == null) return const [];
    final list = <TopEntry>[];
    for (final item in array) {
      final obj = asObj(item);
      if (obj == null) continue;
      obj.forEach((key, value) => list.add((key, agLong(value) ?? 0)));
    }
    return list;
  }

  static AdGuardStatsConfig parseStatsConfig(String jsonStr) {
    final root = _root(jsonStr);
    final raw = agDouble(root['interval']);
    final interval = (raw != null && raw.isFinite && raw > 0) ? raw : null;
    // Current AdGuard reports milliseconds. Older replies used a count of days.
    final intervalDays = (interval != null && interval >= 3600000) ? interval / 86400000 : interval;
    return AdGuardStatsConfig(
      intervalDays: intervalDays ?? 1.0,
      enabled: agBool(root['enabled']) ?? true,
      intervalKnown: interval != null,
    );
  }

  static String? _queryString(Object? v) {
    if (v == null || v is Map || v is List) return null;
    final s = contentOf(v);
    return (s == null || s.trim().isEmpty) ? null : s;
  }

  static AdGuardQueryLog parseQueryLog(String jsonStr) {
    final root = _root(jsonStr);
    final oldest = _queryString(root['oldest']) ?? '';
    final dataArray = asArr(root['data']);
    if (dataArray == null) throw StateError('AdGuard Home returned an invalid query log.');
    final items = <AdGuardQueryLogItem>[];
    for (final item in dataArray) {
      final obj = asObj(item);
      if (obj == null) continue;
      final question = asObj(obj['question']);
      final clientInfo = asObj(obj['client_info']);
      // Modern AdGuard uses 'reason'; older releases used 'response_status'.
      final reason = _queryString(obj['reason']) ?? _queryString(obj['response_status']) ?? '';
      final elapsedMs = _queryString(obj['elapsedMs']) ?? _queryString(obj['elapsed_ms']) ?? '';
      final rules = <String>[];
      for (final r in asArr(obj['rules']) ?? const []) {
        final text = _queryString(asObj(r)?['text']);
        if (text != null) rules.add(text);
      }
      final answers = (asArr(obj['answer']) ?? const []).mapNotNull((a) {
        final record = asObj(a);
        if (record == null) return null;
        final type = _queryString(record['type']);
        final value = _queryString(record['value']);
        if (type == null || value == null) return null;
        return AdGuardDnsAnswer(type, value, agLong(record['ttl']));
      });
      items.add(AdGuardQueryLogItem(
        _queryString(obj['time']) ?? '',
        contentOf(question?['name']) ?? '',
        contentOf(question?['type']) ?? 'A',
        _queryString(obj['client']) ?? '',
        clientName: _queryString(clientInfo?['name']),
        reason: reason,
        elapsedMs: elapsedMs,
        rules: rules,
        clientId: _queryString(obj['client_id']),
        unicodeName: _queryString(question?['unicode_name']),
        responseStatus: _queryString(obj['status']),
        upstream: _queryString(obj['upstream']),
        cached: agBool(obj['cached']),
        answers: answers,
      ));
    }
    return AdGuardQueryLog(oldest: oldest, items: items);
  }

  static AdGuardQueryLogSettings parseQueryLogSettings(String jsonStr) {
    final root = _root(jsonStr);
    return AdGuardQueryLogSettings(
      enabled: agBool(root['enabled']),
      anonymizeClientIp: agBool(root['anonymize_client_ip']),
    );
  }

  static List<AdGuardLogDevice> parseQueryLogClients(String jsonStr) {
    final root = _root(jsonStr);
    final configured = <AdGuardLogDevice>[];
    for (final entry in asArr(root['clients']) ?? const []) {
      final client = asObj(entry);
      for (final id in asArr(client?['ids']) ?? const []) {
        final s = _queryString(id);
        final d = s == null ? null : AdGuardLogDevice.fromIdentifier(s, _queryString(client?['name']));
        if (d != null) configured.add(d);
      }
    }
    final discovered = (asArr(root['auto_clients']) ?? const []).mapNotNull((entry) {
      final client = asObj(entry);
      final ip = _queryString(client?['ip']);
      return ip == null ? null : AdGuardLogDevice.fromIdentifier(ip, _queryString(client?['name']));
    });
    return [...configured, ...discovered].distinctBy((d) => d.identifier);
  }

  static AdGuardFilteringStatus parseFilteringStatus(String jsonStr) {
    final root = _root(jsonStr);
    final filters = asArr(root['filters']);
    final active = filters?.where((f) => agBool(asObj(f)?['enabled']) == true).length ?? 0;
    return AdGuardFilteringStatus(
      enabled: agBool(root['enabled']) ?? true,
      activeFilterCount: active,
      userRuleCount: asArr(root['user_rules'])?.length ?? 0,
    );
  }

  /// Reads `{"enabled": bool}` replies (GET /control/safebrowsing/status and
  /// /control/parental/status). Null when the value is missing or the reply is not JSON.
  static bool? parseEnabledFlag(String jsonStr) {
    try {
      return agBool(asObj(jsonDecode(jsonStr))?['enabled']);
    } catch (_) {
      return null;
    }
  }

  static AdGuardSafeSearchStatus parseSafeSearchStatus(String jsonStr) {
    final root = _root(jsonStr);
    bool b(String k) => agBool(root[k]) ?? false;
    return AdGuardSafeSearchStatus(
      enabled: b('enabled'),
      google: b('google'),
      bing: b('bing'),
      duckduckgo: b('duckduckgo'),
      ecosia: b('ecosia'),
      pixabay: b('pixabay'),
      yandex: b('yandex'),
      youtube: b('youtube'),
    );
  }
}
