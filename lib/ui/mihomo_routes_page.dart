import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../models/mihomo_routes.dart';
import '../services/mihomo_controller.dart';
import '../state/app_state.dart';
import 'expressive.dart';
import 'mili_i18n.dart';

/// Routes of the Mihomo engine: one node per purpose, the way Bowel routes
/// traffic. Each route is a proxy group over every subscription, and its
/// domains are written as rules before the catch-all.
class MihomoRoutesPage extends StatefulWidget {
  const MihomoRoutesPage({super.key});

  @override
  State<MihomoRoutesPage> createState() => _MihomoRoutesPageState();
}

class _MihomoRoutesPageState extends State<MihomoRoutesPage> {
  List<MihomoGroupInfo> _groups = const [];
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!MihomoController.isSupported) return;
    setState(() => _loading = true);
    final groups = await MihomoController.groups();
    if (!mounted) return;
    setState(() {
      _groups = groups;
      _loading = false;
    });
  }

  MihomoGroupInfo? _groupOf(MihomoRouteGroup route) {
    for (final group in _groups) {
      if (group.name == route.groupName) return group;
    }
    return null;
  }

  Future<void> _editDomains(AppState state, MihomoRouteGroup route) async {
    final controller = TextEditingController(text: route.domains.join('\n'));
    final saved = await showDialog<List<String>>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          MiliLocale.t('دامنه‌های ${route.groupName}', '${route.groupName} domains'),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              MiliLocale.t(
                'هر دامنه در یک خط. زیردامنه‌ها هم گرفته می‌شوند.',
                'One domain per line. Subdomains are covered too.',
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 10),
            TextField(
              controller: controller,
              minLines: 6,
              maxLines: 10,
              keyboardType: TextInputType.multiline,
              decoration: const InputDecoration(
                hintText: 'example.com\napi.example.com',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(MiliLocale.t('انصراف', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(
              controller.text
                  .split(RegExp(r'[\n,]'))
                  .map((line) => line.trim().toLowerCase())
                  .where((line) => line.isNotEmpty)
                  .toSet()
                  .toList(),
            ),
            child: Text(MiliLocale.t('ذخیره', 'Save')),
          ),
        ],
      ),
    );
    controller.dispose();
    if (saved == null) return;
    await state.saveMihomoRoutes(
      state.mihomoRoutes.update(route.id, (item) => item.copyWith(domains: saved)),
    );
  }

  Future<void> _pickNode(AppState state, MihomoRouteGroup route) async {
    var groups = _groups;
    if (groups.isEmpty) {
      await _load();
      groups = _groups;
    }
    if (!mounted) return;
    var info = _groupOf(route);
    final messenger = ScaffoldMessenger.of(context);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheet) {
          Future<void> testAll() async {
            setSheet(() {});
            final fresh = await MihomoController.testGroup(route.groupName);
            if (!context.mounted) return;
            setSheet(() {
              groups = fresh;
              for (final group in fresh) {
                if (group.name == route.groupName) info = group;
              }
            });
            if (mounted) setState(() => _groups = fresh);
          }

          Future<void> choose(String node) async {
            final ok = await MihomoController.select(route.groupName, node);
            if (!context.mounted) return;
            if (ok) {
              await state.saveMihomoRoutes(
                state.mihomoRoutes.update(
                  route.id,
                  (item) => item.copyWith(
                    mode: MihomoRouteMode.manual,
                    selected: node,
                  ),
                ),
              );
              if (!context.mounted) return;
            }
            if (!context.mounted) return;
            Navigator.of(context).pop();
            messenger.showSnackBar(
              SnackBar(
                content: Text(
                  ok
                      ? MiliLocale.t('نود انتخاب شد: $node', 'Node set: $node')
                      : MiliLocale.t(
                          'هسته پاسخ نداد؛ اتصال را بررسی کنید.',
                          'The core did not answer. Check the connection.',
                        ),
                ),
              ),
            );
          }

          final nodes = info?.nodes ?? const <MihomoNodeInfo>[];
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          MiliLocale.t(
                            'نود ${route.groupName}',
                            '${route.groupName} node',
                          ),
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: testAll,
                        icon: const Icon(Symbols.speed_rounded, size: 18),
                        label: Text(MiliLocale.t('تست همه', 'Test all')),
                      ),
                    ],
                  ),
                  if (nodes.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 26),
                      child: Text(
                        MiliLocale.t(
                          'برای دیدن نودها، اول با Mihomo وصل شوید.',
                          'Connect with Mihomo first to read its nodes.',
                        ),
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                          fontSize: 12,
                        ),
                      ),
                    )
                  else
                    Flexible(
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: nodes.length,
                        itemBuilder: (context, index) {
                          final node = nodes[index];
                          final current = info?.now == node.name;
                          return ListTile(
                            dense: true,
                            selected: current,
                            leading: Icon(
                              current
                                  ? Symbols.check_circle_rounded
                                  : Symbols.circle_rounded,
                              size: 20,
                            ),
                            title: Text(
                              node.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                            subtitle: Text(
                              node.delayLabel,
                              style: TextStyle(
                                fontSize: 10,
                                color: node.alive
                                    ? Theme.of(context).colorScheme.primary
                                    : Theme.of(context).colorScheme.onSurfaceVariant,
                              ),
                            ),
                            onTap: () => choose(node.name),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final routes = state.mihomoRoutes;
    return Scaffold(
      appBar: ExpressiveSubpageHeader(
        title: MiliLocale.t('مسیرها', 'Routes'),
        subtitle: MiliLocale.t(
          'برای هر کار یک نود؛ دستی یا سریع‌ترین',
          'One node per purpose, manual or fastest',
        ),
        actions: [
          IconButton(
            tooltip: MiliLocale.t('بارگذاری نودها', 'Reload nodes'),
            onPressed: _loading ? null : _load,
            icon: _loading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Symbols.refresh_rounded),
          ),
        ],
      ),
      body: ExpressivePageBackdrop(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
          children: [
            for (final route in routes.groups)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: _RouteCard(
                  route: route,
                  info: _groupOf(route),
                  onChanged: (next) => state.saveMihomoRoutes(
                    routes.update(route.id, (_) => next),
                  ),
                  onPickNode: () => _pickNode(state, route),
                  onEditDomains: () => _editDomains(state, route),
                  domains: routes.domainsOf(route).length,
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 6, 0),
              child: Text(
                MiliLocale.t(
                  'قانون‌ها به ترتیب نوشته می‌شوند: مسیرهای روشن، سپس گروه جهانی. '
                  'مسیرهای هدف‌دار هرگز مستقیم نمی‌شوند. «قفل خروج» همین را برای بقیه ترافیک هم می‌کند.',
                  'Rules are written in order: the routes you turned on, then the global '
                  'group. Purpose routes never go direct. Exit lock does the same for the '
                  'rest of the traffic.',
                ),
                style: TextStyle(
                  fontSize: 9.5,
                  height: 1.55,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RouteCard extends StatelessWidget {
  final MihomoRouteGroup route;
  final MihomoGroupInfo? info;
  final int domains;
  final ValueChanged<MihomoRouteGroup> onChanged;
  final VoidCallback onPickNode;
  final VoidCallback onEditDomains;

  const _RouteCard({
    required this.route,
    required this.info,
    required this.domains,
    required this.onChanged,
    required this.onPickNode,
    required this.onEditDomains,
  });

  static const _icons = <String, IconData>{
    'ai': Symbols.smart_toy_rounded,
    'streaming': Symbols.play_circle_rounded,
    'dev': Symbols.terminal_rounded,
    'social': Symbols.forum_rounded,
    'global': Symbols.public_rounded,
  };

  static const _labels = <String, (String, String)>{
    'ai': ('هوش مصنوعی', 'AI'),
    'streaming': ('پخش ویدیو', 'Streaming'),
    'dev': ('توسعه', 'Development'),
    'social': ('شبکه‌های اجتماعی', 'Social'),
    'global': ('جهانی', 'Global'),
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (fa, en) = _labels[route.id] ?? (route.id, route.id);
    final node = info?.now ?? route.selected;
    final delay = info?.nodes
        .where((item) => item.name == node)
        .map((item) => item.delayLabel)
        .firstOrNull;
    final active = route.isGlobal || route.enabled;
    return Opacity(
      opacity: active ? 1 : 0.55,
      child: BentoSurface(
        highlight: active && (route.locked || route.mode == MihomoRouteMode.auto),
        padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                BentoIcon(
                  _icons[route.id] ?? Symbols.alt_route_rounded,
                  size: 19,
                  box: 38,
                  filled: active,
                  color: active ? scheme.primary : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        MiliLocale.t(fa, en),
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        route.isGlobal
                            ? MiliLocale.t(
                                'هر چیزی که قانونی ندارد',
                                'Everything no rule matched',
                              )
                            : MiliLocale.t(
                                '$domains دامنه · ${route.groupName}',
                                '$domains domains · ${route.groupName}',
                              ),
                        style: TextStyle(
                          fontSize: 9.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!route.isGlobal)
                  Switch(
                    value: route.enabled,
                    onChanged: (value) =>
                        onChanged(route.copyWith(enabled: value)),
                  ),
              ],
            ),
            if (active && !route.isGlobal) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _ModeChip(
                    label: MiliLocale.t('دستی', 'Manual'),
                    icon: Symbols.touch_app_rounded,
                    selected: route.mode == MihomoRouteMode.manual,
                    onTap: () => onChanged(
                      route.copyWith(mode: MihomoRouteMode.manual),
                    ),
                  ),
                  _ModeChip(
                    label: MiliLocale.t('سریع‌ترین', 'Fastest'),
                    icon: Symbols.bolt_rounded,
                    selected: route.mode == MihomoRouteMode.auto,
                    onTap: () => onChanged(
                      route.copyWith(mode: MihomoRouteMode.auto),
                    ),
                  ),
                  _ModeChip(
                    label: MiliLocale.t('پیش‌فرض‌ها', 'Presets'),
                    icon: Symbols.list_alt_rounded,
                    selected: route.preset,
                    onTap: () => onChanged(route.copyWith(preset: !route.preset)),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: route.mode == MihomoRouteMode.manual
                          ? onPickNode
                          : null,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(
                          children: [
                            Icon(
                              Symbols.dns_rounded,
                              size: 15,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                node == null
                                    ? MiliLocale.t('نودی انتخاب نشده', 'No node chosen')
                                    : '$node${delay == null ? '' : ' · $delay'}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            if (route.mode == MihomoRouteMode.manual)
                              Icon(
                                Symbols.expand_more_rounded,
                                size: 17,
                                color: scheme.onSurfaceVariant,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: MiliLocale.t('دامنه‌ها', 'Domains'),
                    visualDensity: VisualDensity.compact,
                    onPressed: onEditDomains,
                    icon: const Icon(Symbols.edit_note_rounded, size: 19),
                  ),
                ],
              ),
            ],
            if (active && route.isGlobal) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _ModeChip(
                    label: MiliLocale.t('قفل خروج', 'Exit lock'),
                    icon: Symbols.lock_rounded,
                    selected: route.locked,
                    onTap: () =>
                        onChanged(route.copyWith(locked: !route.locked)),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: onPickNode,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Icon(
                        Symbols.dns_rounded,
                        size: 15,
                        color: scheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          node == null
                              ? MiliLocale.t('نودی انتخاب نشده', 'No node chosen')
                              : '$node${delay == null ? '' : ' · $delay'}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Icon(
                        Symbols.expand_more_rounded,
                        size: 17,
                        color: scheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ModeChip extends StatelessWidget {
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  const _ModeChip({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: selected
          ? scheme.primary.withValues(alpha: 0.16)
          : scheme.surfaceContainerHigh.withValues(alpha: 0.6),
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        borderRadius: BorderRadius.circular(11),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 14,
                color: selected ? scheme.primary : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  color: selected ? scheme.primary : scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
