import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../core/adguard/adguard_error.dart';
import '../../core/util/json.dart';
import '../router/feature_models.dart' show CancelToken;
import 'adguard_models.dart';
import 'adguard_repository.dart';
import 'manage/adguard_manage.dart' show AgQueryFilter;

/// A device as AdGuard Home's query log names it: an address, or a ClientID.
class AdGuardLogDevice {
  const AdGuardLogDevice._(this.identifier, this.isAddress, this.name);
  final String identifier;
  final bool isAddress;
  final String? name;

  String get label => name ?? identifier;

  bool matches(AdGuardQueryLogItem item) {
    final other = isAddress ? item.client : item.clientId;
    return other != null && identifier.toLowerCase() == other.toLowerCase();
  }

  static final _clientIdPattern = RegExp(r'^[a-zA-Z0-9-]{1,64}$');
  static final _ipv6Pattern = RegExp(r'^[a-fA-F0-9:.]+$');

  static AdGuardLogDevice? fromIdentifier(String input, [String? name]) {
    final id = input.trim();
    final label = (name != null && name.isNotBlank && name.toLowerCase() != id.toLowerCase()) ? name : null;
    if (id.contains(':')) {
      final literal = (id.startsWith('[') && id.endsWith(']') && id.length >= 2) ? id.substring(1, id.length - 1) : id;
      if (!_ipv6Pattern.hasMatch(literal)) return null;
      final ip = canonicalIpv6(literal);
      return ip == null ? null : AdGuardLogDevice._(ip, true, label);
    }
    final octets = id.split('.');
    if (octets.length == 4 &&
        octets.every((o) => o.isNotEmpty && RegExp(r'^\d+$').hasMatch(o) && (int.tryParse(o) ?? -1) <= 255)) {
      return AdGuardLogDevice._(octets.map((o) => int.parse(o).toString()).join('.'), true, label);
    }
    return _clientIdPattern.hasMatch(id) ? AdGuardLogDevice._(id.toLowerCase(), false, label) : null;
  }

  @override
  bool operator ==(Object o) => o is AdGuardLogDevice && o.identifier == identifier && o.isAddress == isAddress && o.name == name;
  @override
  int get hashCode => Object.hash(identifier, isAddress, name);
}

/// The host text OkHttp gives an IPv6 literal: lowercase, longest zero run compressed,
/// and an IPv4-mapped address as plain IPv4. Null when it is not an address.
String? canonicalIpv6(String literal) {
  List<int> bytes;
  try {
    bytes = Uri.parseIPv6Address(literal);
  } catch (_) {
    return null;
  }
  final mapped = bytes.sublist(0, 10).every((b) => b == 0) && bytes[10] == 0xff && bytes[11] == 0xff;
  if (mapped) return bytes.sublist(12).join('.');
  final groups = [for (var i = 0; i < 16; i += 2) (bytes[i] << 8) | bytes[i + 1]];
  var bestStart = -1, bestLen = 0;
  for (var i = 0; i < 8;) {
    if (groups[i] != 0) {
      i++;
      continue;
    }
    var j = i;
    while (j < 8 && groups[j] == 0) {
      j++;
    }
    if (j - i > bestLen && j - i >= 2) {
      bestStart = i;
      bestLen = j - i;
    }
    i = j;
  }
  final out = StringBuffer();
  for (var i = 0; i < 8; i++) {
    if (i == bestStart) {
      out.write('::');
      i += bestLen - 1;
      continue;
    }
    if (i > 0 && i != bestStart + bestLen) out.write(':');
    out.write(groups[i].toRadixString(16));
  }
  return out.toString();
}

extension AdGuardQueryLogItemX on AdGuardQueryLogItem {
  AdGuardLogDevice? logDevice({required bool allowAddress}) {
    final byId = clientId == null ? null : AdGuardLogDevice.fromIdentifier(clientId!, clientName);
    return byId ?? (allowAddress ? AdGuardLogDevice.fromIdentifier(client, clientName) : null);
  }

  String get outcomeLabel {
    if (isBlocked) return 'Blocked';
    if (AgQueryFilter.rewritten.matchesLive(this)) return 'Rewritten';
    if (AgQueryFilter.whitelisted.matchesLive(this)) return 'Allowed';
    if (AgQueryFilter.filtered.matchesLive(this)) return 'Filtered';
    if (AgQueryFilter.processed.matchesLive(this)) return 'Not filtered';
    return 'Unknown';
  }
}

