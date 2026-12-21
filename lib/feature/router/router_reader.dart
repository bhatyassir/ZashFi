import 'dart:io';

import '../../core/ubus/ubus_client.dart';
import '../../core/util/json.dart';
import '../home/home_parsers.dart';
import '../home/home_repository.dart';
import '../toolkit/speed_limits.dart';
import '../toolkit/temperature.dart';
import 'diagnostics.dart';
import 'wifi_radio.dart';

/// Why a feature screen could not be read. Maps onto the six screen states.
sealed class FeatureLoadException implements Exception {
  const FeatureLoadException(this.message);
  final String message;
  @override
  String toString() => message;
}

class FeatureSessionExpired extends FeatureLoadException {
  const FeatureSessionExpired() : super('Session expired');
}

class FeatureNotPermitted extends FeatureLoadException {
  const FeatureNotPermitted() : super('Not permitted');
}

class FeatureNotInstalled extends FeatureLoadException {
  const FeatureNotInstalled() : super('Not installed');
}

class FeatureUnreachable extends FeatureLoadException {
  const FeatureUnreachable() : super('Router unreachable');
}

/// One section of a UCI config: `.type`, `.name` and options (single values become one-item lists).
class UciSection {
  const UciSection(this.id, this.type, this.options);
  final String id, type;
  final Map<String, List<String>> options;

  String? opt(String name) => options[name]?.firstOrNull;
  List<String> list(String name) => options[name] ?? const [];

  /// UCI booleans: "1", "true", "on", "yes".
  bool flag(String name, [bool fallback = false]) {
    final v = opt(name)?.toLowerCase();
    if (v == null) return fallback;
    return v == '1' || v == 'true' || v == 'on' || v == 'yes' || v == 'enabled';
  }
}

class UciConfig {
  const UciConfig(this.sections);
  final List<UciSection> sections;

  List<UciSection> ofType(String type) => sections.where((s) => s.type == type).toList();
  UciSection? byId(String id) => sections.firstWhereOrNull((s) => s.id == id);

  /// Parses the reply of `uci get {"config": <name>}`.
  static UciConfig parse(JsonMap reply) {
    final values = asObj(reply['values']);
    if (values == null) return const UciConfig([]);
    final indexed = <(int, UciSection)>[];
    for (final MapEntry(key: id, value: element) in values.entries) {
      final obj = asObj(element);
      final type = obj == null ? null : contentOf(obj['.type']);
      if (obj == null || type == null) continue;
      final options = <String, List<String>>{
        for (final MapEntry(:key, :value) in obj.entries)
          if (!key.startsWith('.')) key: _asStringList(value),
      };
      indexed.add((asIntOrNull(obj['.index']) ?? 1 << 31, UciSection(id, type, options)));
    }
    // A stable sort: the same order as Kotlin's sortedBy.
    final ordered = [for (var i = 0; i < indexed.length; i++) (i, indexed[i])]
      ..sort((a, b) {
        final c = a.$2.$1.compareTo(b.$2.$1);
        return c != 0 ? c : a.$1.compareTo(b.$1);
      });
    return UciConfig([for (final o in ordered) o.$2.$2]);
  }

  static List<String> _asStringList(Object? v) {
    if (v is List) return v.mapNotNull(contentOf);
    final c = contentOf(v);
    return c == null ? const [] : [c];
  }
}

/// Reply of `file exec`: exit code and output (rpcd-mod-file).
class ExecResult {
  const ExecResult(this.code, this.stdout, this.stderr);
  final int code;
  final String stdout, stderr;
}

/// The only way the native feature screens read the router. READ-ONLY: every call is checked
/// against [isAllowedRead] before it is sent, and anything else is refused in the app.
class RouterReader {
  RouterReader(this._caller);
  final UbusCaller _caller;

  /// UCI configs the feature screens may read. `uci get` only.
  static const uciConfigs = {
    'dhcp', 'firewall', 'network', 'ddns', 'mwan3', 'upnpd', 'sqm', 'openvpn', //
    'system', 'uhttpd', 'minidlna', 'ksmbd', 'samba4', 'adblock', 'banip',
  };

  static const _fixedReads = {
    'system board',
    'system info',
    'network.interface dump',
    'network.device status',
    'network.wireless status',
    'luci-rpc getWirelessDevices',
    'luci-rpc getHostHints',
    'luci-rpc getDHCPLeases',
    'untangled.mesh info',
    'untangled.mesh status',
    'untangled.mesh nodes',
    'rc list',
    'luci-rpc getNetworkDevices',
    'luci.wireguard getWgInstances',
    'session access',
    'luci getTimezones',
    'luci getConntrackList',
  };

  /// Files that may be read.
  static const fileReads = {'/proc/mounts', '/proc/stat', '/proc/net/nf_conntrack'};

  /// Commands that only print information. Exactly these, with exactly these arguments.
  static const execReads = <(String, List<String>)>[
    ('/usr/bin/vnstat', ['--json']),
    ('/usr/sbin/nlbw', ['-c', 'json', '-g', 'ip,mac', '-o', 'rx_bytes']),
    ('/usr/sbin/tailscale', ['status', '--json']),
    ('/usr/bin/tailscale', ['status', '--json']),
    ('/usr/bin/apk', ['list', '-I']),
    ('/bin/opkg', ['list-installed']),
    ('/bin/dmesg', ['-r']),
    SpeedLimits.check,
    ...conntrackReads,
    ...neighbourReads,
    ...bridgeReads,
  ];

