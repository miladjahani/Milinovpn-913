import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mili_vpn/desktop/command_palette.dart';
import 'package:mili_vpn/desktop/desktop_frame.dart';
import 'package:mili_vpn/desktop/window_setup.dart';
import 'package:mili_vpn/services/updates.dart';
import 'package:mili_vpn/services/vpn_channel.dart';
import 'package:mili_vpn/state/app_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// AppState without its background network calls: a plain test has no event loop turn left
/// to collect a late failure, so ‎init()'s unawaited refreshes must not run here.
class _OfflineState extends AppState {
  @override
  Future<void> refreshUsage() async {}

  @override
  Future<void> refreshLanIp() async {}

  @override
  Future<void> refreshMyIps() async {}
}

void main() {
  group('window state', () {
    test('reads back a size it wrote', () {
      expect(parseWindowSize('1180x820'), const Size(1180, 820));
    });

    test('rejects missing, malformed and too-small sizes', () {
      expect(parseWindowSize(null), isNull);
      expect(parseWindowSize('big'), isNull);
      expect(parseWindowSize('1180'), isNull);
      // Below the desktop minimum: the window would be unusable.
      expect(parseWindowSize('200x200'), isNull);
    });

    test('reads back a position it wrote', () {
      expect(parseWindowPosition('32,-18'), const Offset(32, -18));
    });

    test('rejects a malformed position', () {
      expect(parseWindowPosition(null), isNull);
      expect(parseWindowPosition('left,right'), isNull);
    });
  });

  group('desktop shell', () {
    testWidgets('a wide window gets the rail beside the page', (tester) async {
      var selected = -1;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DesktopFrame(
              wide: true,
              selectedIndex: 0,
              onSelect: (i) => selected = i,
              items: const [
                (icon: Icons.dashboard, label: 'Dashboard'),
                (icon: Icons.radar, label: 'Scanner'),
              ],
              child: const Text('page'),
            ),
          ),
        ),
      );
      expect(find.text('Dashboard'), findsOneWidget);
      expect(find.text('Scanner'), findsOneWidget);
      expect(find.text('page'), findsOneWidget);

      await tester.tap(find.text('Scanner'));
      expect(selected, 1);
    });

    testWidgets('a narrow window keeps only the page', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DesktopFrame(
              wide: false,
              selectedIndex: 0,
              onSelect: (_) {},
              items: const [(icon: Icons.dashboard, label: 'Dashboard')],
              child: const Text('page'),
            ),
          ),
        ),
      );
      expect(find.text('page'), findsOneWidget);
      expect(find.text('Dashboard'), findsNothing);
    });

    testWidgets('the command palette filters and runs an action', (
      tester,
    ) async {
      var ran = '';
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showCommandPalette(context, [
                  PaletteAction(
                    icon: Icons.dashboard,
                    label: 'Dashboard',
                    run: () => ran = 'dashboard',
                  ),
                  PaletteAction(
                    icon: Icons.radar,
                    label: 'Scanner',
                    run: () => ran = 'scanner',
                  ),
                ]),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Dashboard'), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'sca');
      await tester.pumpAndSettle();
      expect(find.text('Dashboard'), findsNothing);

      await tester.tap(find.text('Scanner'));
      await tester.pumpAndSettle();
      expect(ran, 'scanner');
    });
  });

  group('desktop state', () {
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.linux);
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    test('starts without the Android channels and uses the desktop tunnel', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      expect(VpnChannel.isSupported, isFalse);

      final state = _OfflineState();
      await state.init();
      expect(state.status, VpnStatus.disconnected);

      // No node is configured, so connecting fails in the config builder and nothing is left
      // running rather than reaching for the Android channel.
      await state.connect();
      expect(state.status, VpnStatus.disconnected);
      expect(state.error, isNotNull);
      expect(state.desktopTunnel.isRunning, isFalse);
      state.dispose();
    });
  });

  group('desktop updates', () {
    http.Client releaseClient() => MockClient(
      (request) async => http.Response(
        jsonEncode({
          'tag_name': 'v9.9.9',
          'body': 'notes',
          'html_url': 'https://example.com/release',
          'assets': [
            {
              'name': 'miliconfig-9.9.9-arm64-v8a.apk',
              'browser_download_url': 'https://example.com/a.apk',
            },
            {
              'name': 'miliconfig-9.9.9-linux-x64.tar.gz',
              'browser_download_url': 'https://example.com/linux.tar.gz',
            },
            {
              'name': 'miliconfig-9.9.9-windows-x64-setup.exe',
              'browser_download_url': 'https://example.com/windows-setup.exe',
            },
          ],
        }),
        200,
      ),
    );

    test('picks the archive for this desktop platform', () async {
      final update = await UpdateChecker(releaseClient()).check(
        installed: '1.0.0',
        abis: const [],
        desktopAssetSuffix: 'windows-x64-setup.exe',
      );
      expect(update?.desktopName, 'miliconfig-9.9.9-windows-x64-setup.exe');
      expect(update?.desktopUrl, 'https://example.com/windows-setup.exe');
      expect(update?.apkUrl, isNull);
    });

    test('still picks the APK on Android', () async {
      final update = await UpdateChecker(releaseClient()).check(
        installed: '1.0.0',
        abis: const ['arm64-v8a'],
      );
      expect(update?.apkUrl, 'https://example.com/a.apk');
      expect(update?.desktopUrl, isNull);
    });

    test('a release without this platform archive is still offered', () async {
      final update = await UpdateChecker(releaseClient()).check(
        installed: '1.0.0',
        abis: const [],
        desktopAssetSuffix: 'linux-arm64.tar.gz',
      );
      expect(update?.desktopUrl, isNull);
      expect(update?.pageUrl, 'https://example.com/release');
    });
  });
}
