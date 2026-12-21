import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../core/net/guarded_http.dart';
import '../../core/ubus/ubus_client.dart';
import '../../core/util/json.dart';
import '../home/home_repository.dart';
import '../router/router_reader.dart';

/*
 * Router calls for the backup, restore and app store screens. Like RouterReader and RouterWriter,
 * every call is checked against a fixed list before it is sent.
 *
 * The calls are the ones LuCI's own pages make (openwrt/luci, Apache-2.0):
 * - Backup: POST /cgi-bin/cgi-backup with the session id (luci-mod-system view/system/flash.js,
 *   handleBackup; cgi-io "backup" in luci-mod-system's ACL).
 * - Restore: upload to /tmp/backup.tar.gz through /cgi-bin/cgi-upload, list it with
 *   `/bin/tar -tzf /tmp/backup.tar.gz`, then `/sbin/sysupgrade --restore-backup /tmp/backup.tar.gz`
 *   and `/sbin/reboot` (flash.js handleRestore / handleRestoreConfirm), or remove the upload.
 * - Packages: /usr/libexec/package-manager-call (luci-app-package-manager, 24.10 and newer) or
 *   /usr/libexec/opkg-call (luci-app-opkg, older), run through /cgi-bin/cgi-exec like LuCI's
 *   fs.exec_direct because the package lists are too big for a ubus reply.
 */

/// A command the toolbox may run: (path, arguments).
typedef ToolCommand = (String, List<String>);

class RouterToolbox {
  RouterToolbox(this._http, this._origin, this._token, this._caller);

  final GuardedHttp _http;
  final String _origin;
  final String Function() _token;
  final UbusCaller _caller;

  static const uploadPath = '/tmp/backup.tar.gz';
  static const packageTools = ['/usr/libexec/package-manager-call', '/usr/libexec/opkg-call'];

  /// Package names as opkg and apk write them. Nothing that a shell or the tool could read as an option.
  static final packageName = RegExp(r'^[a-z0-9][a-z0-9+._-]{0,99}$');

  /// The ubus `file exec` calls this screen set may make.
  static bool isAllowedUbusExec(String command, List<String> params) => switch (command) {
        '/bin/tar' => params.length == 2 && params[0] == '-tzf' && params[1] == uploadPath,
        '/sbin/sysupgrade' => params.length == 2 && params[0] == '--restore-backup' && params[1] == uploadPath,
        '/sbin/reboot' => params.isEmpty,
        _ => false,
      };

  /// The cgi-exec commands: the package tool with one of its read or install actions.
  static bool isAllowedCgiExec(String command, List<String> params) {
    if (!packageTools.contains(command) || params.isEmpty) return false;
    final action = params.first;
    final rest = params.sublist(1);
    return switch (action) {
      'list-installed' || 'list-available' || 'update' => rest.isEmpty,
      'install' || 'remove' || 'upgrade' => rest.isNotEmpty &&
          rest.length <= 20 &&
          rest.every((p) => packageName.hasMatch(p) || (action == 'remove' && p == '--autoremove')),
      _ => false,
    };
  }

  Uri _cgi(String name) => Uri.parse('$_origin/cgi-bin/$name');

  static String _form(Map<String, String> fields) =>
      fields.entries.map((e) => '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}').join('&');

  /// cgi-io answers a refused session with 403 and a missing file or tool with 404.
  static Never _cgiFailure(HttpResult r) {
    if (r.statusCode == 403) throw const FeatureNotPermitted();
    if (r.statusCode == 404) throw const FeatureNotInstalled();
    throw UbusHttpError(r.statusCode, r.body.length > 200 ? r.body.substring(0, 200) : r.body);
  }

  Future<HttpResult> _post(Uri url, List<int> body, String contentType, Duration timeout) async {
    try {
      return await _http.send('POST', url, body: body, contentType: contentType, timeout: timeout);
    } on SocketException {
      throw const FeatureUnreachable();
    } on IOException catch (e) {
      if (isUnreachableError(e)) throw const FeatureUnreachable();
      rethrow;
    }
  }

  // ---- Backup and restore

  /// The router's settings as a .tar.gz archive (what LuCI's "Generate archive" downloads).
  Future<List<int>> downloadBackup() async {
    final r = await _post(_cgi('cgi-backup'), utf8.encode(_form({'sessionid': _token()})),
        'application/x-www-form-urlencoded', const Duration(minutes: 2));
    if (!r.isSuccessful) _cgiFailure(r);
    if (!looksLikeGzip(r.bodyBytes)) throw const FormatException('The router did not send a backup archive.');
    return r.bodyBytes;
  }

  /// Sends an archive to [uploadPath] (cgi-upload, as LuCI's restore button).
  Future<void> uploadBackup(List<int> archive) async {
    if (!looksLikeGzip(archive)) throw const FormatException('This file is not a router backup (.tar.gz).');
    final boundary = '----zashfi${math.Random.secure().nextInt(1 << 32).toRadixString(16)}';
    final body = BytesBuilder(copy: false)
      ..add(utf8.encode(_part(boundary, 'sessionid', _token())))
      ..add(utf8.encode(_part(boundary, 'filename', uploadPath)))
      ..add(utf8.encode('--$boundary\r\nContent-Disposition: form-data; name="filedata"; filename="backup.tar.gz"\r\n'
          'Content-Type: application/gzip\r\n\r\n'))
      ..add(archive)
      ..add(utf8.encode('\r\n--$boundary--\r\n'));
    final r = await _post(_cgi('cgi-upload'), body.takeBytes(), 'multipart/form-data; boundary=$boundary',
        const Duration(minutes: 2));
    if (!r.isSuccessful) _cgiFailure(r);
  }

