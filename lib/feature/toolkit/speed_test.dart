import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

/*
 * Internet speed test, measured on this phone, live.
 *
 * This is the one place the app talks to a server that is not your own router or AdGuard Home:
 * Cloudflare's public speed test (speed.cloudflare.com, the same endpoints its own web test uses:
 * `/__down?bytes=N` and `/__up`). It runs only when you press Start, sends no account, router or
 * device details, and uses its own client with normal certificate checks, kept apart from
 * [GuardedHttp] (which refuses every public address on purpose).
 *
 * Method: ping = median time to first byte of empty downloads; jitter = mean change between
 * pings; download and upload run several connections in parallel for a fixed time, the first
 * second is ignored (connections ramping up), and the speed shown live is the last second's.
 */

enum SpeedPhase {
  idle('Ready'),
  ping('Checking response time'),
  download('Download'),
  upload('Upload'),
  done('Done'),
  failed('Stopped');

  const SpeedPhase(this.label);
  final String label;
}

/// One update for the screen.
class SpeedSnapshot {
  const SpeedSnapshot({
    this.phase = SpeedPhase.idle,
    this.liveMbps = 0,
    this.progress = 0,
    this.pingMs,
    this.jitterMs,
    this.downloadMbps,
    this.uploadMbps,
    this.downloadTrace = const [],
    this.uploadTrace = const [],
    this.error,
  });
  final SpeedPhase phase;

  /// The speed right now (last second), for the gauge.
  final double liveMbps;

  /// 0 to 1 within the current phase.
  final double progress;
  final double? pingMs, jitterMs, downloadMbps, uploadMbps;

  /// Live samples, for the line under the gauge.
  final List<double> downloadTrace, uploadTrace;
  final String? error;

  bool get running => phase == SpeedPhase.ping || phase == SpeedPhase.download || phase == SpeedPhase.upload;

  SpeedSnapshot copyWith({
    SpeedPhase? phase,
    double? liveMbps,
    double? progress,
    double? pingMs,
    double? jitterMs,
    double? downloadMbps,
    double? uploadMbps,
    List<double>? downloadTrace,
    List<double>? uploadTrace,
    String? error,
  }) =>
      SpeedSnapshot(
        phase: phase ?? this.phase,
        liveMbps: liveMbps ?? this.liveMbps,
        progress: progress ?? this.progress,
        pingMs: pingMs ?? this.pingMs,
        jitterMs: jitterMs ?? this.jitterMs,
        downloadMbps: downloadMbps ?? this.downloadMbps,
        uploadMbps: uploadMbps ?? this.uploadMbps,
        downloadTrace: downloadTrace ?? this.downloadTrace,
        uploadTrace: uploadTrace ?? this.uploadTrace,
        error: error ?? this.error,
      );
}

/// Turns a running byte count into speeds. Pure, so it can be tested without a network.
class RateMeter {
  RateMeter({this.warmUpMs = 1000, this.windowMs = 1000});
  final int warmUpMs, windowMs;
  final List<(int, int)> _samples = [];

  /// Records [totalBytes] moved by [elapsedMs] since the phase started.
  void add(int elapsedMs, int totalBytes) => _samples.add((elapsedMs, totalBytes));

  /// Megabits per second over the last [windowMs].
  double get liveMbps {
    if (_samples.length < 2) return 0;
    final last = _samples.last;
    final from = _samples.lastWhere((s) => s.$1 <= last.$1 - windowMs, orElse: () => _samples.first);
    return mbps(last.$2 - from.$2, last.$1 - from.$1);
  }

  /// The result: everything after the warm-up.
  double get resultMbps {
    if (_samples.length < 2) return 0;
    final last = _samples.last;
    final start = _samples.firstWhere((s) => s.$1 >= warmUpMs, orElse: () => _samples.first);
    if (identical(start, last) || last.$1 == start.$1) return mbps(last.$2, last.$1);
    return mbps(last.$2 - start.$2, last.$1 - start.$1);
  }

  static double mbps(int bytes, int ms) => ms <= 0 ? 0 : bytes * 8 / ms / 1000;
}

