import 'package:flutter_test/flutter_test.dart';
import 'package:mili_vpn/services/easy_mode.dart';
import 'package:mili_vpn/services/xray_config.dart';

EasyCandidate _candidate(
  ConnectionMode mode, {
  int? latency,
  int failures = 0,
  bool verified = false,
  String label = '',
}) => EasyCandidate(
  mode: mode,
  label: label.isEmpty ? mode.name : label,
  latencyMs: latency,
  failures: failures,
  verified: verified,
);

void main() {
  test('ranks the fastest answered route first', () {
    final ranked = rankEasyCandidates([
      _candidate(ConnectionMode.worker, latency: 300),
      _candidate(ConnectionMode.warp, latency: 40),
      _candidate(ConnectionMode.psiphon, latency: 300),
    ]);
    expect(ranked.map((c) => c.mode), [
      ConnectionMode.warp,
      ConnectionMode.worker,
      ConnectionMode.psiphon,
    ]);
  });

  test('puts a route that never answered after every answered one', () {
    final ranked = rankEasyCandidates([
      _candidate(ConnectionMode.worker),
      _candidate(ConnectionMode.tor, latency: 900),
    ]);
    expect(ranked.first.mode, ConnectionMode.tor);
    expect(ranked.last.mode, ConnectionMode.worker);
  });

  test('a recent failure demotes an otherwise fast route', () {
    final ranked = rankEasyCandidates([
      _candidate(ConnectionMode.worker, latency: 50, failures: 3),
      _candidate(ConnectionMode.warp, latency: 400),
    ]);
    // 50 + 3 * 600 = 1850 > 400.
    expect(ranked.first.mode, ConnectionMode.warp);
  });

  test('a verified exit gets a small bonus', () {
    final ranked = rankEasyCandidates([
      _candidate(ConnectionMode.warp, latency: 200),
      _candidate(ConnectionMode.worker, latency: 200, verified: true),
    ]);
    expect(ranked.first.mode, ConnectionMode.worker);
  });

  test('ties are deterministic by the connection mode order', () {
    final first = rankEasyCandidates([
      _candidate(ConnectionMode.tor, latency: 100),
      _candidate(ConnectionMode.warp, latency: 100),
    ]);
    final second = rankEasyCandidates([
      _candidate(ConnectionMode.warp, latency: 100),
      _candidate(ConnectionMode.tor, latency: 100),
    ]);
    expect(first.map((c) => c.mode), second.map((c) => c.mode));
    expect(first.first.mode, ConnectionMode.warp);
  });

  test('attempts are capped and prefer answered routes', () {
    final attempts = easyAttempts([
      _candidate(ConnectionMode.worker),
      _candidate(ConnectionMode.warp, latency: 400),
      _candidate(ConnectionMode.tor, latency: 200),
      _candidate(ConnectionMode.psiphon, latency: 100),
      _candidate(ConnectionMode.masque, latency: 300),
      _candidate(ConnectionMode.node, latency: 500),
      _candidate(ConnectionMode.serverless, latency: 600),
    ]);
    expect(attempts, hasLength(easyAttemptLimit));
    expect(attempts.first.mode, ConnectionMode.psiphon);
    // Answered routes come first, fastest first; the dead worker route is ranked last and
    // falls outside the attempts even with the worker bonus.
    expect(attempts.map((c) => c.latencyMs), [100, 200, 300, 400, 500, 600]);
    expect(attempts.map((c) => c.mode), isNot(contains(ConnectionMode.worker)));
  });

  test('stage labels exist in both languages and busy stages are marked', () {
    for (final stage in EasyStage.values) {
      expect(stage.fa, isNotEmpty);
      expect(stage.en, isNotEmpty);
    }
    expect(EasyStage.measuring.isBusy, isTrue);
    expect(EasyStage.connected.isBusy, isFalse);
    expect(EasyStage.idle.isBusy, isFalse);
  });
}
