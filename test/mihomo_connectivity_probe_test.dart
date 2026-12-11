import 'package:flutter_test/flutter_test.dart';
import 'package:mili_vpn/services/mihomo_connectivity_probe.dart';

void main() {
  test('internet readiness requires both download and upload probes', () {
    expect(
      const MihomoConnectivityResult(
        downloadOk: true,
        uploadOk: true,
        code: 'online',
        message: 'ok',
      ).ok,
      isTrue,
    );
    expect(
      const MihomoConnectivityResult(
        downloadOk: true,
        uploadOk: false,
        code: 'https_upload_failed',
        message: 'upload failed',
      ).ok,
      isFalse,
    );
    expect(
      const MihomoConnectivityResult(
        downloadOk: false,
        uploadOk: true,
        code: 'https_download_failed',
        message: 'download failed',
      ).ok,
      isFalse,
    );
  });
}