/// Median of the response times, and jitter: the mean change from one to the next.
(double, double) pingStats(List<double> ms) {
  if (ms.isEmpty) return (0, 0);
  final sorted = [...ms]..sort();
  final mid = sorted.length ~/ 2;
  final median = sorted.length.isOdd ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2;
  var jitter = 0.0;
  for (var i = 1; i < ms.length; i++) {
    jitter += (ms[i] - ms[i - 1]).abs();
  }
  return (median, ms.length > 1 ? jitter / (ms.length - 1) : 0);
}

/// Where the bytes go. [CloudflareSpeedTransport] in the app; a fake in tests.
abstract interface class SpeedTransport {
  /// Time to the first byte of an empty download, in milliseconds.
  Future<double> ping();

  /// Downloads [bytes], calling [onBytes] as data arrives. Ends early when [stop] completes.
  Future<void> download(int bytes, void Function(int) onBytes, Future<void> stop);

  /// Uploads [bytes] of filler, calling [onBytes] as it is sent. Ends early when [stop] completes.
  Future<void> upload(int bytes, void Function(int) onBytes, Future<void> stop);

  void close();
}

class CloudflareSpeedTransport implements SpeedTransport {
  CloudflareSpeedTransport();

  static const host = 'speed.cloudflare.com';
  final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    ..idleTimeout = const Duration(seconds: 5)
    ..maxConnectionsPerHost = 8
    ..autoUncompress = false;

  Uri _down(int bytes) => Uri.https(host, '/__down', {'bytes': '$bytes'});

  @override
  Future<double> ping() async {
    final watch = Stopwatch()..start();
    final req = await _client.getUrl(_down(0));
    final resp = await req.close().timeout(const Duration(seconds: 5));
    final ms = watch.elapsedMicroseconds / 1000;
    await resp.drain<void>();
    if (resp.statusCode != 200) throw HttpException('Speed test server answered ${resp.statusCode}');
    return ms;
  }

  @override
  Future<void> download(int bytes, void Function(int) onBytes, Future<void> stop) async {
    final req = await _client.getUrl(_down(bytes));
    final resp = await req.close();
    if (resp.statusCode != 200) {
      await resp.drain<void>();
      throw HttpException('Speed test server answered ${resp.statusCode}');
    }
    final done = Completer<void>();
    late final StreamSubscription<List<int>> sub;
    sub = resp.listen((chunk) => onBytes(chunk.length),
        onDone: () => done.isCompleted ? null : done.complete(),
        onError: (Object e) => done.isCompleted ? null : done.completeError(e),
        cancelOnError: true);
    unawaited(stop.then((_) async {
      await sub.cancel();
      if (!done.isCompleted) done.complete();
    }));
    await done.future;
  }

  static final Uint8List _filler = Uint8List(64 * 1024);

  @override
  Future<void> upload(int bytes, void Function(int) onBytes, Future<void> stop) async {
    var stopped = false;
    unawaited(stop.then((_) => stopped = true));
    final req = await _client.postUrl(Uri.https(host, '/__up'));
    req.headers.contentType = ContentType.binary;
    req.contentLength = bytes;
    var sent = 0;
    try {
      while (sent < bytes && !stopped) {
        final n = math.min(_filler.length, bytes - sent);
        req.add(n == _filler.length ? _filler : Uint8List.sublistView(_filler, 0, n));
        await req.flush();
        sent += n;
        onBytes(n);
      }
      if (stopped) {
        req.abort();
        return;
      }
      final resp = await req.close();
      await resp.drain<void>();
    } catch (_) {
      if (!stopped) rethrow;
    }
  }

  @override
  void close() => _client.close(force: true);
}

/// Runs one test and reports every change to [onUpdate].
class SpeedTest {
  SpeedTest(
    this.transport, {
    this.phaseTime = const Duration(seconds: 10),
    this.tick = const Duration(milliseconds: 200),
    this.connections = 4,
    this.pings = 8,
  });

  final SpeedTransport transport;
  final Duration phaseTime, tick;
  final int connections, pings;

  static const _downloadChunk = 50 * 1000 * 1000;
  static const _uploadChunk = 20 * 1000 * 1000;

  bool _cancelled = false;
  final Completer<void> _cancel = Completer<void>();

  void cancel() {
    _cancelled = true;
    if (!_cancel.isCompleted) _cancel.complete();
  }

