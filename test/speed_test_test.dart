import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:mili_vpn/services/speed_test.dart';

/// A client that answers the download and upload endpoints with real bodies, so
/// the runner's own accounting is what the test checks.
http.Client _fakeClient({
  bool downloadWorks = true,
  bool uploadWorks = true,
  int downloadBytes = 1024 * 1024,
}) {
  return MockClient.streaming((request, bodyStream) async {
    final url = request.url.toString();
    if (url.contains('__down')) {
      final bytes = int.tryParse(request.url.queryParameters['bytes'] ?? '0') ?? 0;
      if (bytes == 0) {
        return http.StreamedResponse(
          const Stream<List<int>>.empty(),
          204,
        );
      }
      if (!downloadWorks) throw const SocketExceptionStub();
      return http.StreamedResponse(
        Stream<List<int>>.value(Uint8List(downloadBytes)),
        200,
        contentLength: downloadBytes,
      );
    }
    if (url.contains('__up')) {
      if (!uploadWorks) throw const SocketExceptionStub();
      return http.StreamedResponse(const Stream<List<int>>.empty(), 200);
    }
    return http.StreamedResponse(const Stream<List<int>>.empty(), 404);
  });
}

class SocketExceptionStub implements Exception {
  const SocketExceptionStub();
  @override
  String toString() => 'SocketException: connection refused';
}

void main() {
  test('measures a real download and a real upload in one run', () async {
    final stages = <String>[];
    final runner = SpeedTestRunner(
      onProgress: (_, stage) {
        if (stages.isEmpty || stages.last != stage) stages.add(stage);
      },
    );
    final report = await runner.run(
      _fakeClient(),
      uploadBytes: 2 * 1024 * 1024,
    );

    expect(report.downMbps, greaterThan(0));
    expect(report.bytesDown, greaterThan(0));
    expect(report.upMbps, greaterThan(0));
    expect(report.bytesUp, greaterThan(0));
    expect(report.downError, isNull);
    expect(report.upError, isNull);
    expect(report.ok, isTrue);
    expect(stages, contains('download'));
    expect(stages, contains('upload'));
  });

  test('still measures the upload when every download mirror fails', () async {
    final runner = SpeedTestRunner();
    final report = await runner.run(
      _fakeClient(downloadWorks: false),
      uploadBytes: 2 * 1024 * 1024,
    );

    expect(report.downMbps, 0);
    expect(report.downError, isNotNull);
    expect(report.upMbps, greaterThan(0));
    expect(report.upError, isNull);
    expect(report.failureNotice, contains('download'));
  });

  test('reports a download error and an upload error separately', () async {
    final runner = SpeedTestRunner();
    final report = await runner.run(
      _fakeClient(downloadWorks: false, uploadWorks: false),
    );

    expect(report.ok, isFalse);
    expect(report.failureNotice, contains('download'));
    expect(report.failureNotice, contains('upload'));
  });

  test('names the mirror that answered', () async {
    final runner = SpeedTestRunner();
    final report = await runner.run(_fakeClient());
    expect(report.server, 'Cloudflare Edge');
  });
}
