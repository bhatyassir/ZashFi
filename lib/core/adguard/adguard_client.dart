import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../feature/adguard/adguard_models.dart';
import '../../feature/adguard/adguard_parsers.dart';
import '../../feature/adguard/adguard_query_log.dart';
import '../net/guarded_http.dart';
import 'adguard_api.dart';
import 'adguard_error.dart';

/// Diagnostic result of probing an AdGuard Home endpoint. Contains no credentials or secrets.
class AdGuardProbeDiagnostic {
  const AdGuardProbeDiagnostic(this.targetHostPort, this.httpCodeOrException, this.socketConnected);
  final String targetHostPort;
  final String httpCodeOrException;
  final bool socketConnected;
}

class AdGuardProbeResult {
  const AdGuardProbeResult(this.isAdGuard, [this.diagnostic]);
  final bool isAdGuard;

  /// Null when the source has no network detail to report (demo data, fakes).
  final AdGuardProbeDiagnostic? diagnostic;
}

/// REST calls to an AdGuard Home instance.
///
/// 1. An unauthenticated probe of GET /control/status always runs before Basic Auth is sent.
/// 2. Credentials are never sent to unverified endpoints (e.g. the router's web server on port 80).
/// 3. Every call goes through [GuardedHttp] (private/Tailscale addresses only, pinned TLS).
/// 4. Passwords are held in memory only for the request and never logged.
/// 5. Empty-body POSTs (safe browsing) carry no Content-Type.
class AdGuardClient {
  AdGuardClient(this.http);
  final GuardedHttp http;

  Future<AdGuardProbeResult> probeEndpointDetailed(String baseUrl) async {
    final parsed = Uri.tryParse(baseUrl);
    final targetHostPort = (parsed != null && parsed.hasAuthority)
        ? '${parsed.host}:${parsed.hasPort ? parsed.port : (parsed.isScheme('https') ? 443 : 80)}'
        : baseUrl.replaceFirst(RegExp('^https?://'), '').split('/').first;
    final url = Uri.tryParse('$baseUrl/control/status');
    if (url == null || !url.hasAuthority) {
      return AdGuardProbeResult(false, AdGuardProbeDiagnostic(targetHostPort, 'Malformed URL', false));
    }
    try {
      final r = await http.get(url, headers: {'Accept': 'application/json'});
      switch (r.statusCode) {
        case 200:
          final body = r.body;
          final isJsonAdGuard = body.contains('"version"') &&
              (body.contains('"protection_enabled"') || body.contains('"dns_addresses"'));
          return AdGuardProbeResult(isJsonAdGuard, AdGuardProbeDiagnostic(
              targetHostPort, isJsonAdGuard ? 'HTTP 200' : 'HTTP 200 (Non-AdGuard content)', true));
        case 401:
          // AdGuard Home answers an unauthenticated /control/* request with a bare 401
          // (internal/home/authhttp.go). A 401 alone cannot prove the server is AdGuard, so it
          // means "present, sign-in needed"; the signed-in /control/status reply must still look
          // like AdGuard.
          return AdGuardProbeResult(true, AdGuardProbeDiagnostic(targetHostPort, 'HTTP 401', true));
        default:
          return AdGuardProbeResult(false, AdGuardProbeDiagnostic(targetHostPort, 'HTTP ${r.statusCode}', true));
      }
    } catch (e) {
      final notConnected = e is SocketException &&
          (e.osError != null || e.message.toLowerCase().contains('failed') || e.message.contains('Could not connect'));
      return AdGuardProbeResult(false,
          AdGuardProbeDiagnostic(targetHostPort, e.runtimeType.toString(), !(notConnected || e is TimeoutException)));
    }
  }

  Future<bool> probeEndpoint(String baseUrl) async => (await probeEndpointDetailed(baseUrl)).isAdGuard;

  Future<String> _get(Uri url, String auth) async {
    final HttpResult r;
    try {
      r = await http.get(url, headers: {'Authorization': auth, 'Accept': 'application/json'});
    } catch (e) {
      throw AdGuardUnreachable('Could not reach AdGuard Home', e);
    }
    return checkAdGuardReply(r);
  }

  Uri _url(String baseUrl, String path) {
    final u = Uri.tryParse('$baseUrl/control$path');
    if (u == null || !u.hasAuthority) throw AdGuardHttpError(400, 'Malformed URL');
    return u;
  }

