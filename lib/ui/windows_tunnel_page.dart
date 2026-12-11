import 'dart:async';

import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../desktop/desktop_net.dart';
import '../desktop/desktop_tunnel.dart';
import '../desktop/windows_engines.dart';
import '../services/local_proxy.dart';
import '../desktop/windows_tunnel.dart';
import '../state/app_state.dart';
import 'mili_i18n.dart';

/// Opens the Windows tunnel checks: what the capture actually is, whether Windows
/// created the adapter and moved the default route into it, and that the driver and
/// the bundled core are the ones this install shipped.
Future<void> showWindowsTunnelPage(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (context) => const _WindowsTunnelSheet(),
  );
}

class _WindowsTunnelSheet extends StatefulWidget {
  const _WindowsTunnelSheet();

  @override
  State<_WindowsTunnelSheet> createState() => _WindowsTunnelSheetState();
}

class _WindowsTunnelSheetState extends State<_WindowsTunnelSheet> {
  bool _checking = true;
  WindowsTunnelState? _state;
  String? _core;
  String? _driver;
  String? _version;
  String? _tor;
  String? _mihomo;
  String? _torVersion;
  String? _mihomoVersion;

  /// What a request through the running tunnel really returned: the exit address and the
  /// delay, or why nothing came back.
  bool? _liveOk;
  String? _liveDetail;

  @override
  void initState() {
    super.initState();
    unawaited(_check());
  }

