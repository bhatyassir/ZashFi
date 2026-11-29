import '../../core/adguard/adguard_client.dart';
import '../../core/adguard/adguard_error.dart';
import '../../core/util/json.dart';
import 'adguard_models.dart';
import 'adguard_query_log.dart';
import 'manage/adguard_manage.dart' show AgQueryFilter;

abstract class AdGuardRepository {
  Future<bool> probe();

  /// Default for repositories with no network detail (demo data, test fakes):
  /// one probe call and no diagnostic, so the UI never shows invented values.
  Future<AdGuardProbeResult> probeDetailed() async => AdGuardProbeResult(await probe());

  Future<AdGuardDashboard> loadDashboard();
  Future<AdGuardQueryLog> loadQueryLog({int limit = 50, int offset = 0, String? search});

  /// Query log filtered by AdGuard Home's `response_status` (all, filtered, blocked, ...).
  Future<AdGuardQueryLog> loadQueryLogFiltered(int limit, {String? search, String? responseStatus, String? olderThan}) =>
      loadQueryLog(limit: limit, search: search);

  Future<AdGuardQueryLogSettings> loadQueryLogSettings() async => const AdGuardQueryLogSettings();
  Future<List<AdGuardLogDevice>> loadQueryLogClients() async => const [];
  Future<void> setProtection(bool enabled, [int? durationMs]);
  Future<void> setSafeBrowsing(bool enabled);
}

/// Live HTTP/HTTPS repository. The unauthenticated discovery check runs before Basic Auth;
/// the password is provided on demand and held in memory only.
class HttpAdGuardRepository extends AdGuardRepository {
  HttpAdGuardRepository(this.client, this.baseUrl, this.username, this.passwordProvider);

  final AdGuardClient client;
  final String baseUrl;
  final String username;
  final String? Function() passwordProvider;

  String _password() => passwordProvider() ?? (throw const AdGuardUnauthorized('Password required'));

  @override
  Future<bool> probe() => client.probeEndpoint(baseUrl);

  @override
  Future<AdGuardProbeResult> probeDetailed() => client.probeEndpointDetailed(baseUrl);

  @override
  Future<AdGuardDashboard> loadDashboard() => client.loadDashboard(baseUrl, username, _password());

  @override
  Future<AdGuardQueryLog> loadQueryLog({int limit = 50, int offset = 0, String? search}) =>
      client.loadQueryLog(baseUrl, username, _password(), limit: limit, offset: offset, search: search);

  @override
  Future<AdGuardQueryLog> loadQueryLogFiltered(int limit, {String? search, String? responseStatus, String? olderThan}) =>
      client.loadQueryLog(baseUrl, username, _password(),
          limit: limit, search: search, olderThan: olderThan, responseStatus: responseStatus);

  @override
  Future<AdGuardQueryLogSettings> loadQueryLogSettings() => client.loadQueryLogSettings(baseUrl, username, _password());

  @override
  Future<List<AdGuardLogDevice>> loadQueryLogClients() => client.loadQueryLogClients(baseUrl, username, _password());

  @override
  Future<void> setProtection(bool enabled, [int? durationMs]) =>
      client.setProtection(baseUrl, username, _password(), enabled, durationMs);

  @override
  Future<void> setSafeBrowsing(bool enabled) => client.setSafeBrowsing(baseUrl, username, _password(), enabled);
}

/// Offline demo data matching docs/design/router-app-mock.html. No network calls.
class DemoAdGuardRepository extends AdGuardRepository {
  DemoAdGuardRepository({DateTime Function()? clock}) : _clock = clock ?? DateTime.now {
    _queryHistoryStarts = _nowSec() - 240;
  }

  final DateTime Function() _clock;
  bool _protectionEnabled = true;
  int _protectionPausedUntilMs = 0;
  bool _safeBrowsingEnabled = true;
  late final int _queryHistoryStarts;

  int _nowSec() => _clock().millisecondsSinceEpoch ~/ 1000;

  static final sampleQueries = [
    AdGuardQueryLogItem('', 'ads.example.test', 'A', '192.0.2.20',
        clientName: 'Smart TV', reason: 'FilteredBlackList', elapsedMs: '2.1', rules: const ['||ads.example.test^'],
        responseStatus: 'NXDOMAIN'),
    AdGuardQueryLogItem('', 'video.example.test', 'A', '192.0.2.20',
        clientName: 'Smart TV', elapsedMs: '8.4', responseStatus: 'NOERROR',
        upstream: 'https://resolver.example.test/dns-query', cached: false,
        answers: const [AdGuardDnsAnswer('A', '203.0.113.24', 60)]),
    AdGuardQueryLogItem('', 'tracker.example.test', 'A', '192.0.2.42',
        clientName: 'Pixel 8', reason: 'FilteredBlackList', elapsedMs: '1.9', rules: const ['||tracker.example.test^']),
    AdGuardQueryLogItem('', 'search.example.test', 'AAAA', '192.0.2.42', clientName: 'Pixel 8', elapsedMs: '9.1'),
    AdGuardQueryLogItem('', 'telemetry.example.test', 'A', '192.0.2.57',
        clientName: "Kid's tablet", reason: 'FilteredBlackList', elapsedMs: '3.2', rules: const ['||telemetry.example.test^']),
    AdGuardQueryLogItem('', 'news.example.test', 'A', '192.0.2.31',
        clientName: 'Office laptop', elapsedMs: '11.0', clientId: 'office-laptop'),
  ];

