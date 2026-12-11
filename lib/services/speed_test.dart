import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// The outcome of one speed test. Every number comes from bytes that actually
/// crossed the wire; a stage that failed keeps its own error instead of zeroing
/// the other direction, so a download-only result can never hide an upload that
/// the app never tried.
class SpeedTestReport {
  final String server;
  final int? pingMs;
  final int jitterMs;
  final int lossPercent;
  final double downMbps;
  final double upMbps;
  final int bytesDown;
  final int bytesUp;
  final String? downError;
  final String? upError;

  const SpeedTestReport({
    this.server = '',
    this.pingMs,
    this.jitterMs = 0,
    this.lossPercent = 0,
    this.downMbps = 0,
    this.upMbps = 0,
    this.bytesDown = 0,
    this.bytesUp = 0,
    this.downError,
    this.upError,
  });

  SpeedTestReport copyWith({
    String? server,
    int? pingMs,
    int? jitterMs,
    int? lossPercent,
    double? downMbps,
    double? upMbps,
    int? bytesDown,
    int? bytesUp,
    String? downError,
    String? upError,
  }) => SpeedTestReport(
    server: server ?? this.server,
    pingMs: pingMs ?? this.pingMs,
    jitterMs: jitterMs ?? this.jitterMs,
    lossPercent: lossPercent ?? this.lossPercent,
    downMbps: downMbps ?? this.downMbps,
    upMbps: upMbps ?? this.upMbps,
    bytesDown: bytesDown ?? this.bytesDown,
    bytesUp: bytesUp ?? this.bytesUp,
    downError: downError ?? this.downError,
    upError: upError ?? this.upError,
  );

  /// At least one direction carried real bytes.
  bool get ok => downMbps > 0 || upMbps > 0;

  /// What the dashboard and the toolbox show as the one-line reason when the
  /// test could not measure one direction.
  String? get failureNotice {
    if (downError != null && upError != null) {
      return 'download: $downError\nupload: $upError';
    }
    if (downError != null) return 'download: $downError';
    if (upError != null) return 'upload: $upError';
    return null;
  }
}

typedef SpeedStageCallback = void Function(String stage);
typedef SpeedProgressCallback = void Function(SpeedTestReport report, String stage);

/// Measures latency, jitter, loss, download and upload against public speed
/// servers, with the same HTTP client the app uses for the tunnel, so the
/// numbers describe the exit the user is on.
///
/// **Download and upload are independent stages.** Each has its own try/catch
/// and its own mirror ladder: a blocked download cannot stop the upload, and a
/// mirror that answers slowly is replaced by the next one instead of being
/// reported as a zero.
class SpeedTestRunner {
  SpeedTestRunner({this.onProgress});

  final SpeedProgressCallback? onProgress;

  static const cloudflareDown = 'https://speed.cloudflare.com/__down';
  static const cloudflareUp = 'https://speed.cloudflare.com/__up';

  /// Download mirrors in the order they are tried. Each serves a fixed-size
  /// file, so a rate is always real bytes over real time.
  static const downloadMirrors = <(String, String)>[
    ('Cloudflare Edge', '$cloudflareDown?bytes=25000000'),
    ('Hetzner · Nuremberg', 'https://speed.hetzner.de/50MB.bin'),
    ('ThinkBroadband · UK', 'https://ipv4.download.thinkbroadband.com/50MB.zip'),
  ];

  static const _pingSamples = 6;
  static const _uploadChunk = 2 * 1024 * 1024;

  String _stage = '';
  SpeedTestReport _report = const SpeedTestReport();

  void _emit(String stage, SpeedTestReport next) {
    _stage = stage;
    _report = next;
    onProgress?.call(next, stage);
  }

