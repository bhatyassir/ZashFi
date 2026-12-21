import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../net/address_guard.dart';
import '../net/guarded_http.dart';
import '../util/json.dart';

/// Errors from the router's ubus JSON-RPC endpoint.
sealed class UbusError implements IOException {
  const UbusError(this.message);
  final String message;
  @override
  String toString() => message;
}

class UbusNetworkError extends UbusError {
  UbusNetworkError(this.cause) : super('Network failure communicating with router: $cause');
  final Object cause;
}

class UbusHttpError extends UbusError {
  UbusHttpError(this.statusCode, this.body) : super('HTTP error $statusCode from router: $body');
  final int statusCode;
  final String body;
}

class UbusInvalidJson extends UbusError {
  UbusInvalidJson(this.rawResponse) : super('Malformed JSON response from router: $rawResponse');
  final String rawResponse;
}

/// Code 6 (UBUS_STATUS_PERMISSION_DENIED) or JSON-RPC -32002.
class UbusAccessDenied extends UbusError {
  UbusAccessDenied([this.code = 6, String? message])
      : super(message ?? 'Access denied / invalid credentials (code: $code)');
  final int code;
}

/// Code 4: not found or expired session.
class UbusSessionExpired extends UbusError {
  UbusSessionExpired([this.code = 4]) : super('Session expired or invalid (code: $code)');
  final int code;
}

/// Code 5: invalid argument or object not found.
class UbusObjectNotFound extends UbusError {
  UbusObjectNotFound([this.code = 5]) : super('Ubus object or method not found (code: $code)');
  final int code;
}

class UbusRpcError extends UbusError {
  UbusRpcError(this.code, String message) : super('Ubus RPC error (code: $code): $message');
  final int code;
}

class UbusSession {
  const UbusSession({required this.token, required this.timeoutSeconds, this.username = 'root'});
  final String token;
  final int timeoutSeconds;
  final String username;
}

/// JSON-RPC client for OpenWrt's `/ubus` (rpcd through uhttpd).
class UbusClient {
  UbusClient(this._http);
  final GuardedHttp _http;
  int _requestId = 1;

  static const anonymousToken = '00000000000000000000000000000000';

  /// `session login` arguments (rpcd session.c: username, password, optional timeout in seconds).
  static JsonMap loginArgs(String username, String password, int? timeoutSeconds) => {
        'username': username,
        'password': password,
        if (timeoutSeconds != null) 'timeout': timeoutSeconds,
      };

  Future<UbusSession> login(String endpointUrl,
      {String username = 'root', required String password, int? timeoutSeconds}) async {
    final data = await call(endpointUrl, anonymousToken, 'session', 'login',
        args: loginArgs(username, password, timeoutSeconds));
    final token = contentOf(data['ubus_rpc_session']);
    if (token == null || token.isBlank) {
      throw UbusInvalidJson("Missing 'ubus_rpc_session' in login response");
    }
    final timeout = asIntOrNull(data['timeout']) ?? 300;
    final user = contentOf(asObj(data['data'])?['username']) ?? username;
    return UbusSession(token: token, timeoutSeconds: timeout, username: user);
  }

  Future<bool> destroySession(String endpointUrl, String token) async {
    try {
      await call(endpointUrl, token, 'session', 'destroy');
      return true;
    } catch (_) {
      return false;
    }
  }

  /// One JSON-RPC call. With [onSessionExpired], retries once with the refreshed token
  /// after "session expired" or "access denied".
  Future<JsonMap> call(
    String endpointUrl,
    String token,
    String ubusObject,
    String method, {
    Object args = const <String, dynamic>{},
    Future<String> Function()? onSessionExpired,
  }) async {
    try {
      return await _execute(endpointUrl, token, ubusObject, method, args);
    } on UbusError catch (e) {
      if (onSessionExpired != null && (e is UbusSessionExpired || e is UbusAccessDenied)) {
        final newToken = await onSessionExpired();
        return _execute(endpointUrl, newToken, ubusObject, method, args);
      }
      rethrow;
    }
  }

  Future<JsonMap> _execute(String endpointUrl, String token, String ubusObject, String method, Object args) async {
    final target = normalizeUbusUrl(endpointUrl);
    final id = _requestId++;
    final payload = jsonEncode({
      'jsonrpc': '2.0',
      'id': id,
      'method': 'call',
      'params': [token, ubusObject, method, args],
    });
    HttpResult response;
    try {
      response = await _http.send('POST', Uri.parse(target),
          body: utf8.encode(payload), contentType: 'application/json; charset=utf-8');
    } on AddressNotAllowedException {
      rethrow;
    } on UbusError {
      rethrow;
    } catch (e) {
      throw UbusNetworkError(e);
    }
    if (!response.isSuccessful) throw UbusHttpError(response.statusCode, response.body);
    return parseUbusResponse(response.body);
  }

  static JsonMap parseUbusResponse(String rawJson) {
    JsonMap root;
    try {
      root = asObj(jsonDecode(rawJson)) ?? (throw const FormatException());
    } catch (_) {
      throw UbusInvalidJson(rawJson);
    }
    final err = root['error'];
    if (err != null) {
      final errObj = asObj(err);
      final code = asIntOrNull(errObj?['code']) ?? -1;
      final msg = contentOf(errObj?['message']) ?? 'Unknown RPC error';
      if (code == -32002) throw UbusAccessDenied(code, msg);
      throw UbusRpcError(code, msg);
    }
    final result = asArr(root['result']);
    if (result == null) throw UbusInvalidJson("Response missing 'result' array: $rawJson");
    if (result.isEmpty) throw UbusInvalidJson("Empty 'result' array: $rawJson");
    final status = asIntOrNull(result[0]);
    if (status == null) throw UbusInvalidJson(rawJson);
    switch (status) {
      case 0:
        final data = result.length > 1 ? asObj(result[1]) : null;
        return data ?? <String, dynamic>{};
      case 4:
        throw UbusSessionExpired(4);
      case 5:
        throw UbusObjectNotFound(5);
      case 6:
        throw UbusAccessDenied(6);
      default:
        throw UbusRpcError(status, 'Ubus call failed with code $status');
    }
  }

  static String normalizeUbusUrl(String url) {
    final trimmed = url.trim();
    final parsed = Uri.tryParse(trimmed);
    if (parsed != null && (parsed.isScheme('http') || parsed.isScheme('https')) && parsed.host.isNotEmpty) {
      return parsed.replace(path: '/ubus', query: null, fragment: null).toString().replaceAll('?', '');
    }
    final withoutSlash = trimmed.removeSuffix('/');
    return withoutSlash.endsWith('/ubus') ? withoutSlash : '$withoutSlash/ubus';
  }
}

/// True for "could not reach it" errors anywhere in a wrapped error.
bool isConnectionFailure(Object e) {
  if (e is UbusNetworkError) return isConnectionFailure(e.cause);
  return isUnreachableError(e);
}

/// The wrapped cause chain of an error (outermost first).
List<Object> causeChain(Object e) {
  final out = <Object>[e];
  Object? current = e;
  for (var i = 0; i < 10; i++) {
    final next = switch (current) {
      UbusNetworkError(:final cause) => cause,
      HasCause(:final cause) => cause,
      _ => null,
    };
    if (next == null || identical(next, current)) break;
    out.add(next);
    current = next;
  }
  return out;
}

/// An error that wraps another one.
abstract interface class HasCause {
  Object? get cause;
}