  Future<void> _check() async {
    setState(() => _checking = true);
    final core = DesktopTunnel.findCore();
    final state = await WindowsProbe.verify();
    final driver = core == null ? null : WindowsTunnel.wintunBeside(core);
    final version = core == null ? null : await WindowsTunnel.coreVersion(core);
    final tor = WindowsEngines.torExecutable();
    final mihomo = WindowsEngines.mihomoExecutable();
    final torVersion = tor == null ? null : await WindowsEngines.version(tor);
    final mihomoVersion = mihomo == null
        ? null
        : await WindowsEngines.version(mihomo, arguments: const ['-v']);
    // The engines' ports answer as soon as a config loads; only a request through one
    // proves the machine is really inside the tunnel.
    bool? liveOk;
    String? liveDetail; 
    for (final port in [LocalProxy.port, WindowsEngines.mihomoMixedPort]) {
      if (!await DesktopNet.listening(port)) continue;
      final check = await DesktopNet.verify(port: port);
      if (check.ok) {
        final delay = await DesktopNet.delay(port: port);
        liveOk = true;
        liveDetail = MiliLocale.t(
          'آی‌پی خروجی ${check.exitIp} از پورت $port'
              '${delay == null ? '' : ' · ${delay}ms'}',
          'Exit ${check.exitIp} through port $port'
              '${delay == null ? '' : ' · ${delay}ms'}',
        );
        break;
      }
      liveOk ??= false;
      liveDetail = MiliLocale.t(
        'پورت $port باز است ولی هیچ درخواستی از آن بیرون نرفت (${check.reason})',
        'Port $port is open but no request got out (${check.reason})',
      );
    }
    if (!mounted) return;
    setState(() {
      _checking = false;
      _liveOk = liveOk;
      _liveDetail = liveDetail;
      _state = state;
      _core = core;
      _driver = driver;
      _version = version;
      _tor = tor;
      _mihomo = mihomo;
      _torVersion = torVersion;
      _mihomoVersion = mihomoVersion;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tunnel = AppScope.of(context).desktopTunnel;
    final state = _state;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: scheme.outlineVariant,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Icon(Symbols.monitor_rounded, color: scheme.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      MiliLocale.t(
                        'بررسی تونل ویندوز',
                        'Windows tunnel checks',
                      ),
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: MiliLocale.t('بررسی دوباره', 'Check again'),
                    onPressed: _checking ? null : _check,
                    icon: const Icon(Symbols.refresh_rounded),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                MiliLocale.t(
                  'این صفحه بررسی می‌کند که ترافیک واقعاً از کارت مجازی عبور می‌کند، نه این‌که فقط هسته بالا آمده باشد.',
                  'This page checks that traffic really goes through the virtual adapter, not only that the core started.',
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              _CheckRow(
                title: MiliLocale.t('حالت ضبط', 'Capture mode'),
                detail: switch (tunnel.mode) {
                  TunnelMode.wholeSystem => MiliLocale.t(
                    'کل سیستم — همهٔ برنامه‌ها',
                    'Whole system — every program',
                  ),
                  TunnelMode.systemProxy => MiliLocale.t(
                    'فقط پروکسی سیستم',
                    'System proxy only',
                  ),
                  TunnelMode.off => MiliLocale.t('خاموش', 'Off'),
                },
                ok: tunnel.mode == TunnelMode.wholeSystem,
                pending: tunnel.mode == TunnelMode.systemProxy,
              ),
              if (tunnel.note != null)
                Padding(
                  padding: const EdgeInsets.only(left: 30, bottom: 6),
                  child: Text(
                    tunnel.note!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              if (_liveOk != null)
                _CheckRow(
                  title: MiliLocale.t(
                    'ترافیک واقعی از تونل',
                    'Traffic really leaves the tunnel',
                  ),
                  detail: _liveDetail ?? '',
                  ok: _liveOk ?? false,
                  pending: false,
                ),
              _CheckRow(
                title: MiliLocale.t('کارت مجازی و مسیر پیش‌فرض', 'Adapter and default route'),
                detail: _checking
                    ? MiliLocale.t('در حال بررسی…', 'Checking…')
                    : state?.summary ??
                          MiliLocale.t('نامشخص', 'Unknown'),
                ok: state?.passed ?? false,
                pending: _checking || !(state?.checked ?? false),
              ),
              if (!_checking && state != null && state.checked && !state.passed)
                Padding(
                  padding: const EdgeInsets.only(left: 30, bottom: 6),
                  child: Text(
                    MiliLocale.t(
                      'کارت ساخته نشده یا مسیر پیش‌فرض هنوز از کارت فیزیکی بیرون می‌رود؛ برنامه به‌جای ادعای تونل، پروکسی سیستم را روشن می‌کند. با اجرای دوباره به‌عنوان ادمین دوباره امتحان کنید.',
                      'The adapter is missing or the default route still leaves through the physical card; the app uses the system proxy instead of claiming a tunnel. Run the app as administrator and try again.',
                    ),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.error,
                    ),
                  ),
                ),
              _CheckRow(
                title: MiliLocale.t('درایور کارت (wintun.dll)', 'Adapter driver (wintun.dll)'),
                detail: _driver == null
                    ? MiliLocale.t('پیدا نشد', 'Not found')
                    : _driver!,
                ok: _driver != null,
                pending: _checking,
              ),
              _CheckRow(
                title: MiliLocale.t('هستهٔ Xray', 'Xray core'),
                detail: _version ??
                    (_core == null
                        ? MiliLocale.t('پیدا نشد', 'Not found')
                        : _core!),
                ok: _core != null,
                pending: _checking,
              ),
              _CheckRow(
                title: MiliLocale.t('موتور Tor (tor.exe)', 'Tor engine (tor.exe)'),
                detail: _torVersion ??
                    _tor ??
                    MiliLocale.t(
                      'نصب نشده — نصب‌کنندهٔ جدید Tor را کنار برنامه می‌گذارد',
                      'Not installed — the current installer ships Tor beside the app',
                    ),
                ok: _tor != null,
                pending: _checking,
              ),
              _CheckRow(
                title: MiliLocale.t(
                  'موتور Mihomo (mihomo.exe)',
                  'Mihomo engine (mihomo.exe)',
                ),
                detail: _mihomoVersion ??
                    _mihomo ??
                    MiliLocale.t(
                      'نصب نشده — نصب‌کنندهٔ جدید Mihomo را کنار برنامه می‌گذارد',
                      'Not installed — the current installer ships Mihomo beside the app',
                    ),
                ok: _mihomo != null,
                pending: _checking,
              ),
              _CheckRow(
                title: MiliLocale.t(
                  'تونل کل سیستم (سبک NekoBox / Throne)',
                  'Whole-system tunnel (NekoBox / Throne style)',
                ),
                detail: MiliLocale.t(
                  'Mihomo کارت مجازی MiliMihomo را می‌سازد و مسیر پیش‌فرض را به آن می‌برد؛ Xray کارت MiliConfig را می‌سازد. اگر کارت ساخته نشود، پروکسی سیستم روشن می‌شود.',
                  'Mihomo creates the MiliMihomo adapter and moves the default route into it; Xray creates MiliConfig. If neither adapter can be created, the system proxy is used.',
                ),
                ok: _mihomo != null || _core != null,
                pending: _checking,
              ),
              if (state != null && state.checked && state.build != null)
                _CheckRow(
                  title: MiliLocale.t('نسخهٔ ویندوز', 'Windows version'),
                  detail: state.isWindows11
                      ? MiliLocale.t(
                          'ویندوز ۱۱ (ساخت ${state.build})',
                          'Windows 11 (build ${state.build})',
                        )
                      : MiliLocale.t(
                          'ساخت ${state.build}',
                          'Build ${state.build}',
                        ),
                  ok: state.isWindows11,
                  pending: false,
                ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  onPressed: _checking ? null : _check,
                  icon: const Icon(Symbols.refresh_rounded, size: 18),
                  label: Text(
                    MiliLocale.t('بررسی دوباره', 'Check again'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CheckRow extends StatelessWidget {
  final String title;
  final String detail;
  final bool ok;
  final bool pending;

  const _CheckRow({
    required this.title,
    required this.detail,
    required this.ok,
    required this.pending,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = pending
        ? scheme.onSurfaceVariant
        : ok
        ? scheme.primary
        : scheme.error;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(
              pending
                  ? Symbols.hourglass_empty_rounded
                  : ok
                  ? Symbols.check_circle_rounded
                  : Symbols.error_rounded,
              size: 18,
              color: color,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  detail,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
