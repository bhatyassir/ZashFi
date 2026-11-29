import '../../core/util/json.dart';
import 'home_parsers.dart';

/// Router identity, from `system board`.
class BoardInfo {
  const BoardInfo({required this.model, required this.hostname, required this.firmware});
  final String model, hostname, firmware;
}

/// One reading of the first line of /proc/stat. CPU use needs two of these.
class CpuSample {
  const CpuSample({required this.busy, required this.total});
  final int busy, total;
}

/// State of the internet (WAN) connection, from `network.interface dump`.
class WanStatus {
  const WanStatus(
      {required this.up,
      required this.proto,
      required this.device,
      required this.ipv4,
      required this.gateway,
      required this.uptimeSec});
  final bool up;
  final String proto, device;
  final String? ipv4, gateway;
  final int uptimeSec;
}

/// Connected devices, counted the way UnTangled counts them. [wifiKnown] is false when the
/// router's Wi-Fi did not answer, so the Wi-Fi / wired split is unknown.
class ClientSummary {
  const ClientSummary({required this.total, required this.wifi, required this.wired, required this.wifiKnown});
  final int total, wifi, wired;
  final bool wifiKnown;

  @override
  bool operator ==(Object o) =>
      o is ClientSummary && o.total == total && o.wifi == wifi && o.wired == wired && o.wifiKnown == wifiKnown;
  @override
  int get hashCode => Object.hash(total, wifi, wired, wifiKnown);
}

/// Byte counters of one network device since the router started.
class TrafficCounters {
  const TrafficCounters({required this.rxBytes, required this.txBytes});
  final int rxBytes, txBytes;
}

/// Parts of Home that could not be read, without failing the whole screen.
enum HomeNotice { clientsFeatureMissing, clientsNotPermitted }

/// A (name, up) pair for a network link.
typedef LinkUp = (String, bool);

/// One raw reading of the router. Rates and CPU % are worked out from two readings.
class HomeReading {
  const HomeReading({
    required this.board,
    required this.uptimeSec,
    required this.memUsedPct,
    required this.cpu,
    required this.wan,
    required this.clients,
    required this.wanCounters,
    this.notices = const {},
    this.interfaces = const [],
    this.radios = const [],
  });
  final BoardInfo board;
  final int uptimeSec, memUsedPct;
  final CpuSample? cpu;
  final WanStatus wan;
  final ClientSummary? clients;
  final TrafficCounters? wanCounters;
  final Set<HomeNotice> notices;
  final List<LinkUp> interfaces;
  final List<RadioSummary> radios;
}

/// One Wi-Fi network for the Home cards.
class RadioSummary {
  const RadioSummary(
      {required this.ssid, required this.band, required this.channel, required this.up, this.clients, this.key});
  final String ssid;

  /// "2.4 GHz", "5 GHz", "6 GHz" or "".
  final String band;
  final String channel;
  final bool up;

  /// Devices on this network, or null when unknown.
  final int? clients;
  final WifiNetworkKey? key;

  RadioSummary copyWith({bool? up}) =>
      RadioSummary(ssid: ssid, band: band, channel: channel, up: up ?? this.up, clients: clients, key: key);
}

class WifiNetworkKey {
  const WifiNetworkKey(this.radio, this.section, this.ifname);
  final String radio;
  final String? section, ifname;

  bool matches(WifiNetworkKey other) =>
      radio == other.radio &&
      ((section != null && other.section != null) ? section == other.section : ifname != null && ifname == other.ifname);

  static WifiNetworkKey? from(String radio, String? section, String? ifname) {
    final config = section?.nullIfBlank;
    final runtime = (ifname != null && HomeParsers.isSafeIfname(ifname)) ? ifname : null;
    return (config != null || runtime != null) ? WifiNetworkKey(radio, config, runtime) : null;
  }

  @override
  bool operator ==(Object o) => o is WifiNetworkKey && o.radio == radio && o.section == section && o.ifname == ifname;
  @override
  int get hashCode => Object.hash(radio, section, ifname);
}