  /// Runs the whole test. It never throws: every failure becomes an error field
  /// on the returned report.
  Future<SpeedTestReport> run(
    http.Client client, {
    int startMirror = 0,
    int uploadBytes = 6 * 1024 * 1024,
    Duration latencyBudget = const Duration(seconds: 25),
    Duration downloadBudget = const Duration(seconds: 22),
    Duration uploadBudget = const Duration(seconds: 25),
  }) async {
    _report = const SpeedTestReport();
    _emit('latency', _report);
    _report = await _measureLatency(client, latencyBudget);
    _emit('download', _report);
    _report = await _measureDownload(client, downloadBudget, startMirror);
    _emit('upload', _report);
    _report = await _measureUpload(client, uploadBytes, uploadBudget);
    _emit('done', _report);
    return _report;
  }

  String get stage => _stage;

  // -------------------------------------------------------------------------
  // Latency, jitter and loss
  // -------------------------------------------------------------------------

  Future<SpeedTestReport> _measureLatency(
    http.Client client,
    Duration budget,
  ) async {
    final stopwatch = Stopwatch()..start();
    final latencies = <int>[];
    var failures = 0;
    for (var i = 0; i < _pingSamples; i++) {
      if (stopwatch.elapsed > budget) break;
      final sw = Stopwatch()..start();
      try {
        final response = await client
            .get(
              Uri.parse('$cloudflareDown?bytes=0&t=${DateTime.now().microsecondsSinceEpoch}'),
              headers: const {'Cache-Control': 'no-store'},
            )
            .timeout(const Duration(seconds: 8));
        sw.stop();
        if (response.statusCode >= 400) {
          failures++;
          continue;
        }
        latencies.add(sw.elapsedMilliseconds.clamp(1, 9999));
      } catch (_) {
        failures++;
      }
    }
    if (latencies.isEmpty) {
      return _report.copyWith(
        lossPercent: 100,
        downError: 'no latency sample answered',
      );
    }
    final ping = latencies.reduce((a, b) => a + b) / latencies.length;
    var jitter = 0.0;
    for (var i = 1; i < latencies.length; i++) {
      jitter += (latencies[i] - latencies[i - 1]).abs();
    }
    final attempts = latencies.length + failures;
    return _report.copyWith(
      pingMs: ping.round(),
      jitterMs: latencies.length > 1 ? (jitter / (latencies.length - 1)).round() : 0,
      lossPercent: attempts == 0 ? 0 : ((failures / attempts) * 100).round(),
    );
  }

  // -------------------------------------------------------------------------
  // Download
  // -------------------------------------------------------------------------

  Future<SpeedTestReport> _measureDownload(
    http.Client client,
    Duration budget,
    int startMirror,
  ) async {
    String? lastError;
    // The mirror the user picked goes first; the rest stay as its fallback.
    final ordered = [
      ...downloadMirrors.skip(startMirror.clamp(0, downloadMirrors.length - 1)),
      ...downloadMirrors.take(startMirror.clamp(0, downloadMirrors.length - 1)),
    ];
    for (final (name, url) in ordered) {
      try {
        final measured = await _downloadOnce(client, name, url, budget);
        return _report.copyWith(
          server: name,
          downMbps: measured.$1,
          bytesDown: measured.$2,
        );
      } catch (error) {
        lastError = describeNetworkError(error);
      }
    }
    return _report.copyWith(downError: lastError ?? 'every download mirror failed');
  }

