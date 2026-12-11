import 'dart:async';
import 'dart:io';

import 'mihomo_probe_route.dart';

/// End-to-end probes explicitly sent through Mihomo loopback mixed-port.
/// Android excludes the app package from its VPN to prevent native socket recursion;
/// therefore DIRECT app sockets would bypass the tunnel and create false positives.
class MihomoConnectivityResult {
  final bool downloadOk;
  final bool uploadOk;
  final String code;
  final String message;

  const MihomoConnectivityResult({
    required this.downloadOk,
    required this.uploadOk,
    required this.code,
    required this.message,
  });

  bool get ok => downloadOk && uploadOk;
}

class MihomoConnectivityProbe {
  const MihomoConnectivityProbe._();

  static Future<MihomoConnectivityResult> run({
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final client = HttpClient()..connectionTimeout = timeout;
    // Never fall back to DIRECT: the app is excluded from Android's VPN.
    // Explicitly enter Mihomo's local HTTP proxy so a probe cannot pass outside it.
    client.findProxy = (_) => MihomoProbeRoute.directive;
    var downloadOk = false;
    var uploadOk = false;
    String failure = 'network_unreachable';
    try {
      final getUri = Uri.https('www.gstatic.com', '/generate_204');
      final getRequest = await client.getUrl(getUri).timeout(timeout);
      getRequest.followRedirects = false;
      final getResponse = await getRequest.close().timeout(timeout);
      await getResponse.drain<void>().timeout(timeout);
      downloadOk = getResponse.statusCode == HttpStatus.noContent ||
          getResponse.statusCode == HttpStatus.ok;
      if (!downloadOk) failure = 'https_download_failed';

      // A fixed, non-sensitive 16-byte payload proves the outbound request path.
      // No user data, subscription URL, or credentials are sent to this endpoint.
      final postUri = Uri.https('speed.cloudflare.com', '/__up');
      final postRequest = await client.postUrl(postUri).timeout(timeout);
      postRequest.headers.contentType = ContentType('text', 'plain', charset: 'utf-8');
      postRequest.write('mili-vpn-probe');
      final postResponse = await postRequest.close().timeout(timeout);
      await postResponse.drain<void>().timeout(timeout);
      uploadOk = postResponse.statusCode == HttpStatus.ok;
      if (!uploadOk) failure = 'https_upload_failed';

      if (downloadOk && uploadOk) {
        return const MihomoConnectivityResult(
          downloadOk: true,
          uploadOk: true,
          code: 'online',
          message: 'HTTPS download and upload probes succeeded through the active VPN route.',
        );
      }
      return MihomoConnectivityResult(
        downloadOk: downloadOk,
        uploadOk: uploadOk,
        code: failure,
        message: _message(failure, downloadOk, uploadOk),
      );
    } on HandshakeException {
      failure = 'tls_handshake_failed';
    } on SocketException catch (error) {
      final detail = error.message.toLowerCase();
      failure = detail.contains('failed host lookup') ||
              detail.contains('name or service not known') ||
              detail.contains('no address associated')
          ? 'dns_resolution_failed'
          : 'socket_connection_failed';
    } on TimeoutException {
      failure = 'probe_timeout';
    } on HttpException {
      failure = 'http_protocol_failed';
    } catch (_) {
      failure = 'probe_failed';
    } finally {
      client.close(force: true);
    }
    return MihomoConnectivityResult(
      downloadOk: downloadOk,
      uploadOk: uploadOk,
      code: failure,
      message: _message(failure, downloadOk, uploadOk),
    );
  }

  static String _message(String code, bool download, bool upload) {
    if (code == 'dns_resolution_failed') return 'VPN is active, but DNS resolution failed during the internet probe.';
    if (code == 'tls_handshake_failed') return 'The route was reached, but HTTPS/TLS negotiation failed.';
    if (code == 'probe_timeout') return 'The end-to-end VPN traffic probe timed out.';
    if (code == 'socket_connection_failed') return 'The VPN route could not establish an outbound network connection.';
    if (code == 'http_protocol_failed') return 'The remote endpoint returned an invalid HTTP response.';
    if (!download) return 'HTTPS download probe failed through the VPN route.';
    if (!upload) return 'HTTPS download worked, but the outbound upload probe failed.';
    return 'The end-to-end VPN internet probe failed.';
  }
}
