import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';

import '../router/feature_models.dart' show CancelToken;
import 'home_models.dart';
import 'home_parsers.dart';
import 'home_repository.dart';

/// Holds the Home screen state and refreshes it.
///
/// The screen runs [pollWhileActive] only while it is visible; when the screen goes away
/// it cancels the token and all router calls stop.
class HomeStateHolder {
  HomeStateHolder(this.repository, {this.demo = false, int Function()? nowMs})
      : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const refreshIntervalMs = 5000;

  /// CPU use needs two samples, so the second reading comes quickly (as UnTangled does).
  static const secondSampleDelayMs = 1000;

  /// Failed refreshes in a row before the last good values are replaced by an error.
  static const maxStaleRefreshes = 3;

  /// The chart gets a point every second between full readings.
  static const fastSampleMs = 1000;
  static const _cpuTemperatureRefreshMs = 15000;

  /// About three minutes of speed history at one point per second.
  static const maxHistoryPoints = 310;

  final HomeRepository repository;
  final bool demo;
  final int Function() _nowMs;

  final ValueNotifier<HomeUiState> state = ValueNotifier(const HomeLoading());
  final ValueNotifier<int?> cpuTemperature = ValueNotifier(null);

  CpuSample? _previousCpu;
  TrafficCounters? _previousCounters;
  int _previousCountersAtMs = 0;
  final _history = ListQueue<(int, double)>();
  final _uploadHistory = ListQueue<double>();
  HomeDashboard? _lastDashboard;
  int _failuresInARow = 0;

  /// True when refreshing again cannot help until the user does something.
  bool _needsUser() => switch (state.value) {
        HomeSessionExpired() || HomeNotPermitted() || HomeFeatureNotInstalled() => true,
        _ => false,
      };

  Future<void> _sleep(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

  Future<void> pollWhileActive(CancelToken token) async {
    await refresh();
    if (_needsUser() || token.isCancelled) return;
    final tempToken = CancelToken();
    unawaited(() async {
      while (!tempToken.isCancelled && !token.isCancelled) {
        try {
          final t = await repository.loadCpuTemperature();
          if (!tempToken.isCancelled) cpuTemperature.value = t;
        } catch (_) {}
        await _sleep(_cpuTemperatureRefreshMs);
      }
    }());
    try {
      await _sleep(secondSampleDelayMs);
      while (!token.isCancelled) {
        await refresh();
        if (_needsUser()) return;
        // Between full readings, poll the internet counters once a second.
        var waited = 0;
        while (waited + fastSampleMs < refreshIntervalMs) {
          await _sleep(fastSampleMs);
          if (token.isCancelled) return;
          waited += fastSampleMs;
          await _sampleCounters();
        }
        await _sleep(refreshIntervalMs - waited);
      }
    } finally {
      tempToken.cancel();
      cpuTemperature.value = null;
    }
  }

  void _publish(HomeDashboard d) => state.value = demo ? HomeDemoData(d) : HomeLoaded(d);

  /// One quick reading of the internet counters; updates speed and chart only.
  Future<void> _sampleCounters() async {
    TrafficCounters? counters;
    try {
      counters = await repository.loadCounters();
    } catch (_) {
      counters = null;
    }
    if (counters == null) return;
    final last = _lastDashboard;
    if (last == null || last.stale) return;
    final (down, up) = _addCounters(counters, _nowMs());
    if (down == null) return;
    final d = last.copyWith(
      downloadBps: down,
      uploadBps: up,
      downloadHistoryBps: _history.map((e) => e.$2).toList(),
      uploadHistoryBps: _uploadHistory.toList(),
      historyTimesMs: _history.map((e) => e.$1).toList(),
      historySpanSec: _spanSec(),
      totalBytesSinceStart: counters.rxBytes + counters.txBytes,
    );
    _lastDashboard = d;
    _publish(d);
  }

  int _spanSec() => _history.length >= 2 ? (_history.last.$1 - _history.first.$1) ~/ 1000 : 0;

  /// Works out the speed since the previous counters and adds it to the chart.
  (double?, double?) _addCounters(TrafficCounters? current, int now) {
    double? downloadBps, uploadBps;
    final previous = _previousCounters;
    if (current != null && previous != null) {
      final seconds = (now - _previousCountersAtMs) / 1000.0;
      final rx = current.rxBytes - previous.rxBytes;
      final tx = current.txBytes - previous.txBytes;
      // Counters go backwards after a router restart; show nothing for that reading.
      if (seconds > 0.0 && rx >= 0 && tx >= 0) {
        downloadBps = rx * 8.0 / seconds;
        uploadBps = tx * 8.0 / seconds;
      }
    }
    _previousCounters = current;
    _previousCountersAtMs = now;
    if (downloadBps != null) {
      _history.addLast((now, downloadBps));
      while (_history.length > maxHistoryPoints) {
        _history.removeFirst();
      }
      _uploadHistory.addLast(uploadBps ?? 0.0);
      while (_uploadHistory.length > maxHistoryPoints) {
        _uploadHistory.removeFirst();
      }
    }
    return (downloadBps, uploadBps);
  }

  Future<void> refresh() async {
    final HomeReading reading;
    try {
      reading = await repository.load();
    } on HomeSessionExpiredException {
      state.value = const HomeSessionExpired();
      return;
    } on HomeNotPermittedException {
      state.value = const HomeNotPermitted();
      return;
    } on HomeFeatureNotInstalledException {
      state.value = const HomeFeatureNotInstalled();
      return;
    } catch (_) {
      _onUnreachable();
      return;
    }
    _failuresInARow = 0;
    final dashboard = _buildDashboard(reading);
    _lastDashboard = dashboard;
    _publish(dashboard);
  }

  void _onUnreachable() {
    _failuresInARow++;
    // A rate across a gap would be wrong, so start measuring again afterwards.
    _previousCpu = null;
    _previousCounters = null;
    final last = _lastDashboard;
    if (last == null || _failuresInARow >= maxStaleRefreshes) {
      state.value = const HomeRouterUnreachable();
    } else {
      _publish(last.copyWith(stale: true));
    }
  }

  HomeDashboard _buildDashboard(HomeReading reading) {
    final now = _nowMs();
    final cpuPct = HomeParsers.cpuUsedPct(_previousCpu, reading.cpu);
    _previousCpu = reading.cpu;
    final current = reading.wanCounters;
    final (downloadBps, uploadBps) = _addCounters(current, now);
    return HomeDashboard(
      routerName: reading.board.model,
      firmware: reading.board.firmware,
      internetUp: reading.wan.up,
      wanIp: reading.wan.ipv4,
      uptimeText: HomeParsers.formatUptime(reading.uptimeSec),
      memUsedPct: reading.memUsedPct,
      cpuUsedPct: cpuPct,
      clients: reading.clients,
      downloadBps: downloadBps,
      uploadBps: uploadBps,
      downloadHistoryBps: _history.map((e) => e.$2).toList(),
      uploadHistoryBps: _uploadHistory.toList(),
      historyTimesMs: _history.map((e) => e.$1).toList(),
      historySpanSec: _spanSec(),
      totalBytesSinceStart: current == null ? null : current.rxBytes + current.txBytes,
      notices: reading.notices,
      stale: false,
      interfaces: reading.interfaces,
      radios: reading.radios,
    );
  }

  void dispose() {
    state.dispose();
    cpuTemperature.dispose();
  }
}

/// Made-up readings for demo mode. Makes no network calls at all.
/// Counters grow on every reading so speed and CPU look alive.
class DemoHomeRepository extends HomeRepository {
  int _reads = 0, _extraRx = 0, _extraTx = 0, _ticks = 0;

