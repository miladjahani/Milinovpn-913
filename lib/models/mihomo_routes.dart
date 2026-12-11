import 'dart:convert';

/// Which node a route uses: the one the user picked, or the fastest one.
enum MihomoRouteMode { manual, auto }

/// One route in the Mihomo engine: a purpose (AI, streaming, development,
/// social) with its own proxy group.
///
/// The idea comes from Bowel, which gives each purpose its own node. Mihomo
/// carries it out: every route is a proxy group of the same providers, and its
/// domains point at that group in the rule list.
class MihomoRouteGroup {
  /// Stable key: `ai`, `streaming`, `dev`, `social` or `global`.
  final String id;

  /// False leaves the route's domains on the global group.
  final bool enabled;

  /// True emits the built-in domain list of this purpose.
  final bool preset;

  /// Exit lock: the group has no DIRECT fallback, so a dead node cuts traffic
  /// instead of sending it around the tunnel.
  final bool locked;

  /// Manual keeps a chosen node; auto lets mihomo pick the fastest one.
  final MihomoRouteMode mode;

  /// The node picked in manual mode; null means the group's own default.
  final String? selected;

  /// Domains added by the user, matched as DOMAIN-SUFFIX.
  final List<String> domains;

  const MihomoRouteGroup({
    required this.id,
    this.enabled = true,
    this.preset = true,
    this.locked = false,
    this.mode = MihomoRouteMode.manual,
    this.selected,
    this.domains = const [],
  });

  bool get isGlobal => id == 'global';

  /// The proxy group name in the generated mihomo config.
  String get groupName => isGlobal ? MihomoRoutes.globalGroup : 'MILI-${id.toUpperCase()}';

  MihomoRouteGroup copyWith({
    bool? enabled,
    bool? preset,
    bool? locked,
    MihomoRouteMode? mode,
    String? selected,
    bool clearSelected = false,
    List<String>? domains,
  }) => MihomoRouteGroup(
    id: id,
    enabled: enabled ?? this.enabled,
    preset: preset ?? this.preset,
    locked: locked ?? this.locked,
    mode: mode ?? this.mode,
    selected: clearSelected ? null : (selected ?? this.selected),
    domains: domains ?? this.domains,
  );

  factory MihomoRouteGroup.fromJson(Map<String, dynamic> json) {
    final mode = json['mode'] == 'auto' ? MihomoRouteMode.auto : MihomoRouteMode.manual;
    return MihomoRouteGroup(
      id: '${json['id'] ?? ''}',
      enabled: json['enabled'] != false,
      preset: json['preset'] != false,
      locked: json['locked'] == true,
      mode: mode,
      selected: (json['selected'] as String?)?.trim().isEmpty == true
          ? null
          : (json['selected'] as String?)?.trim(),
      domains: [
        for (final value in (json['domains'] as List? ?? const []))
          if ('$value'.trim().isNotEmpty) '$value'.trim(),
      ],
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'enabled': enabled,
    'preset': preset,
    'locked': locked,
    'mode': mode.name,
    if (selected != null) 'selected': selected,
    if (domains.isNotEmpty) 'domains': domains,
  };
}

/// Every route of the Mihomo engine, in the order the rules are written.
class MihomoRoutes {
  final List<MihomoRouteGroup> groups;

  const MihomoRoutes(this.groups);

  /// The global group every unmatched connection ends in.
  static const globalGroup = 'MILI';