/// Everything the Home screen shows.
class HomeDashboard {
  const HomeDashboard({
    required this.routerName,
    required this.firmware,
    required this.internetUp,
    required this.wanIp,
    required this.uptimeText,
    required this.memUsedPct,
    required this.cpuUsedPct,
    required this.clients,
    required this.downloadBps,
    required this.uploadBps,
    required this.downloadHistoryBps,
    this.uploadHistoryBps = const [],
    this.historyTimesMs = const [],
    required this.historySpanSec,
    required this.totalBytesSinceStart,
    required this.notices,
    required this.stale,
    this.interfaces = const [],
    this.radios = const [],
  });
  final String routerName, firmware;
  final bool internetUp;
  final String? wanIp;
  final String uptimeText;
  final int memUsedPct;
  final int? cpuUsedPct;
  final ClientSummary? clients;
  final double? downloadBps, uploadBps;
  final List<double> downloadHistoryBps, uploadHistoryBps;
  final List<int> historyTimesMs;
  final int historySpanSec;
  final int? totalBytesSinceStart;
  final Set<HomeNotice> notices;
  final bool stale;
  final List<LinkUp> interfaces;
  final List<RadioSummary> radios;

  HomeDashboard copyWith({
    bool? stale,
    List<RadioSummary>? radios,
    double? downloadBps,
    double? uploadBps,
    List<double>? downloadHistoryBps,
    List<double>? uploadHistoryBps,
    List<int>? historyTimesMs,
    int? historySpanSec,
    int? totalBytesSinceStart,
  }) =>
      HomeDashboard(
        routerName: routerName,
        firmware: firmware,
        internetUp: internetUp,
        wanIp: wanIp,
        uptimeText: uptimeText,
        memUsedPct: memUsedPct,
        cpuUsedPct: cpuUsedPct,
        clients: clients,
        downloadBps: downloadBps ?? this.downloadBps,
        uploadBps: uploadBps ?? this.uploadBps,
        downloadHistoryBps: downloadHistoryBps ?? this.downloadHistoryBps,
        uploadHistoryBps: uploadHistoryBps ?? this.uploadHistoryBps,
        historyTimesMs: historyTimesMs ?? this.historyTimesMs,
        historySpanSec: historySpanSec ?? this.historySpanSec,
        totalBytesSinceStart: totalBytesSinceStart ?? this.totalBytesSinceStart,
        notices: notices,
        stale: stale ?? this.stale,
        interfaces: interfaces,
        radios: radios ?? this.radios,
      );
}

sealed class HomeUiState {
  const HomeUiState();
}

class HomeLoading extends HomeUiState {
  const HomeLoading();
}

class HomeLoaded extends HomeUiState {
  const HomeLoaded(this.dashboard);
  final HomeDashboard dashboard;
}

class HomeDemoData extends HomeUiState {
  const HomeDemoData(this.dashboard);
  final HomeDashboard dashboard;
}

class HomeFeatureNotInstalled extends HomeUiState {
  const HomeFeatureNotInstalled();
}

class HomeNotPermitted extends HomeUiState {
  const HomeNotPermitted();
}

class HomeRouterUnreachable extends HomeUiState {
  const HomeRouterUnreachable();
}

class HomeSessionExpired extends HomeUiState {
  const HomeSessionExpired();
}

/// Why a reading failed.
sealed class HomeLoadException implements Exception {
  const HomeLoadException(this.message);
  final String message;
  @override
  String toString() => message;
}

class HomeSessionExpiredException extends HomeLoadException {
  const HomeSessionExpiredException() : super('Session expired');
}

class HomeNotPermittedException extends HomeLoadException {
  const HomeNotPermittedException() : super('Not permitted');
}

class HomeFeatureNotInstalledException extends HomeLoadException {
  const HomeFeatureNotInstalledException() : super('Feature not installed');
}

class HomeUnreachableException extends HomeLoadException {
  const HomeUnreachableException() : super('Router unreachable');
}