extension AgQueryFilterLive on AgQueryFilter {
  bool matchesLive(AdGuardQueryLogItem item) {
    final reason = item.reason.toLowerCase();
    switch (this) {
      case AgQueryFilter.all:
        return true;
      case AgQueryFilter.filtered:
        return item.isBlocked || reason.startsWith('filtered') || reason.startsWith('rewrit');
      case AgQueryFilter.blocked:
        return item.isBlocked;
      case AgQueryFilter.whitelisted:
        return reason == 'notfilteredwhitelist' || reason == 'notfilteredallowlist' || reason == 'whitelisted' || reason == 'allowed';
      case AgQueryFilter.rewritten:
        return reason.startsWith('rewrit');
      case AgQueryFilter.processed:
        return reason == 'notfilterednotfound' || reason == 'notfilterederror' || reason == 'processed';
    }
  }
}

class QueryLogFilter {
  const QueryLogFilter(this.device, this.search, this.result);
  final AdGuardLogDevice? device;
  final String search;
  final AgQueryFilter result;

  String? get serverSearch => device != null ? '"${device!.identifier}"' : search.nullIfBlank;

  bool matches(AdGuardQueryLogItem item) => (device == null || device!.matches(item)) && _matchesSearch(item);

  bool _matchesSearch(AdGuardQueryLogItem item) {
    if (search.isBlank) return true;
    final exact = search.length >= 2 && search.startsWith('"') && search.endsWith('"');
    final term = (exact ? search.substring(1, search.length - 1) : search).toLowerCase();
    bool m(String? s) => exact ? s?.toLowerCase() == term : (s?.toLowerCase().contains(term) ?? false);
    return m(item.questionName) ||
        m(item.unicodeName) ||
        (device == null && (m(item.client) || m(item.clientId) || m(item.clientName)));
  }

  QueryLogFilter copyWith({AdGuardLogDevice? Function()? device, String? search, AgQueryFilter? result}) =>
      QueryLogFilter(device != null ? device() : this.device, search ?? this.search, result ?? this.result);

  @override
  bool operator ==(Object o) => o is QueryLogFilter && o.device == device && o.search == search && o.result == result;
  @override
  int get hashCode => Object.hash(device, search, result);
}

enum LiveLogStatus { connecting, live, retrying, unavailable }

class LiveQueryLog {
  const LiveQueryLog({this.items = const [], this.status = LiveLogStatus.connecting, this.error, this.hasGap = false});
  final List<AdGuardQueryLogItem> items;
  final LiveLogStatus status;
  final String? error;
  final bool hasGap;

  LiveQueryLog copyWith({LiveLogStatus? status, String? error}) =>
      LiveQueryLog(items: items, status: status ?? this.status, error: error ?? this.error, hasGap: hasGap);

  @override
  bool operator ==(Object o) =>
      o is LiveQueryLog && o.status == status && o.error == error && o.hasGap == hasGap && sameItems(o.items, items);
  @override
  int get hashCode => Object.hash(status, error, hasGap, items.length);
}

class QueryHistoryPage {
  const QueryHistoryPage(this.items, this.olderThan);
  final List<AdGuardQueryLogItem> items;
  final String? olderThan;
}

class QueryLogExportException implements Exception {
  const QueryLogExportException(this.message);
  final String message;
  @override
  String toString() => message;
}

class AdGuardQueryLogReader {
  AdGuardQueryLogReader(this.repository);
  final AdGuardRepository repository;

  static const livePollMs = 500;
  static const livePageSize = 64;
  static const _maxLiveRows = 256;
  static const _maxCatchUpPages = 3;
  static const _historyPageSize = 50;
  static const _exportPageSize = 500;

  Future<QueryHistoryPage> history(QueryLogFilter filter, String? olderThan) async {
    final page = await _readHistoryPage(filter, olderThan, _historyPageSize);
    return QueryHistoryPage(_matchingItems(page, filter), _nextCursor(page, olderThan));
  }

  Future<void> forEachRetainedPage(
    QueryLogFilter filter,
    Future<void> Function(List<AdGuardQueryLogItem>) consume, {
    CancelToken? token,
  }) async {
    String? olderThan;
    do {
      if (token?.isCancelled ?? false) throw const QueryLogExportException('Export cancelled.');
      final page = await _readHistoryPage(filter, olderThan, _exportPageSize);
      final next = _nextCursor(page, olderThan);
      if (next == null && page.oldest.isNotBlank) {
        throw const QueryLogExportException('AdGuard Home stopped paging through the log. No complete export was created.');
      }
      final boundary = olderThan == null ? null : queryTimestamp(olderThan);
      final matches = _matchingItems(page, filter);
      await consume(boundary == null
          ? matches
          : matches.where((it) => it.timestamp == null || it.timestamp!.isBefore(boundary)).toList());
      olderThan = next;
    } while (olderThan != null);
  }