  /// Demo counters move every second too, so the chart looks the same as with a router.
  @override
  Future<TrafficCounters?> loadCounters() async {
    _ticks++;
    const waves = [4, 6, 5, 8, 7, 9, 6, 5, 3, 7];
    final wave = waves[_ticks % 10];
    _extraRx += wave * 660000;
    _extraTx += wave * 96000;
    final n = _reads - 1;
    const w8 = [4, 6, 5, 8, 7, 9, 6, 5];
    final w = w8[(n < 0 ? 0 : n) % 8];
    return TrafficCounters(rxBytes: 18400000000 + n * w * 3300000 + _extraRx, txBytes: 2100000000 + n * w * 480000 + _extraTx);
  }

  @override
  Future<HomeReading> load() async {
    final n = _reads++;
    // A gentle wave so the speed graph is not a flat line.
    const w8 = [4, 6, 5, 8, 7, 9, 6, 5];
    final wave = w8[n % 8];
    return HomeReading(
      board: const BoardInfo(model: 'Demo router', hostname: 'demo', firmware: 'OpenWrt (demo)'),
      uptimeSec: 12 * 86400 + 3 * 3600 + n * 5,
      memUsedPct: 41,
      cpu: CpuSample(busy: 1000 + n * 60, total: 10000 + n * 2000),
      wan: WanStatus(up: true, proto: 'dhcp', device: 'wan', ipv4: '203.0.113.7', gateway: '203.0.113.1', uptimeSec: 11 * 86400 + n * 5),
      clients: const ClientSummary(total: 9, wifi: 7, wired: 2, wifiKnown: true),
      wanCounters: TrafficCounters(
        rxBytes: 18400000000 + n * wave * 3300000 + _extraRx,
        txBytes: 2100000000 + n * wave * 480000 + _extraTx,
      ),
      notices: const {},
      interfaces: const [('lan', true), ('wan', true), ('wan6', true), ('vpn', false)],
      radios: const [
        RadioSummary(ssid: 'Demo Home', band: '2.4 GHz', channel: '6', up: true, clients: 1, key: WifiNetworkKey('radio0', 'home', 'wlan0')),
        RadioSummary(ssid: 'Demo Home 5G', band: '5 GHz', channel: '36', up: true, clients: 2, key: WifiNetworkKey('radio1', 'home5g', 'wlan1')),
      ],
    );
  }
}
