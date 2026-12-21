import 'dart:convert';

import '../net/guarded_http.dart';
import 'adguard_error.dart';

/// Calls AdGuard Home's `/control` API. Only the paths in [AdGuardEndpoints] are allowed.
abstract interface class AdGuardCaller {
  Future<Object?> get(String path, [Map<String, String> query = const {}]);
  Future<Object?> send(String method, String path, [Object? body]);
}

/// The AdGuard Home calls the app may make. Paths and methods from AdGuard Home's
/// openapi/openapi.yaml (master, read 2026-11-17). Deliberately absent: software update, DHCP,
/// encryption (TLS), DNS server configuration, install, login/logout, profile.
class AdGuardEndpoints {
  AdGuardEndpoints._();

  static const reads = {
    '/status', '/stats', '/stats/config', '/querylog', '/querylog/config',
    '/filtering/status', '/filtering/check_host',
    '/safebrowsing/status', '/parental/status', '/safesearch/status',
    '/blocked_services/all', '/blocked_services/get',
    '/clients', '/access/list',
    '/rewrite/list', '/rewrite/settings',
    '/dns_info',
  };

  static const writes = {
    'POST /protection',
    'POST /safebrowsing/enable', 'POST /safebrowsing/disable',
    'POST /parental/enable', 'POST /parental/disable',
    'PUT /safesearch/settings',
    'POST /filtering/config', 'POST /filtering/add_url', 'POST /filtering/remove_url',
    'POST /filtering/set_url', 'POST /filtering/refresh', 'POST /filtering/set_rules',
    'PUT /blocked_services/update',
    'POST /clients/add', 'POST /clients/delete',
    'POST /access/set',
    'POST /rewrite/add', 'POST /rewrite/delete', 'PUT /rewrite/settings/update',
    'POST /cache_clear', 'POST /test_upstream_dns',
    'PUT /querylog/config/update', 'POST /querylog_clear',
    'PUT /stats/config/update', 'POST /stats_reset',
  };

  static bool isAllowedRead(String path) => reads.contains(path);
  static bool isAllowedWrite(String method, String path) => writes.contains('$method $path');
}

String basicAuth(String username, String password) =>
    'Basic ${base64.encode(utf8.encode('$username:$password'))}';

/// HTTP implementation over the app's guarded client (certificate pins, private addresses only).
class HttpAdGuardCaller implements AdGuardCaller {
  HttpAdGuardCaller(this.http, this.baseUrl, this.username, this.passwordProvider);

  final GuardedHttp http;
  final String baseUrl;
  final String username;
  final String? Function() passwordProvider;

  String _auth() {
    final password = passwordProvider();
    if (password == null) throw const AdGuardUnauthorized('Password required');
    return basicAuth(username, password);
  }

  @override
  Future<Object?> get(String path, [Map<String, String> query = const {}]) async {
    if (!AdGuardEndpoints.isAllowedRead(path)) throw StateError('AdGuard read not allowed: $path');
    var url = Uri.tryParse('$baseUrl/control$path');
    if (url == null || !url.hasAuthority) throw AdGuardHttpError(400, 'Malformed URL');
    if (query.isNotEmpty) url = url.replace(queryParameters: {...url.queryParameters, ...query});
    final text = await _execute('GET', url, null);
    return jsonDecode(text.trim().isEmpty ? 'null' : text);
  }

  @override
  Future<Object?> send(String method, String path, [Object? body]) async {
    if (!AdGuardEndpoints.isAllowedWrite(method, path)) {
      throw StateError('AdGuard write not allowed: $method $path');
    }
    final url = Uri.tryParse('$baseUrl/control$path');
    if (url == null || !url.hasAuthority) throw AdGuardHttpError(400, 'Malformed URL');
    final text = await _execute(method, url, body == null ? null : jsonEncode(body));
    if (text.trim().isEmpty) return null;
    try {
      return jsonDecode(text);
    } catch (_) {
      return null;
    }
  }

  Future<String> _execute(String method, Uri url, String? body) async {
    final auth = _auth();
    final HttpResult r;
    try {
      r = await http.send(
        method,
        url,
        headers: {'Authorization': auth, 'Accept': 'application/json'},
        body: body == null ? null : utf8.encode(body),
        contentType: body == null ? null : 'application/json',
      );
    } on AdGuardError {
      rethrow;
    } catch (e) {
      throw AdGuardUnreachable('Could not reach AdGuard Home', e);
    }
    return checkAdGuardReply(r, detailed: true);
  }
}

/// The body of a 200 reply, or the matching [AdGuardError].
String checkAdGuardReply(HttpResult r, {bool detailed = false}) {
  switch (r.statusCode) {
    case 200:
      return r.body;
    case 401:
      throw const AdGuardUnauthorized();
    case 429:
      throw AdGuardRateLimited(retryAfterSeconds: int.tryParse(r.header('Retry-After')?.trim() ?? ''));
    default:
      final text = detailed ? _take(r.body, 200) : '';
      throw AdGuardHttpError(r.statusCode, text.trim().isEmpty ? r.reasonPhrase : text);
  }
}

String _take(String s, int n) => s.length <= n ? s : s.substring(0, n);