  Future<AdGuardDashboard> loadDashboard(String baseUrl, String username, String password) async {
    // Unauthenticated discovery gate.
    if (!await probeEndpoint(baseUrl)) {
      throw AdGuardNotAdGuardHome('Endpoint $baseUrl is not recognisably AdGuard Home');
    }
    final auth = basicAuth(username, password);
    Future<String> get(String p) => _get(_url(baseUrl, p), auth);

    final status = AdGuardParsers.parseStatus(await get('/status'));
    final stats = AdGuardParsers.parseStats(await get('/stats'));
    Future<T> orElse<T>(Future<T> Function() f, T fallback) async {
      try {
        return await f();
      } catch (_) {
        return fallback;
      }
    }

    final statsConfig = await orElse(
        () async => AdGuardParsers.parseStatsConfig(await get('/stats/config')), const AdGuardStatsConfig(intervalKnown: false));
    final filtering = await orElse(
        () async => AdGuardParsers.parseFilteringStatus(await get('/filtering/status')), const AdGuardFilteringStatus());
    final safeSearch = await orElse(
        () async => AdGuardParsers.parseSafeSearchStatus(await get('/safesearch/status')), const AdGuardSafeSearchStatus());
    // Read-only status calls. A failure leaves the value unknown (null), never guessed.
    final safeBrowsing = await orElse<bool?>(
        () async => AdGuardParsers.parseEnabledFlag(await get('/safebrowsing/status')), null);
    final parental = await orElse<bool?>(() async => AdGuardParsers.parseEnabledFlag(await get('/parental/status')), null);
    return AdGuardDashboard(
      status: status,
      stats: stats,
      statsConfig: statsConfig,
      filtering: filtering,
      safeSearch: safeSearch,
      isCleartextHttp: baseUrl.startsWith('http://'),
      safeBrowsingEnabled: safeBrowsing,
      parentalEnabled: parental,
    );
  }

  /// [responseStatus] values from AdGuard Home internal/querylog/deprecated.go; "all" or null means no filter.
  Future<AdGuardQueryLog> loadQueryLog(
    String baseUrl,
    String username,
    String password, {
    int limit = 50,
    int offset = 0,
    String? search,
    String? olderThan,
    String? responseStatus,
  }) async {
    final query = <String, String>{'limit': '$limit'};
    if ((olderThan == null || olderThan.trim().isEmpty) && offset > 0) query['offset'] = '$offset';
    if (search != null && search.trim().isNotEmpty) query['search'] = search;
    if (olderThan != null && olderThan.trim().isNotEmpty) query['older_than'] = olderThan;
    if (responseStatus != null && responseStatus.trim().isNotEmpty && responseStatus != 'all') {
      query['response_status'] = responseStatus;
    }
    final url = _url(baseUrl, '/querylog').replace(queryParameters: query);
    return AdGuardParsers.parseQueryLog(await _get(url, basicAuth(username, password)));
  }

  Future<AdGuardQueryLogSettings> loadQueryLogSettings(String baseUrl, String username, String password) async =>
      AdGuardParsers.parseQueryLogSettings(await _get(_url(baseUrl, '/querylog/config'), basicAuth(username, password)));

  Future<List<AdGuardLogDevice>> loadQueryLogClients(String baseUrl, String username, String password) async =>
      AdGuardParsers.parseQueryLogClients(await _get(_url(baseUrl, '/clients'), basicAuth(username, password)));

  Future<void> setProtection(String baseUrl, String username, String password, bool enabled, [int? durationMs]) async {
    final payload = (durationMs != null && !enabled) ? {'enabled': false, 'duration': durationMs} : {'enabled': enabled};
    await _write(_url(baseUrl, '/protection'), basicAuth(username, password), utf8.encode(jsonEncode(payload)),
        'application/json; charset=utf-8');
  }

  Future<void> setSafeBrowsing(String baseUrl, String username, String password, bool enabled) async {
    // No Content-Type for an empty body.
    await _write(_url(baseUrl, '/safebrowsing/${enabled ? 'enable' : 'disable'}'), basicAuth(username, password), null, null);
  }

  Future<void> _write(Uri url, String auth, List<int>? body, String? contentType) async {
    final HttpResult r;
    try {
      r = await http.send('POST', url,
          headers: {'Authorization': auth, 'Accept': 'application/json'}, body: body, contentType: contentType);
    } catch (e) {
      throw AdGuardUnreachable('Could not execute write request to AdGuard Home', e);
    }
    checkAdGuardReply(r);
  }
}
