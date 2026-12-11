import 'xray_config.dart';

/// The steps the smart engine reports while it works. The dashboard shows the
/// current one under the connect button, so the user never stares at a spinner
/// without knowing what is happening.
enum EasyStage {
  idle,
  checkingNetwork,
  scanning,
  measuring,
  connecting,
  verifying,
  connected,
  failed,
}

extension EasyStageText on EasyStage {
  String get fa => switch (this) {
    EasyStage.idle => 'حالت آسان آماده است',
    EasyStage.checkingNetwork => 'بررسی شبکه…',
    EasyStage.scanning => 'اسکن خودکار آی‌پی‌های تمیز…',
    EasyStage.measuring => 'اندازه‌گیری سرعت و پایداری مسیرها…',
    EasyStage.connecting => 'اتصال به بهترین مسیر…',
    EasyStage.verifying => 'بررسی آی‌پی خروجی واقعی…',
    EasyStage.connected => 'متصل شد',
    EasyStage.failed => 'اتصال ناموفق بود',
  };

  String get en => switch (this) {
    EasyStage.idle => 'Easy mode is ready',
    EasyStage.checkingNetwork => 'Checking the network…',
    EasyStage.scanning => 'Auto-scanning clean IPs…',
    EasyStage.measuring => 'Measuring route speed and stability…',
    EasyStage.connecting => 'Connecting to the best route…',
    EasyStage.verifying => 'Verifying the real exit IP…',
    EasyStage.connected => 'Connected',
    EasyStage.failed => 'Connection failed',
  };

  bool get isBusy =>
      this == EasyStage.checkingNetwork ||
      this == EasyStage.scanning ||
      this == EasyStage.measuring ||
      this == EasyStage.connecting ||
      this == EasyStage.verifying;
}

/// One route the smart engine can try.
class EasyCandidate {
  final ConnectionMode mode;
  final String label;

  /// The address a latency probe dials. Null for routes without a plain TCP
  /// endpoint (Psiphon, Tor); those keep [latencyMs] as a static estimate.
  final String? host;
  final int port;

  /// Measured TCP latency, or a static estimate when [host] is null.
  final int? latencyMs;

  /// Recent failed connections, used as a stability penalty.
  final int failures;

  /// This route has already produced a verified exit IP on this install.
  final bool verified;

  /// Node mode: an existing chain proxy id, or a chain built for this attempt
  /// (Proton). The link is only held in memory; the chain is saved on connect.
  final String? chainId;
  final String? chainName;
  final String? chainLink;

  /// Worker mode: the deployment this route dials and the wire protocol it uses.
  /// The smart engine walks every protocol of a deployment before it gives up on
  /// the host, the way a user would try each setting by hand.
  final String? deploymentKey;
  final String? workerProtocol;

  const EasyCandidate({
    required this.mode,
    required this.label,
    this.host,
    this.port = 443,
    this.latencyMs,
    this.failures = 0,
    this.verified = false,
    this.chainId,
    this.chainName,
    this.chainLink,
    this.deploymentKey,
    this.workerProtocol,
  });

  EasyCandidate withLatency(int? value) => EasyCandidate(
    mode: mode,
    label: label,
    host: host,
    port: port,
    latencyMs: value,
    failures: failures,
    verified: verified,
    chainId: chainId,
    chainName: chainName,
    chainLink: chainLink,
    deploymentKey: deploymentKey,
    workerProtocol: workerProtocol,
  );

  /// Identifies this exact route (a chain, a Proton profile, a deployment on one
  /// protocol), so a failure is remembered against the node that failed rather
  /// than its whole mode.
  String get key =>
      chainId ??
      chainName ??
      (deploymentKey == null ? mode.name : '$deploymentKey:$workerProtocol');

  /// Lower is better. A route that never answered costs [unreachableCost]; each
  /// recent failure adds [failurePenalty]; a verified exit gets a small bonus.
  /// Worker and Pages deployments get [deploymentBonus] on top: the app is built
  /// around them, and they are the routes the user wants first.
  double get score {
    final base = (latencyMs ?? unreachableCost).toDouble();
    final preferred = mode == ConnectionMode.worker ? deploymentBonus : 0;
    return base + failures * failurePenalty - (verified ? verifiedBonus : 0) - preferred;
  }

  static const unreachableCost = 4000;
  static const failurePenalty = 600;
  static const verifiedBonus = 150;
  static const deploymentBonus = 120;
}

/// Orders [candidates] for the smart engine: available routes first, best score
/// first, ties broken by the mode's own order so the choice is deterministic.
List<EasyCandidate> rankEasyCandidates(Iterable<EasyCandidate> candidates) {
  final ranked = candidates.toList();
  ranked.sort((a, b) {
    final byScore = a.score.compareTo(b.score);
    if (byScore != 0) return byScore;
    return a.mode.index.compareTo(b.mode.index);
  });
  return ranked;
}

/// How many routes the engine tries before giving up. Six covers a blocked worker
/// protocol, a second worker protocol, a Pages deployment, a dead node, a WARP
/// endpoint and still leaves one more honest attempt.
const easyAttemptLimit = 6;

/// A route that answered is preferred over one that never did, even when the
/// unreachable one has a lower static estimate.
List<EasyCandidate> easyAttempts(
  Iterable<EasyCandidate> candidates, {
  int limit = easyAttemptLimit,
}) {
  final ranked = rankEasyCandidates(candidates);
  final alive = ranked.where((c) => c.latencyMs != null).toList();
  final dead = ranked.where((c) => c.latencyMs == null).toList();
  return [...alive, ...dead].take(limit).toList();
}