  /// The whole connection table; a plain file read of it stops at 4 KB.
  static const conntrackReads = <(String, List<String>)>[
    ('/bin/cat', ['/proc/net/nf_conntrack']),
  ];

  /// Which hardware address holds each address, and how recently it answered.
  static const neighbourReads = <(String, List<String>)>[
    ('/sbin/ip', ['neigh', 'show']),
    ('/usr/sbin/ip', ['neigh', 'show']),
  ];

  /// Which network port each hardware address was last seen on.
  static const bridgeReads = <(String, List<String>)>[
    ('/usr/sbin/bridge', ['fdb', 'show']),
    ('/sbin/bridge', ['fdb', 'show']),
  ];

  static bool isExecRead(String command, List<String> params) =>
      execReads.any((e) => e.$1 == command && sameList(e.$2, params));

  static const logLines = 200;

  static bool isAllowedRead(String ubusObject, String method, JsonMap args) {
    if (ubusObject.startsWith('hostapd.')) {
      return method == 'get_clients' && HomeParsers.isSafeIfname(ubusObject.removePrefix('hostapd.')) && args.isEmpty;
    }
    switch ('$ubusObject $method') {
      case 'uci get':
        final config = asStr(args['config']);
        return args.length == 1 && config != null && uciConfigs.contains(config);
      case 'file read':
        final path = asStr(args['path']);
        return args.length == 1 && path != null && (fileReads.contains(path) || path == SpeedLimits.path || Temperatures.isAllowedPath(path));
      case 'file exec':
        final command = asStr(args['command']);
        final raw = asArr(args['params']);
        if (command == null || raw == null || raw.any((p) => p is! String)) return false;
        final params = raw.cast<String>();
        return args.length == 2 && (isExecRead(command, params) || Diagnostics.isAllowed(command, params));
      case 'log read':
        return args.length == 2 && args['lines'] == logLines && args['stream'] == false;
      case 'luci getRealtimeStats':
        final device = asStr(args['device']);
        return args.length == 2 && args['mode'] == 'interface' && device != null && HomeParsers.isSafeIfname(device);
      case 'iwinfo scan' || 'iwinfo freqlist' || 'iwinfo txpowerlist' || 'iwinfo countrylist':
        final device = asStr(args['device']);
        return args.length == 1 && device != null && WifiRadio.isRadioName(device);
      case 'iwinfo assoclist':
        final device = asStr(args['device']);
        return args.length == 1 && device != null && HomeParsers.isSafeIfname(device);
    }
    return _fixedReads.contains('$ubusObject $method') && args.isEmpty;
  }

  /// Maps a failed call to a screen state. An expired session answers "access denied", so
  /// [sessionGate] marks the first call of a screen, where access denied means the session ended.
  static FeatureLoadException classify(IOException e, bool sessionGate) {
    if (isUbusConnectionProblem(e)) return const FeatureUnreachable();
    if (e is UbusAccessDenied) return sessionGate ? const FeatureSessionExpired() : const FeatureNotPermitted();
    return const FeatureNotInstalled();
  }

  Future<JsonMap> _send(String ubusObject, String method, JsonMap args) {
    if (!isAllowedRead(ubusObject, method, args)) {
      throw StateError('Read-only screens may not call $ubusObject $method');
    }
    return _caller.call(ubusObject, method, args);
  }

  /// A call the screen needs. Failures become [FeatureLoadException].
  Future<JsonMap> required(String ubusObject, String method, [JsonMap args = const {}, bool sessionGate = false]) async {
    try {
      return await _send(ubusObject, method, args);
    } on IOException catch (e) {
      throw classify(e, sessionGate);
    }
  }

  /// A call the screen can live without: null when the router lacks or refuses it. Connection loss still fails.
  Future<JsonMap?> optional(String ubusObject, String method, [JsonMap args = const {}]) async {
    try {
      return await _send(ubusObject, method, args);
    } on IOException catch (e) {
      final failure = classify(e, false);
      if (failure is FeatureUnreachable) throw failure;
      return null;
    }
  }

  Future<UciConfig?> uci(String config, {bool required = true, bool sessionGate = false}) async {
    final args = {'config': config};
    final reply = required ? await this.required('uci', 'get', args, sessionGate) : await optional('uci', 'get', args);
    return reply == null ? null : UciConfig.parse(reply);
  }

  Future<UciConfig> uciRequired(String config) async => (await uci(config))!;

  Future<String?> readFile(String path) async => asStr((await optional('file', 'read', {'path': path}))?['data']);

  /// Runs one of [execReads]. Null when the command is missing or not permitted on the router.
  Future<ExecResult?> exec(String command, List<String> params) async {
    final reply = await optional('file', 'exec', {'command': command, 'params': params});
    if (reply == null) return null;
    return ExecResult(asIntOrNull(reply['code']) ?? 0, contentOf(reply['stdout']) ?? '', contentOf(reply['stderr']) ?? '');
  }

  /// Tries each command in turn; returns the first that printed something (or exited 0).
  Future<ExecResult?> execFirst(List<(String, List<String>)> commands) async {
    for (final (command, params) in commands) {
      final result = await exec(command, params);
      if (result == null) continue;
      if (result.code == 0 || result.stdout.isNotBlank) return result;
    }
    return null;
  }

  /// Any signed-in session may read the board; "access denied" here means the session ended.
  Future<void> gate() async {
    await required('system', 'board', const {}, true);
  }

  Future<JsonMap?> readLog() => optional('log', 'read', {'lines': logLines, 'stream': false});
}

bool sameList<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
