import 'package:flutter_test/flutter_test.dart';
import 'package:mili_vpn/state/app_state.dart';
import 'package:mili_vpn/models/settings.dart';
import 'package:mili_vpn/services/vpn_channel.dart';

void main() {
  group('AppState.activeProxyPort', () {
    test('uses Mihomo mixed port while Mihomo is active', () {
      final state = AppState();
      state.device = DeviceSettings.fromJson({'engine': 'mihomo'});
      state.status = VpnStatus.connected;
      expect(state.activeProxyPort, 7892);
      state.dispose();
    });

    test('uses Xray local port while Xray is active', () {
      final state = AppState();
      state.device = DeviceSettings.fromJson({'engine': 'xray'});
      state.status = VpnStatus.connected;
      expect(state.activeProxyPort, 10808);
      state.dispose();
    });
  });
}