  static String _part(String boundary, String name, String value) =>
      '--$boundary\r\nContent-Disposition: form-data; name="$name"\r\n\r\n$value\r\n';

  Future<ExecResult> _ubusExec(String command, List<String> params) async {
    if (!isAllowedUbusExec(command, params)) throw StateError('Not allowed: $command ${params.join(' ')}');
    try {
      final reply = await _caller.call('file', 'exec', {'command': command, 'params': params});
      return ExecResult(asIntOrNull(reply['code']) ?? 0, contentOf(reply['stdout']) ?? '', contentOf(reply['stderr']) ?? '');
    } on IOException catch (e) {
      throw RouterReader.classify(e, false);
    }
  }

  /// The files inside the uploaded archive, as the router's own tar reads them.
  Future<List<String>> listUploadedBackup() async {
    final r = await _ubusExec('/bin/tar', const ['-tzf', uploadPath]);
    if (r.code != 0) throw const FormatException('The router could not read this archive.');
    return r.stdout.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
  }

  /// Puts the archive's settings in place. The router must restart afterwards.
  Future<void> applyUploadedBackup() async {
    final r = await _ubusExec('/sbin/sysupgrade', const ['--restore-backup', uploadPath]);
    if (r.code != 0) throw FormatException('The router refused the backup (code ${r.code}). ${r.stderr}'.trim());
  }

  /// Restarts the router. The reply often never arrives, because it is already going down.
  Future<void> reboot() async {
    try {
      await _ubusExec('/sbin/reboot', const []);
    } on FeatureUnreachable {
      // expected
    }
  }

  /// Removes an upload that will not be restored.
  Future<void> discardUpload() async {
    try {
      await _caller.call('file', 'remove', {'path': uploadPath});
    } catch (_) {
      // Best effort: /tmp is emptied on the next restart anyway.
    }
  }

  // ---- Packages

  String? _packageTool;

  /// Runs the package tool through cgi-exec and returns what it printed.
  Future<String> _cgiExec(String command, List<String> params, {Duration timeout = const Duration(minutes: 2)}) async {
    if (!isAllowedCgiExec(command, params)) throw StateError('Not allowed: $command ${params.join(' ')}');
    // fs.exec_direct's quoting: backslashes and whitespace escaped, then URL-encoded.
    String esc(String s) => s.replaceAll(r'\', r'\\').replaceAllMapped(RegExp(r'\s'), (m) => '\\${m[0]}');
    final line = [command, ...params].map(esc).join(' ');
    final r = await _post(_cgi('cgi-exec'), utf8.encode(_form({'sessionid': _token(), 'command': line, 'stderr': '0'})),
        'application/x-www-form-urlencoded', timeout);
    if (!r.isSuccessful) _cgiFailure(r);
    return r.body;
  }

  /// Finds which package tool the router has (LuCI's software page provides it).
  Future<String> packageTool() async {
    final known = _packageTool;
    if (known != null) return known;
    var refused = false;
    for (final tool in packageTools) {
      try {
        // A tool that is missing prints nothing; one the login may not run is refused (403).
        if ((await _cgiExec(tool, const ['list-installed'])).trim().isEmpty) continue;
        return _packageTool = tool;
      } on FeatureNotInstalled {
        continue;
      } on FeatureNotPermitted {
        refused = true;
        continue;
      }
    }
    throw refused ? const FeatureNotPermitted() : const FeatureNotInstalled();
  }

  Future<String> listInstalled() async => _cgiExec(await packageTool(), const ['list-installed']);

  Future<String> listAvailable() async => _cgiExec(await packageTool(), const ['list-available']);

  /// Downloads the latest catalogue from the package servers.
  Future<PackageRun> refreshCatalogue() async => PackageRun.parse(await _cgiExec(await packageTool(), const ['update'],
      timeout: const Duration(minutes: 3)));

  Future<PackageRun> install(List<String> names) async =>
      PackageRun.parse(await _cgiExec(await packageTool(), ['install', ...names], timeout: const Duration(minutes: 5)));

  Future<PackageRun> remove(List<String> names) async => PackageRun.parse(
      await _cgiExec(await packageTool(), ['remove', '--autoremove', ...names], timeout: const Duration(minutes: 3)));

  /// The older opkg-call has no "upgrade"; installing an installed package upgrades it there.
  Future<PackageRun> upgrade(List<String> names) async {
    final tool = await packageTool();
    final action = tool.endsWith('/opkg-call') ? 'install' : 'upgrade';
    return PackageRun.parse(await _cgiExec(tool, [action, ...names], timeout: const Duration(minutes: 5)));
  }

  static bool looksLikeGzip(List<int> b) => b.length > 18 && b[0] == 0x1f && b[1] == 0x8b;
}

/// What an install, remove, upgrade or catalogue refresh reported (package-manager-call's JSON).
class PackageRun {
  const PackageRun(this.code, this.stdout, this.stderr, {this.goalReached = false});
  final int code;
  final String stdout, stderr;
  bool get ok => code == 0;

  /// The packages ended up as asked even though the tool reported errors. apk counts problems
  /// with any installed package ("5 errors; 48 MiB in 137 packages"), not only the ones asked for.
  final bool goalReached;

  PackageRun reached() => PackageRun(code, stdout, stderr, goalReached: true);

  String get log => [stdout.trim(), stderr.trim()].where((s) => s.isNotEmpty).join('\n');

  static PackageRun parse(String body) {
    try {
      final o = asObj(jsonDecode(body));
      if (o != null) {
        return PackageRun(asIntOrNull(o['code']) ?? -1, contentOf(o['stdout']) ?? '', contentOf(o['stderr']) ?? '');
      }
    } catch (_) {}
    return PackageRun(-1, '', body.trim());
  }
}