  Future<SpeedSnapshot> run(void Function(SpeedSnapshot) onUpdate) async {
    var snap = const SpeedSnapshot(phase: SpeedPhase.ping);
    void emit(SpeedSnapshot s) {
      snap = s;
      if (!_cancelled) onUpdate(s);
    }

    try {
      emit(snap);
      // The first request also opens the connection; leave it out of the numbers.
      await transport.ping();
      final times = <double>[];
      for (var i = 0; i < pings && !_cancelled; i++) {
        times.add(await transport.ping());
        emit(snap.copyWith(progress: (i + 1) / pings));
      }
      final (ping, jitter) = pingStats(times);
      emit(snap.copyWith(pingMs: ping, jitterMs: jitter, phase: SpeedPhase.download, progress: 0, liveMbps: 0));

      final down = await _measure(_downloadChunk, transport.download, (live, trace, p) {
        emit(snap.copyWith(liveMbps: live, downloadTrace: trace, progress: p));
      });
      emit(snap.copyWith(downloadMbps: down, phase: SpeedPhase.upload, progress: 0, liveMbps: 0));

      final up = await _measure(_uploadChunk, transport.upload, (live, trace, p) {
        emit(snap.copyWith(liveMbps: live, uploadTrace: trace, progress: p));
      });
      emit(snap.copyWith(uploadMbps: up, phase: SpeedPhase.done, progress: 1, liveMbps: 0));
    } catch (e) {
      emit(snap.copyWith(phase: SpeedPhase.failed, liveMbps: 0, error: _friendly(e)));
    } finally {
      transport.close();
    }
    return snap;
  }

  Future<double> _measure(
    int chunk,
    Future<void> Function(int, void Function(int), Future<void>) leg,
    void Function(double live, List<double> trace, double progress) onSample,
  ) async {
    final meter = RateMeter();
    final trace = <double>[];
    final watch = Stopwatch()..start();
    var total = 0;
    final stop = Completer<void>();
    unawaited(_cancel.future.then((_) => stop.isCompleted ? null : stop.complete()));
    Object? failure;

    Future<void> worker() async {
      while (!stop.isCompleted) {
        try {
          await leg(chunk, (n) => total += n, stop.future);
        } catch (e) {
          // One connection failing is fine while others carry on; all failing is not.
          failure ??= e;
          if (total == 0) {
            if (!stop.isCompleted) stop.complete();
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      }
    }

    final timer = Timer.periodic(tick, (t) {
      final ms = watch.elapsedMilliseconds;
      meter.add(ms, total);
      final live = meter.liveMbps;
      trace.add(live);
      onSample(live, List.unmodifiable(trace), math.min(1, ms / phaseTime.inMilliseconds));
      if (ms >= phaseTime.inMilliseconds && !stop.isCompleted) stop.complete();
    });
    await Future.wait([for (var i = 0; i < connections; i++) worker()]);
    timer.cancel();
    if (_cancelled) throw const SpeedTestCancelled();
    if (total == 0) throw failure ?? const SocketException('No data moved');
    meter.add(watch.elapsedMilliseconds, total);
    return meter.resultMbps;
  }

  static String _friendly(Object e) => switch (e) {
        SpeedTestCancelled() => 'Test stopped.',
        SocketException() || HandshakeException() || TimeoutException() =>
          "Can't reach the speed test server. Check this phone's internet connection.",
        HttpException(:final message) => message,
        _ => 'The test stopped unexpectedly (${e.runtimeType}).',
      };
}

class SpeedTestCancelled implements Exception {
  const SpeedTestCancelled();
}

/// A plain-language reading of a result, for people who don't think in megabits.
String speedVerdict(double downMbps) {
  if (downMbps >= 200) return 'Very fast: 4K streams on several screens and big downloads at once.';
  if (downMbps >= 50) return 'Fast: HD or 4K streaming, video calls and gaming for a busy home.';
  if (downMbps >= 15) return 'Good: HD streaming and video calls on a few devices.';
  if (downMbps >= 5) return 'Basic: one HD stream or call at a time.';
  return 'Slow: browsing and messages are fine; video may pause.';
}

String mbpsText(double? v) {
  if (v == null) return '—';
  if (v >= 100) return v.toStringAsFixed(0);
  if (v >= 10) return v.toStringAsFixed(1);
  return v.toStringAsFixed(2);
}
