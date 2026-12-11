import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'mihomo_probe_route.dart';

/// Periodic end-to-end quality sample routed through Mihomo loopback mixed-port.
/// Android excludes this app from its own VPN, so DIRECT sockets would bypass the tunnel.
class MihomoQualitySample {
  final DateTime measuredAt;
  final int successfulProbes;
  final int totalProbes;
  final int? averageLatencyMs;
  final int? minLatencyMs;
  final int? maxLatencyMs;
  final double packetLossPercent;
  final String? exitIp;
  final bool exitIpChanged;
  final String? errorCode;

  const MihomoQualitySample({
    required this.measuredAt,
    required this.successfulProbes,
    required this.totalProbes,
    required this.averageLatencyMs,
    required this.minLatencyMs,
    required this.maxLatencyMs,
    required this.packetLossPercent,
    required this.exitIp,
    required this.exitIpChanged,
    required this.errorCode,
  });

  bool get degraded => successfulProbes == 0 || packetLossPercent >= 50;
}

class MihomoQualityMonitor {
  const MihomoQualityMonitor._();

  static Future<MihomoQualitySample> measure({
    int probeCount = 3,
    Duration requestTimeout = const Duration(seconds: 5),
    String? previousExitIp,
  }) async {
    final latencies = <int>[];
    var failures = 0;
    String? errorCode;
    for (var i = 0; i < probeCount; i++) {
      final client = HttpClient()..connectionTimeout = requestTimeout;
      client.findProxy = (_) => MihomoProbeRoute.directive;
      try {
        final watch = Stopwatch()..start();
        final request = await client
            .getUrl(Uri.https('www.gstatic.com', '/generate_204'))
            .timeout(requestTimeout);
        request.followRedirects = false;
        final response = await request.close().timeout(requestTimeout);
        await response.drain<void>().timeout(requestTimeout);
        watch.stop();
        if (response.statusCode == HttpStatus.noContent ||
            response.statusCode == HttpStatus.ok) {
          latencies.add(watch.elapsedMilliseconds);
        } else {
          failures++;
          errorCode = 'http_${response.statusCode}';
        }
      } on TimeoutException {
        failures++;
        errorCode = 'timeout';
      } on HandshakeException {
        failures++;
        errorCode = 'tls_error';
      } on SocketException {
        failures++;
        errorCode = 'network_error';
      } catch (_) {
        failures++;
        errorCode = 'probe_error';
      } finally {
        client.close(force: true);
      }
      if (i + 1 < probeCount) {
        await Future<void>.delayed(const Duration(milliseconds: 350));
      }
    }

    final exitIp = await _readExitIp(requestTimeout);
    final sorted = List<int>.from(latencies)..sort();
    final average = sorted.isEmpty
        ? null
        : (sorted.reduce((a, b) => a + b) / sorted.length).round();
    return MihomoQualitySample(
      measuredAt: DateTime.now(),
      successfulProbes: latencies.length,
      totalProbes: probeCount,
      averageLatencyMs: average,
      minLatencyMs: sorted.isEmpty ? null : sorted.first,
      maxLatencyMs: sorted.isEmpty ? null : sorted.last,
      packetLossPercent: probeCount <= 0 ? 100 : failures * 100 / probeCount,
      exitIp: exitIp,
      exitIpChanged: previousExitIp != null && exitIp != null && previousExitIp != exitIp,
      errorCode: errorCode,
    );
  }

  static Future<String?> _readExitIp(Duration timeout) async {
    final client = HttpClient()..connectionTimeout = timeout;
    client.findProxy = (_) => MihomoProbeRoute.directive;
    try {
      final request = await client
          .getUrl(Uri.https('www.cloudflare.com', '/cdn-cgi/trace'))
          .timeout(timeout);
      final response = await request.close().timeout(timeout);
      if (response.statusCode != HttpStatus.ok) return null;
      final body = await utf8.decoder.bind(response).join().timeout(timeout);
      for (final line in body.split('\n')) {
        if (line.startsWith('ip=')) {
          final value = line.substring(3).trim();
          return value.isEmpty ? null : value;
        }
      }
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
    return null;
  }
}
