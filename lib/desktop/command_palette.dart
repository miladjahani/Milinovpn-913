import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../ui/mili_i18n.dart';

/// One row in the desktop command palette (Ctrl+K).
class PaletteAction {
  final String label;
  final String hint;
  final IconData icon;
  final VoidCallback run;

  const PaletteAction({
    required this.label,
    required this.icon,
    required this.run,
    this.hint = '',
  });
}

/// The desktop command palette: type to filter, Enter runs the first match, Escape closes.
Future<void> showCommandPalette(
  BuildContext context,
  List<PaletteAction> actions,
) {
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.45),
    builder: (_) => _CommandPalette(actions: actions),
  );
}

class _CommandPalette extends StatefulWidget {
  final List<PaletteAction> actions;
  const _CommandPalette({required this.actions});

  @override
  State<_CommandPalette> createState() => _CommandPaletteState();
}

class _CommandPaletteState extends State<_CommandPalette> {
  final _controller = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  List<PaletteAction> get _matches {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return widget.actions;
    return widget.actions
        .where(
          (a) =>
              a.label.toLowerCase().contains(q) ||
              a.hint.toLowerCase().contains(q),
        )
        .toList();
  }

  void _run(PaletteAction action) {
    Navigator.of(context).pop();
    action.run();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final matches = _matches;
    return Align(
      alignment: const Alignment(0, -0.35),
      child: Material(
        color: Colors.transparent,
        child: Container(
          width: 560,
          constraints: const BoxConstraints(maxHeight: 460),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: scheme.outlineVariant),
            boxShadow: const [
              BoxShadow(
                color: Color(0x33000000),
                blurRadius: 32,
                offset: Offset(0, 12),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                child: TextField(
                  controller: _controller,
                  autofocus: true,
                  textInputAction: TextInputAction.go,
                  onChanged: (v) => setState(() => _query = v),
                  onSubmitted: (_) {
                    if (matches.isNotEmpty) _run(matches.first);
                  },
                  decoration: InputDecoration(
                    border: InputBorder.none,
                    hintText: MiliLocale.t(
                      'یک فرمان یا صفحه را بنویسید…',
                      'Type a command or page…',
                    ),
                    prefixIcon: const Icon(Symbols.search_rounded),
                  ),
                ),
              ),
              Divider(height: 1, color: scheme.outlineVariant),
              Flexible(
                // The rows paint their ink on this Material, not on the decorated box above.
                child: Material(
                  color: Colors.transparent,
                  child: matches.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          MiliLocale.t('چیزی پیدا نشد', 'Nothing found'),
                          style: theme.textTheme.bodyMedium,
                        ),
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        itemCount: matches.length,
                        itemBuilder: (context, i) {
                          final action = matches[i];
                          return ListTile(
                            leading: Icon(action.icon, size: 20),
                            title: Text(action.label),
                            subtitle: action.hint.isEmpty
                                ? null
                                : Text(action.hint),
                            onTap: () => _run(action),
                          );
                        },
                      ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
                child: Row(
                  children: [
                    Icon(
                      Symbols.keyboard_return_rounded,
                      size: 15,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      MiliLocale.t('Enter اجرا · Esc بستن', 'Enter to run · Esc to close'),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