  /// The domains each purpose starts with. A domain here follows the whole
  /// host: `openai.com` also covers `api.openai.com`.
  static const presets = <String, List<String>>{
    'ai': [
      'openai.com',
      'chatgpt.com',
      'oaistatic.com',
      'oaiusercontent.com',
      'anthropic.com',
      'claude.ai',
      'gemini.google.com',
      'aistudio.google.com',
      'copilot.microsoft.com',
      'perplexity.ai',
      'poe.com',
      'grok.com',
      'x.ai',
      'mistral.ai',
      'huggingface.co',
      'openrouter.ai',
      'deepseek.com',
      'midjourney.com',
      'suno.com',
      'elevenlabs.io',
      'manus.im',
    ],
    'streaming': [
      'netflix.com',
      'nflxvideo.net',
      'nflximg.net',
      'youtube.com',
      'youtubekids.com',
      'googlevideo.com',
      'ytimg.com',
      'disneyplus.com',
      'bamgrid.com',
      'hulu.com',
      'hbomax.com',
      'max.com',
      'primevideo.com',
      'amazonvideo.com',
      'aiv-cdn.net',
      'spotify.com',
      'scdn.co',
      'twitch.tv',
      'ttvnw.net',
      'dazn.com',
      'crunchyroll.com',
      'vrv.co',
      'bilibili.com',
      'iq.com',
      'vimeo.com',
      'soundcloud.com',
      'tidal.com',
      'tv.apple.com',
      'music.apple.com',
      'deezer.com',
      'pluto.tv',
      'tubitv.com',
      'viu.com',
    ],
    'dev': [
      'github.com',
      'githubusercontent.com',
      'githubassets.com',
      'ghcr.io',
      'gitlab.com',
      'bitbucket.org',
      'docker.com',
      'docker.io',
      'registry-1.docker.io',
      'npmjs.org',
      'npmjs.com',
      'yarnpkg.com',
      'pypi.org',
      'pythonhosted.org',
      'crates.io',
      'golang.org',
      'go.dev',
      'proxy.golang.org',
      'stackoverflow.com',
      'stackexchange.com',
      'jetbrains.com',
      'cursor.com',
      'windsurf.com',
      'sourceforge.net',
      'maven.org',
      'gradle.org',
    ],
    'social': [
      'telegram.org',
      't.me',
      'telegram.me',
      'telegram-cdn.org',
      'whatsapp.com',
      'whatsapp.net',
      'instagram.com',
      'cdninstagram.com',
      'facebook.com',
      'fbcdn.net',
      'messenger.com',
      'x.com',
      'twitter.com',
      'twimg.com',
      'reddit.com',
      'redd.it',
      'redditmedia.com',
      'discord.com',
      'discordapp.com',
      'discord.gg',
      'linkedin.com',
      'licdn.com',
      'threads.net',
      'threads.com',
      'signal.org',
      'whispersystems.org',
      'snapchat.com',
      'sc-cdn.net',
      'pinterest.com',
      'pinimg.com',
      'tiktok.com',
      'tiktokcdn.com',
      'bsky.app',
      'mastodon.social',
      'vk.com',
      'line.me',
      'naver.com',
    ],
    'global': [],
  };

  /// Every route on, each with its built-in list and no exit lock.
  static MihomoRoutes get defaults => MihomoRoutes([
    for (final id in const ['ai', 'streaming', 'dev', 'social', 'global'])
      MihomoRouteGroup(id: id),
  ]);

  MihomoRouteGroup group(String id) => groups.firstWhere(
    (item) => item.id == id,
    orElse: () => MihomoRouteGroup.fromJson({'id': id}),
  );

  MihomoRoutes update(String id, MihomoRouteGroup Function(MihomoRouteGroup) change) =>
      MihomoRoutes([for (final item in groups) item.id == id ? change(item) : item]);

  /// Reads a stored payload, keeping the defaults for routes it does not hold,
  /// so a new route appears after an update instead of vanishing.
  static MihomoRoutes decode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return defaults;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return defaults;
      final stored = <String, MihomoRouteGroup>{};
      for (final entry in decoded.whereType<Map>()) {
        final group = MihomoRouteGroup.fromJson(
          Map<String, dynamic>.from(entry),
        );
        if (group.id.isNotEmpty) stored[group.id] = group;
      }
      if (stored.isEmpty) return defaults;
      final merged = <MihomoRouteGroup>[];
      for (final fallback in defaults.groups) {
        merged.add(stored[fallback.id] ?? fallback);
      }
      // A route this build no longer knows stays out of the config.
      return MihomoRoutes(merged);
    } catch (_) {
      return defaults;
    }
  }

  String encode() => jsonEncode([for (final item in groups) item.toJson()]);

  /// The domains of one route: its preset plus the user's own, without repeats.
  List<String> domainsOf(MihomoRouteGroup item) {
    if (!item.enabled || item.isGlobal) return const [];
    final seen = <String>{};
    final out = <String>[];
    for (final domain in [
      if (item.preset) ...presets[item.id] ?? const <String>[],
      ...item.domains,
    ]) {
      final clean = domain.trim().toLowerCase();
      if (clean.isEmpty || !seen.add(clean)) continue;
      out.add(clean);
    }
    return out;
  }
}