  Future<AdGuardQueryLog> _readHistoryPage(QueryLogFilter filter, String? olderThan, int limit) =>
      repository.loadQueryLogFiltered(limit, search: filter.serverSearch, responseStatus: filter.result.value, olderThan: olderThan);

  List<AdGuardQueryLogItem> _matchingItems(AdGuardQueryLog page, QueryLogFilter filter) =>
      page.items.where(filter.matches).distinctBy((it) => it.key);

  /// Polls the newest queries about twice a second. Stops when the listener cancels.
  Stream<LiveQueryLog> live(LiveQueryLog from) async* {
    var last = from;
    var retryMs = 1000;
    while (true) {
      final start = Stopwatch()..start();
      LiveQueryLog batch;
      try {
        batch = await _latest(last).timeout(const Duration(seconds: 5), onTimeout: () => throw const AdGuardUnreachable());
      } catch (e) {
        final canRetry = e is! AdGuardUnauthorized &&
            e is! AdGuardNotAdGuardHome &&
            !(e is AdGuardHttpError && e.statusCode >= 400 && e.statusCode <= 499);
        final failed = LiveQueryLog(
          items: last.items,
          status: canRetry ? LiveLogStatus.retrying : LiveLogStatus.unavailable,
          error: queryLogMessage(e),
          hasGap: last.hasGap,
        );
        if (failed != last) yield failed;
        last = failed;
        if (!canRetry) return;
        final waitMs = e is AdGuardRateLimited ? ((e.retryAfterSeconds ?? 30) < 1 ? 1 : (e.retryAfterSeconds ?? 30)) * 1000 : retryMs;
        await Future<void>.delayed(Duration(milliseconds: waitMs));
        retryMs = (retryMs * 2) > 8000 ? 8000 : retryMs * 2;
        continue;
      }
      if (batch != last) yield batch;
      last = batch;
      retryMs = 1000;
      final rest = livePollMs - start.elapsedMilliseconds;
      await Future<void>.delayed(Duration(milliseconds: rest < 100 ? 100 : rest));
    }
  }

  Future<LiveQueryLog> _latest(LiveQueryLog last) async {
    final head = await repository.loadQueryLogFiltered(livePageSize);
    final previous = last.items;
    // A short unfiltered head contains every retained row. It can also reflect a log clear.
    if (head.items.length < livePageSize || previous.isEmpty) {
      return LiveQueryLog(items: head.items.distinctBy((it) => it.key), status: LiveLogStatus.live);
    }
    final previousKeys = {for (final p in previous) p.key};
    final fetched = [...head.items];
    var page = head;
    String? requestCursor;
    var overlaps = page.items.any((it) => previousKeys.contains(it.key));
    for (var attempt = 0; attempt < _maxCatchUpPages; attempt++) {
      if (overlaps || page.items.length < livePageSize) break;
      final cursor = _nextCursor(page, requestCursor);
      if (cursor == null) break;
      page = await repository.loadQueryLogFiltered(livePageSize, olderThan: cursor);
      requestCursor = cursor;
      overlaps = page.items.any((it) => previousKeys.contains(it.key));
      fetched.addAll(page.items);
    }
    final combined = (overlaps || page.items.length >= livePageSize) ? [...fetched, ...previous] : fetched;
    final distinct = combined.distinctBy((it) => it.key);
    // Stable sort, newest first; rows without a time go last (Kotlin's nulls-first ascending, reversed).
    final indexed = [for (var i = 0; i < distinct.length; i++) (i, distinct[i])];
    indexed.sort((a, b) {
      final ta = a.$2.timestamp, tb = b.$2.timestamp;
      final c = ta == null ? (tb == null ? 0 : 1) : (tb == null ? -1 : tb.compareTo(ta));
      return c != 0 ? c : a.$1.compareTo(b.$1);
    });
    return LiveQueryLog(
      items: indexed.map((e) => e.$2).take(_maxLiveRows).toList(),
      status: LiveLogStatus.live,
      hasGap: last.hasGap || (!overlaps && page.items.length >= livePageSize),
    );
  }

  String? _nextCursor(AdGuardQueryLog log, String? current) {
    final cursor = queryTimestamp(log.oldest);
    if (cursor == null) return null;
    if (current == null) return log.oldest;
    final c = queryTimestamp(current);
    return (c != null && cursor.isBefore(c)) ? log.oldest : null;
  }
}

String queryLogMessage(Object e) => switch (e) {
      AdGuardUnauthorized() => 'Sign in to AdGuard Home again.',
      AdGuardRateLimited() => 'AdGuard Home is rate limiting requests.',
      AdGuardUnreachable() => "Can't reach AdGuard Home.",
      AdGuardHttpError(:final statusCode) => 'AdGuard Home returned HTTP $statusCode.',
      _ => "Couldn't read the query log.",
    };

