import 'dart:io';

import '../../core/ubus/ubus_client.dart';
import '../../core/util/json.dart';
import 'home_models.dart';
import 'home_parsers.dart';

/// Supplies readings for the Home screen. The real router and demo mode both implement it.
abstract class HomeRepository {
  /// Throws [HomeLoadException] when the reading cannot be made.
  Future<HomeReading> load();

  /// Hottest CPU sensor in millidegrees Celsius, or null if unavailable.
  Future<int?> loadCpuTemperature() async => null;

  /// Only the internet port's byte counters, read every second between full readings.
  Future<TrafficCounters?> loadCounters() async => null;
}

/// One ubus call. Kept as an interface so tests can answer from saved replies.
abstract interface class UbusCaller {
  Future<JsonMap> call(String ubusObject, String method, JsonMap args);
}

/// A caller from a function (tests and demo).
class FnUbusCaller implements UbusCaller {
  FnUbusCaller(this._fn);
  final Future<JsonMap> Function(String obj, String method, JsonMap args) _fn;
  @override
  Future<JsonMap> call(String ubusObject, String method, JsonMap args) => _fn(ubusObject, method, args);
}

/// Sends calls through the app's connection core (pinned certificate, address guard).
class UbusClientCaller implements UbusCaller {
  UbusClientCaller(this.ubusClient, this.endpointUrl, this.token);
  final UbusClient ubusClient;
  final String endpointUrl;
  final String token;

  @override
  Future<JsonMap> call(String ubusObject, String method, JsonMap args) =>
      ubusClient.call(endpointUrl, token, ubusObject, method, args: args);
}

bool isUbusConnectionProblem(Object e) =>
    e is! UbusError || e is UbusNetworkError || e is UbusHttpError || e is UbusInvalidJson;

/// Reads Home data from the router. READ-ONLY: it makes only the calls listed in [isAllowedCall].
class UbusHomeRepository extends HomeRepository {
  UbusHomeRepository(this._caller);
  final UbusCaller _caller;

  static const procStatPath = '/proc/stat';
  static const _thermalDirectory = '/sys/class/thermal';
  static const _maxThermalZones = 64;
  static final _thermalZoneName = RegExp(r'^thermal_zone[0-9]{1,4}$');
  static final _thermalFilePath = RegExp(r'^/sys/class/thermal/thermal_zone[0-9]{1,4}/(?:type|temp)$');
  static final _cpuZoneType = RegExp(r'^cpu(?:ss)?(?:[-_]?[0-9]+)?(?:[-_]thermal)?$', caseSensitive: false);

  static const _fixedCalls = {
    'system board',
    'system info',
    'file list',
    'file read',
    'network.interface dump',
    'network.device status',
    'network.wireless status',
    'luci-rpc getWirelessDevices',
    'luci-rpc getHostHints',
    'luci-rpc getDHCPLeases',
    'iwinfo assoclist',
  };

  /// True for the read-only calls Home may make. Everything else is refused before sending.
  static bool isAllowedCall(String ubusObject, String method, JsonMap args) {
    if (ubusObject.startsWith('hostapd.')) {
      return method == 'get_clients' && HomeParsers.isSafeIfname(ubusObject.removePrefix('hostapd.')) && args.isEmpty;
    }
    if (!_fixedCalls.contains('$ubusObject $method')) return false;
    if (ubusObject == 'file') {
      final path = args['path'];
      if (args.length != 1 || path is! String) return false;
      return method == 'list' ? path == _thermalDirectory : path == procStatPath || _thermalFilePath.hasMatch(path);
    }
    if (ubusObject == 'iwinfo') {
      final device = args['device'];
      return args.length == 1 && device is String && HomeParsers.isSafeIfname(device);
    }
    return args.isEmpty;
  }

  String? _wanDevice;
  List<String>? _cpuTemperaturePaths;

  @override
  Future<int?> loadCpuTemperature() async {
    try {
      final paths = _cpuTemperaturePaths ??= await _discoverCpuTemperaturePaths();
      int? best;
      for (final p in paths) {
        final v = int.tryParse(await _readThermalFile(p) ?? '');
        if (v != null && v >= -273150 && (best == null || v > best)) best = v;
      }
      return best;
    } on HomeUnreachableException {
      return null;
    }
  }

  Future<List<String>> _discoverCpuTemperaturePaths() async {
    final directory = await _optional('file', 'list', {'path': _thermalDirectory});
    final entries = asArr(directory?['entries']);
    if (entries == null) return [];
    final zones = entries
        .mapNotNull((e) => asStr(asObj(e)?['name']))
        .where(_thermalZoneName.hasMatch)
        .toSet()
        .take(_maxThermalZones);
    final out = <String>[];
    for (final zone in zones) {
      final path = '$_thermalDirectory/$zone';
      final type = await _readThermalFile('$path/type');
      if (type != null && _cpuZoneType.hasMatch(type)) out.add('$path/temp');
    }
    return out;
  }

  Future<String?> _readThermalFile(String path) async =>
      asStr((await _optional('file', 'read', {'path': path}))?['data'])?.trim();