  Future<(double, int)> _downloadOnce(
    http.Client client,
    String name,
    String url,
    Duration budget,
  ) async {
    final cacheBust = '${url.contains('?') ? '&' : '?'}t=${DateTime.now().microsecondsSinceEpoch}';
    final request = http.Request('GET', Uri.parse('$url$cacheBust'))
      ..headers['Cache-Control'] = 'no-store';
    final response = await client.send(request).timeout(const Duration(seconds: 14));
    if (response.statusCode >= 400) {
      throw StateError('HTTP ${response.statusCode}');
    }
    if ((response.contentLength ?? 0) == 0) {
      throw StateError('the server sent no body');
    }
    final stopwatch = Stopwatch()..start();
    var bytes = 0;
    var steadyStartedAt = -1;
    var steadyStartBytes = 0;
    var lastEmit = 0;
    await for (final chunk in response.stream) {
      bytes += chunk.length;
      final ms = stopwatch.elapsedMilliseconds;
      // The first ~0.9 s is TCP ramp-up; the rate below counts only the steady part.
      if (steadyStartedAt < 0 && ms >= 900) {
        steadyStartedAt = ms;
        steadyStartBytes = bytes;
      }
      if (ms - lastEmit >= 220) {
        lastEmit = ms;
        _emit(
          'download',
          _report.copyWith(
            server: name,
            downMbps: _mbps(steadyStartBytes > 0 ? bytes - steadyStartBytes : bytes,
                math.max(1, steadyStartedAt > 0 ? ms - steadyStartedAt : ms)),
            bytesDown: bytes,
          ),
        );
      }
      if (stopwatch.elapsed > budget) break;
    }
    stopwatch.stop();
    if (bytes < 250 * 1024) {
      throw StateError('only ${(bytes / 1024).round()} KB arrived');
    }
    final elapsed = stopwatch.elapsedMilliseconds;
    final rate = steadyStartBytes > 0
        ? _mbps(bytes - steadyStartBytes, math.max(1, elapsed - steadyStartedAt))
        : _mbps(bytes, math.max(1, elapsed));
    return (rate, bytes);
  }

  // -------------------------------------------------------------------------
  // Upload
  // -------------------------------------------------------------------------

  Future<SpeedTestReport> _measureUpload(
    http.Client client,
    int wantBytes,
    Duration budget,
  ) async {
    final payload = Uint8List(_uploadChunk);
    // Counter-pattern so no proxy layer can compress the body into nothing.
    for (var i = 0; i < payload.length; i += 512) {
      payload[i] = 0x5A;
    }
    final stopwatch = Stopwatch()..start();
    var posted = 0;
    String? lastError;
    while (posted < wantBytes) {
      if (stopwatch.elapsed > budget) break;
      try {
        final request = http.Request('POST', Uri.parse(cloudflareUp))
          ..headers['Content-Type'] = 'application/octet-stream'
          ..bodyBytes = payload;
        final chunkWatch = Stopwatch()..start();
        final response = await client.send(request).timeout(const Duration(seconds: 20));
        await response.stream.drain<void>();
        chunkWatch.stop();
        if (response.statusCode >= 400) {
          throw StateError('HTTP ${response.statusCode}');
        }
        // A server that answers before even receiving one chunk did not store it.
        if (chunkWatch.elapsedMilliseconds < 40 && posted > 0) {
          throw StateError('the server answered too early to accept the body');
        }
        posted += payload.length;
        final rate = _mbps(posted, math.max(1, stopwatch.elapsedMilliseconds));
        _emit(
          'upload',
          _report.copyWith(upMbps: rate, bytesUp: posted),
        );
      } catch (error) {
        lastError = describeNetworkError(error);
        break;
      }
    }
    if (posted == 0) {
      return _report.copyWith(upError: lastError ?? 'the upload endpoint did not accept the body');
    }
    final rate = _mbps(posted, math.max(1, stopwatch.elapsedMilliseconds));
    return _report.copyWith(
      upMbps: rate,
      bytesUp: posted,
      upError: null,
    );
  }

  static double _mbps(int bytes, int ms) => bytes * 8 / ms / 1000;
}

/// A short, honest reason for a failed stage: the exception's own class name is
/// useless in a speed test, but "the TLS handshake failed" tells the user what
/// to fix.
String describeNetworkError(Object error) {
  if (error is TimeoutException) return 'the server did not answer in time';
  if (error is HandshakeException) return 'the TLS handshake failed';
  if (error is SocketException) {
    final message = error.message.trim();
    return message.isEmpty ? 'the connection was refused' : message;
  }
  if (error is HttpException) return error.message;
  final text = '$error';
  if (text.startsWith('Exception: ')) return text.substring(11);
  return text;
}