// ------------------------------------------------------------------------------- export

enum QueryLogExportFormat {
  csv('CSV', 'csv', 'text/csv'),
  text('Plain text', 'txt', 'text/plain');

  const QueryLogExportFormat(this.label, this.extension, this.mimeType);
  final String label;
  final String extension;
  final String mimeType;
}

class QueryLogExport {
  const QueryLogExport(this.file, this.count);
  final File file;
  final int count;
}

const _exportPrefix = 'zashfi-dns-';

const exportHeaders = [
  'Timestamp', 'Domain', 'Record type', 'Device', 'Client address', 'Client ID',
  'Outcome', 'Filtering reason', 'DNS result', 'Response time (ms)', 'Upstream resolver',
  'Cached', 'Matched rules', 'DNS answers',
];

extension AdGuardQueryLogExporter on AdGuardQueryLogReader {
  Future<QueryLogExport> export(
    Directory directory,
    QueryLogFilter filter,
    QueryLogExportFormat format,
    void Function(int) onProgress, {
    CancelToken? token,
  }) async {
    File? partial;
    try {
      if (!directory.existsSync()) directory.createSync(recursive: true);
      final now = DateTime.now();
      final expiry = now.subtract(const Duration(days: 1));
      for (final previous in directory.listSync()) {
        final name = previous.uri.pathSegments.isEmpty ? '' : previous.uri.pathSegments.last;
        if (previous is File && name.startsWith(_exportPrefix) && previous.lastModifiedSync().isBefore(expiry)) {
          try {
            previous.deleteSync();
          } catch (_) {}
        }
      }
      String two(int v) => v.toString().padLeft(2, '0');
      final stamp = '${now.year}${two(now.month)}${two(now.day)}-${two(now.hour)}${two(now.minute)}${two(now.second)}';
      final rand = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
      final file = File('${directory.path}/$_exportPrefix$stamp-$rand.${format.extension}');
      partial = file;
      final sink = file.openWrite(encoding: utf8);
      var count = 0;
      try {
        if (format == QueryLogExportFormat.csv) {
          sink.write(csvRow(exportHeaders));
        } else {
          sink.write('ZashFi DNS query log\n\n');
        }
        await forEachRetainedPage(filter, (queries) async {
          for (final q in queries) {
            if (token?.isCancelled ?? false) throw const QueryLogExportException('Export cancelled.');
            sink.write(queryExportText(q, format));
          }
          count += queries.length;
          onProgress(count);
        }, token: token);
      } finally {
        await sink.close();
      }
      if (count == 0) throw const QueryLogExportException('No retained queries match this export.');
      return QueryLogExport(file, count);
    } catch (_) {
      try {
        if (partial != null && partial.existsSync()) partial.deleteSync();
      } catch (_) {}
      rethrow;
    }
  }
}

String queryExportText(AdGuardQueryLogItem q, QueryLogExportFormat format) {
  final fields = [
    q.time, q.unicodeName ?? q.questionName, q.questionType, q.clientName ?? '',
    q.client, q.clientId ?? '', q.outcomeLabel, q.reason, q.responseStatus ?? '',
    q.elapsedMs, q.upstream ?? '', q.cached?.toString() ?? '', q.rules.join('\n'),
    q.answers.map((a) => '${a.type} ${a.value}${a.ttlSeconds != null ? ' (TTL ${a.ttlSeconds}s)' : ''}').join('\n'),
  ];
  switch (format) {
    case QueryLogExportFormat.csv:
      return csvRow(fields);
    case QueryLogExportFormat.text:
      final out = StringBuffer();
      for (var i = 0; i < exportHeaders.length; i++) {
        final value = fields[i];
        if (value.isNotBlank) {
          final lines = value.split(RegExp(r'\r\n|\n|\r')).join('\n    ');
          out.write('${exportHeaders[i]}: $lines\n');
        }
      }
      out.write('\n');
      return out.toString();
  }
}

/// One CSV row. Domains, labels and rule text are data: a leading = + - @ (or their
/// full-width forms) gets a ' so a spreadsheet never reads it as a formula.
String csvRow(List<String> fields) {
  final cells = fields.map((value) {
    var i = 0;
    while (i < value.length && (value[i].trim().isEmpty || value[i] == '﻿')) {
      i++;
    }
    final first = i < value.length ? value[i] : null;
    final escaped = value.replaceAll('"', '""');
    final prefix = (first != null && '=+-@＝＋－＠'.contains(first)) ? "'" : '';
    return '"$prefix$escaped"';
  });
  return '${cells.join(',')}\r\n';
}