  @override
  Future<TrafficCounters?> loadCounters() async {
    final device = _wanDevice;
    if (device == null) return null;
    try {
      return HomeParsers.parseDeviceCounters(await _send('network.device', 'status'), device);
    } on IOException {
      return null;
    }
  }

  Future<JsonMap> _send(String ubusObject, String method, [JsonMap args = const {}]) {
    if (!isAllowedCall(ubusObject, method, args)) throw StateError('Home may not call $ubusObject $method');
    return _caller.call(ubusObject, method, args);
  }

  Future<JsonMap> _required(String ubusObject, String method, {required bool sessionGate}) async {
    try {
      return await _send(ubusObject, method);
    } on IOException catch (e) {
      if (isUbusConnectionProblem(e)) throw const HomeUnreachableException();
      if (e is UbusSessionExpired) throw const HomeSessionExpiredException();
      if (e is UbusAccessDenied) {
        throw sessionGate ? const HomeSessionExpiredException() : const HomeNotPermittedException();
      }
      throw const HomeFeatureNotInstalledException();
    }
  }

  Future<JsonMap?> _optional(String ubusObject, String method,
      [JsonMap args = const {}, void Function(UbusError)? onRefused]) async {
    try {
      return await _send(ubusObject, method, args);
    } on IOException catch (e) {
      if (isUbusConnectionProblem(e)) throw const HomeUnreachableException();
      onRefused?.call(e as UbusError);
      return null;
    }
  }

  @override
  Future<HomeReading> load() async {
    final board = HomeParsers.parseBoard(await _required('system', 'board', sessionGate: true));
    final info = await _required('system', 'info', sessionGate: false);
    final dump = await _required('network.interface', 'dump', sessionGate: false);
    final wan = HomeParsers.parseWan(dump);
    _wanDevice = wan.device.nullIfBlank;

    final procStat = await _optional('file', 'read', {'path': procStatPath});
    final procStatText = asStr(procStat?['data']);
    final cpu = procStatText == null ? null : HomeParsers.parseCpuSample(procStatText);

    final deviceStatus = await _optional('network.device', 'status');
    final counters = deviceStatus == null ? null : HomeParsers.parseDeviceCounters(deviceStatus, wan.device);

    final notices = <HomeNotice>{};
    var refused = 0, denied = 0;
    void countRefusal(UbusError error) {
      refused++;
      if (error is UbusAccessDenied) denied++;
    }

    final hints = await _optional('luci-rpc', 'getHostHints', const {}, countRefusal);
    final leases = await _optional('luci-rpc', 'getDHCPLeases', const {}, countRefusal);

    ClientSummary? clients;
    var radios = <RadioSummary>[];
    if (refused == 2) {
      clients = null;
      notices.add(denied > 0 ? HomeNotice.clientsNotPermitted : HomeNotice.clientsFeatureMissing);
    } else {
      final wifi = await _readWifiClients();
      radios = wifi.radios;
      clients = HomeParsers.summarizeClients(
          hostHints: hints ?? const {}, dhcpLeases: leases ?? const {}, wifiMacs: wifi.macs, wifiOk: wifi.ok);
    }

    return HomeReading(
      board: board,
      uptimeSec: HomeParsers.parseUptimeSec(info),
      memUsedPct: HomeParsers.parseMemUsedPct(info),
      cpu: cpu,
      wan: wan,
      clients: clients,
      wanCounters: counters,
      notices: notices,
      interfaces: HomeParsers.parseInterfaces(dump),
      radios: radios,
    );
  }

  /// Which devices are on Wi-Fi, and whether Wi-Fi answered at all. Same order as UnTangled.
  Future<({Set<String> macs, bool ok, List<RadioSummary> radios})> _readWifiClients() async {
    final status = await _optional('network.wireless', 'status') ?? await _optional('luci-rpc', 'getWirelessDevices');
    if (status == null) return (macs: <String>{}, ok: false, radios: <RadioSummary>[]);
    final plan = HomeParsers.parseWirelessPlan(status);
    if (!plan.wifiAbsent && plan.accessPoints == 0) return (macs: <String>{}, ok: true, radios: <RadioSummary>[]);
    final perIfname = <String, int>{};
    final macs = <String>{};
    var answered = 0;
    for (final ifname in plan.ifnames) {
      final hostapd = await _optional('hostapd.$ifname', 'get_clients');
      final fromHostapd = hostapd == null ? null : HomeParsers.parseHostapdClients(hostapd);
      if (fromHostapd != null) {
        macs.addAll(fromHostapd);
        perIfname[ifname] = fromHostapd.length;
        answered++;
        continue;
      }
      final iw = await _optional('iwinfo', 'assoclist', {'device': ifname});
      if (iw != null) {
        final assoc = HomeParsers.parseIwinfoAssoc(iw);
        macs.addAll(assoc);
        perIfname[ifname] = assoc.length;
        answered++;
      }
    }
    return (macs: macs, ok: answered > 0, radios: HomeParsers.parseRadios(status, perIfname));
  }
}
