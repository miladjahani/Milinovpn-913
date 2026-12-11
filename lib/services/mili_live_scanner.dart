import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'mili_ip_pool.dart';

/// One live TCP latency probe result from MiliConfig's built-in fast scanner.
class MiliScanResult {
  final String ip;
  final String country;
  final int port;
  final int pingMs;

  /// Real download rate through this edge, measured after the TCP scan. Null
  /// until that stage runs, or when it could not carry bytes.
  final double? mbps;

  const MiliScanResult({
    required this.ip,
    required this.country,
    required this.port,
    required this.pingMs,
    this.mbps,
  });

  String get endpoint => ip.contains(':') ? '[$ip]:$port' : '$ip:$port';

  String get key => endpoint;

  MiliScanResult copyWith({int? pingMs, double? mbps}) => MiliScanResult(
    ip: ip,
    country: country,
    port: port,
    pingMs: pingMs ?? this.pingMs,
    mbps: mbps ?? this.mbps,
  );
}

/// Ranks scan results for the user: a measured download rate wins, and among
/// equal or unmeasured results the lower TCP ping comes first.
List<MiliScanResult> rankScanResults(Iterable<MiliScanResult> results) {
  final list = List<MiliScanResult>.of(results);
  list.sort((a, b) {
    final aSpeed = a.mbps;
    final bSpeed = b.mbps;
    if (aSpeed != null && bSpeed != null) {
      final bySpeed = bSpeed.compareTo(aSpeed);
      if (bySpeed != 0) return bySpeed;
    } else if (aSpeed != null) {
      return -1;
    } else if (bSpeed != null) {
      return 1;
    }
    return a.pingMs.compareTo(b.pingMs);
  });
  return list;
}

/// Fast, reliable native Dart TCP latency scanner that directly tests IPs from
/// MiliConfig's IP pool and Cloudflare/Mili sources without requiring a deployed Worker.
class MiliLiveScanner {
  bool _cancelled = false;

  void cancel() => _cancelled = true;

  /// Probes [entries] concurrently on [port] with [timeout], yielding live progress updates.
  Stream<({int tested, int total, List<MiliScanResult> results})> scan({
    required List<MiliIpEntry> entries,
    int port = 443,
    int concurrency = 16,
    Duration timeout = const Duration(milliseconds: 1400),
    int maxResults = 30,
  }) async* {
    _cancelled = false;
    final total = entries.length;
    final found = <MiliScanResult>[];
    int tested = 0;

    for (var i = 0; i < total && !_cancelled; i += concurrency) {
      final batch = entries.skip(i).take(concurrency).toList();
      final probes = await Future.wait(
        batch.map((entry) => _probeOne(entry, port, timeout)),
      );
      if (_cancelled) break;
      tested += batch.length;
      for (final r in probes) {
        if (r != null) found.add(r);
      }
      found.sort((a, b) => a.pingMs.compareTo(b.pingMs));
      final snapshot = found.take(maxResults).toList(growable: false);
      yield (tested: tested, total: total, results: snapshot);
    }
  }

  /// Measures a real download through one scanned edge.
  ///
  /// The TLS socket is opened to the scanned IP itself, so the number describes
  /// that endpoint and not the phone's normal route; the handshake still uses
  /// [host] as SNI, exactly like a tunnel to the same edge does. Returns null
  /// when the edge carried no usable bytes.
  Future<double?> measureSpeed(
    MiliScanResult result, {
    String host = 'speed.cloudflare.com',
    int bytes = 4 * 1024 * 1024,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    if (_cancelled) return null;
    final client = HttpClient()..connectionTimeout = timeout;
    client.connectionFactory = (uri, proxyHost, proxyPort) =>
        Socket.startConnect(result.ip, result.port);
    try {
      final request = await client
          .getUrl(Uri.https(host, '/__down', {'bytes': '$bytes'}))
          .timeout(timeout);
      final response = await request.close().timeout(timeout);
      if (response.statusCode != 200) return null;
      final stopwatch = Stopwatch()..start();
      var received = 0;
      await for (final chunk in response.timeout(timeout)) {
        received += chunk.length;
        if (stopwatch.elapsedMilliseconds >= 4000 || received >= bytes) break;
      }
      stopwatch.stop();
      final seconds = stopwatch.elapsedMilliseconds / 1000;
      // Too few bytes or too short a window gives a meaningless rate.
      if (received < 50000 || seconds < 0.25) return null;
      return received * 8 / seconds / 1000000;
    } catch (error) {
      debugPrint('Mili scanner probe failed for ${result.ip}: $error');
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<MiliScanResult?> _probeOne(
    MiliIpEntry entry,
    int port,
    Duration timeout,
  ) async {
    final sw = Stopwatch()..start();
    // The source list records the port each endpoint actually listens on;
    // fall back to the scan-wide port only when the entry has none.
    final target = entry.port > 0 ? entry.port : port;
    Socket? socket;
    try {
      socket = await Socket.connect(entry.ip, target, timeout: timeout);
      sw.stop();
      return MiliScanResult(
        ip: entry.ip,
        country: entry.country,
        port: target,
        pingMs: sw.elapsedMilliseconds.clamp(1, 9999),
      );
    } catch (_) {
      return null;
    } finally {
      try {
        socket?.destroy();
      } catch (error) {
        debugPrint('Mili scanner socket cleanup failed: $error');
      }
    }
  }
}