  @override
  Future<bool> probe() async => true;

  @override
  Future<AdGuardDashboard> loadDashboard() async {
    final now = _clock().millisecondsSinceEpoch;
    final paused = !_protectionEnabled && _protectionPausedUntilMs > now;
    return AdGuardDashboard(
      status: AdGuardStatus(
        version: 'v0.107.54',
        protectionEnabled: _protectionEnabled,
        protectionDisabledDurationMs: paused ? _protectionPausedUntilMs - now : 0,
        dnsAddresses: const ['192.168.1.1'],
        dnsPort: 53,
        httpPort: 3000,
        running: true,
      ),
      stats: const AdGuardStats(
        timeUnits: 'hours',
        numDnsQueries: 48213,
        numBlockedFiltering: 6127,
        numReplacedSafebrowsing: 42,
        numReplacedSafesearch: 18,
        numReplacedParental: 0,
        avgProcessingTimeSeconds: 0.009,
        dnsQueries: [18, 12, 10, 22, 48, 66, 58, 74, 100, 82, 61, 70],
        topQueriedDomains: [('example-1.test', 3450), ('example-2.test', 2120), ('example-3.test', 1890)],
        topBlockedDomains: [('ads.example.com', 1902), ('tracker.example.net', 1266), ('telemetry.example.org', 781)],
        topClients: [('Smart TV', 14880), ('Pixel 8', 11204), ("Kid's tablet", 6530)],
      ),
      statsConfig: const AdGuardStatsConfig(intervalDays: 1.0, enabled: true),
      filtering: const AdGuardFilteringStatus(enabled: true, activeFilterCount: 4, userRuleCount: 7),
      safeSearch: const AdGuardSafeSearchStatus(enabled: true, google: true, youtube: true),
      isCleartextHttp: false,
      safeBrowsingEnabled: _safeBrowsingEnabled,
      parentalEnabled: false,
    );
  }

  @override
  Future<AdGuardQueryLog> loadQueryLog({int limit = 50, int offset = 0, String? search}) async =>
      _queryLog(limit, search, null, null, offset);

  @override
  Future<AdGuardQueryLog> loadQueryLogFiltered(int limit, {String? search, String? responseStatus, String? olderThan}) async =>
      _queryLog(limit, search, responseStatus, olderThan, 0);

  AdGuardQueryLog _queryLog(int limit, String? search, String? responseStatus, String? olderThan, int offset) {
    final now = _nowSec();
    final olderSec = olderThan == null ? null : queryTimestamp(olderThan);
    final start = olderSec == null ? now : (olderSec.millisecondsSinceEpoch ~/ 1000 - 1 < now ? olderSec.millisecondsSinceEpoch ~/ 1000 - 1 : now);
    final oldest = _queryHistoryStarts > now - 900 ? _queryHistoryStarts : now - 900;
    final status = AgQueryFilter.values.firstWhereOrNull((f) => f.value == responseStatus) ?? AgQueryFilter.all;
    final filter = QueryLogFilter(null, search ?? '', status);
    final items = <AdGuardQueryLogItem>[];
    var skipped = 0;
    for (var stamp = start; stamp >= oldest && items.length < limit + 1; stamp--) {
      final query = sampleQueries[stamp % sampleQueries.length];
      if (!(filter.matches(query) && status.matchesLive(query))) continue;
      if (skipped < offset) {
        skipped++;
        continue;
      }
      items.add(query.copyWith(time: instantText(DateTime.fromMillisecondsSinceEpoch(stamp * 1000, isUtc: true))));
    }
    return AdGuardQueryLog(
      oldest: (items.length > limit && limit > 0) ? items[limit - 1].time : '',
      items: items.take(limit).toList(),
    );
  }

  @override
  Future<AdGuardQueryLogSettings> loadQueryLogSettings() async =>
      const AdGuardQueryLogSettings(enabled: true, anonymizeClientIp: false);

  @override
  Future<List<AdGuardLogDevice>> loadQueryLogClients() async =>
      sampleQueries.mapNotNull((q) => q.logDevice(allowAddress: true)).distinctBy((d) => d.identifier);

  @override
  Future<void> setProtection(bool enabled, [int? durationMs]) async {
    _protectionEnabled = enabled;
    _protectionPausedUntilMs = (!enabled && durationMs != null) ? _clock().millisecondsSinceEpoch + durationMs : 0;
  }

  @override
  Future<void> setSafeBrowsing(bool enabled) async => _safeBrowsingEnabled = enabled;
}
