import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:musicflow_app/core/update_service.dart';

/// Serves the release API normally, then lets the asset download stall with no
/// bytes and no error, like a connection that dies mid-transfer.
class _StallingClient extends http.BaseClient {
  _StallingClient(this.releaseBody);

  final String releaseBody;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.url.toString() == updateApiUrl) {
      final bytes = utf8.encode(releaseBody);
      return http.StreamedResponse(Stream.value(bytes), 200,
          contentLength: bytes.length);
    }
    final stalled = StreamController<List<int>>();
    return http.StreamedResponse(stalled.stream, 200, contentLength: 4096);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final apkBytes = List<int>.generate(2048, (i) => i % 251);
  final apkSha = sha256.convert(apkBytes).toString();

  Map<String, dynamic> release({
    String tag = 'v1.2.0',
    String body = '修复若干问题\n第二行',
    String name = 'MusicFlow-Android.apk',
    String? digest,
    List<Map<String, dynamic>>? assets,
  }) =>
      {
        'tag_name': tag,
        'body': body,
        'assets': assets ??
            [
              {
                'name': name,
                'browser_download_url': 'https://example.test/$name',
                'size': apkBytes.length,
                'digest': digest ?? '',
              },
              {
                'name': 'source.zip',
                'browser_download_url': 'https://example.test/source.zip',
                'size': 1,
              },
            ],
      };

  late Directory dir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('mf_update_test');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  UpdateService build(http.Client client, String version,
          {UpdateTarget target = UpdateTarget.android}) =>
      UpdateService(
        client: client,
        currentVersion: version,
        target: target,
        updatesDir: () async => dir,
        checkInterval: const Duration(hours: 1),
        firstCheckDelay: const Duration(hours: 1),
      );

  http.Response api(Map<String, dynamic> json) => http.Response(
        jsonEncode(json),
        200,
        headers: {'content-type': 'application/json'},
      );

  test('normalizeVersion strips the tag prefix', () {
    expect(normalizeVersion('v1.2.0'), '1.2.0');
    expect(normalizeVersion(' V2.0.1 '), '2.0.1');
    expect(normalizeVersion('release-1.0'), isNull);
  });

  test('compareVersions orders dotted numbers, not strings', () {
    expect(compareVersions('1.0.10', '1.0.2'), 1);
    expect(compareVersions('1.0.0', '1.0'), 0);
    expect(compareVersions('v1.0.0', '1.0.1'), -1);
  });

  test('parseGitHubRelease picks the asset for the platform', () {
    final android = parseGitHubRelease(release(digest: 'sha256:$apkSha'),
        UpdateTarget.android);
    expect(android?.version, '1.2.0');
    expect(android?.url, 'https://example.test/MusicFlow-Android.apk');
    expect(android?.sha256, apkSha);
    expect(android?.size, apkBytes.length);
    expect(android?.notes, '修复若干问题\n第二行');

    // No exe asset in this release: Windows must not be offered the APK.
    expect(parseGitHubRelease(release(), UpdateTarget.windows), isNull);

    final windows = parseGitHubRelease(
        release(assets: [
          {
            'name': 'MusicFlow.exe',
            'browser_download_url': 'https://example.test/MusicFlow.exe',
            'size': 10,
          }
        ]),
        UpdateTarget.windows);
    expect(windows?.url, 'https://example.test/MusicFlow.exe');
    expect(windows?.sha256, isNull);
  });

  test('check downloads a newer release and offers it', () async {
    var downloads = 0;
    final client = MockClient((req) async {
      if (req.url.toString() == updateApiUrl) {
        return api(release(digest: 'sha256:$apkSha'));
      }
      downloads++;
      return http.Response.bytes(apkBytes, 200);
    });
    final svc = build(client, '1.0.0');
    await svc.check();

    expect(svc.status, UpdateStatus.ready);
    expect(svc.info?.version, '1.2.0');
    expect(svc.progress, 1);
    expect(svc.showPrompt, isTrue);
    expect(downloads, 1);
    expect(svc.readyPath!.endsWith('MusicFlow-1.2.0.apk'), isTrue);
    expect(File(svc.readyPath!).readAsBytesSync(), apkBytes);
    svc.dispose();
  });

  test('manual check reports up to date without downloading', () async {
    var downloads = 0;
    final client = MockClient((req) async {
      if (req.url.toString() == updateApiUrl) return api(release(tag: 'v1.0.0'));
      downloads++;
      return http.Response.bytes(apkBytes, 200);
    });
    final svc = build(client, '1.0.0');
    await svc.check(manual: true);
    expect(svc.status, UpdateStatus.upToDate);
    expect(svc.showPrompt, isFalse);
    expect(downloads, 0);
    svc.dispose();
  });

  test('a checksum mismatch fails instead of offering the file', () async {
    final client = MockClient((req) async {
      if (req.url.toString() == updateApiUrl) {
        return api(release(digest: 'sha256:${'0' * 64}'));
      }
      return http.Response.bytes(apkBytes, 200);
    });
    final svc = build(client, '1.0.0');
    await svc.check();
    expect(svc.status, UpdateStatus.failed);
    expect(svc.showPrompt, isFalse);
    expect(svc.readyPath, isNull);
    expect(dir.listSync(), isEmpty); // partial download cleaned up
    svc.dispose();
  });

  test('a cached download is offered even without the network file', () async {
    final cached = File('${dir.path}/MusicFlow-1.3.0.apk')
      ..writeAsBytesSync(apkBytes);
    var downloads = 0;
    final client = MockClient((req) async {
      if (req.url.toString() == updateApiUrl) {
        return api(release(tag: 'v1.3.0'));
      }
      downloads++;
      return http.Response.bytes(apkBytes, 200);
    });
    final svc = build(client, '1.0.0');
    await svc.check();
    expect(svc.status, UpdateStatus.ready);
    expect(svc.readyPath, cached.path);
    expect(downloads, 0);
    svc.dispose();
  });

  test('dismiss hides the prompt for that version and persists', () async {
    final client = MockClient((req) async {
      if (req.url.toString() == updateApiUrl) {
        return api(release());
      }
      return http.Response.bytes(apkBytes, 200);
    });
    final svc = build(client, '1.0.0');
    await svc.check();
    expect(svc.showPrompt, isTrue);
    await svc.dismiss();
    expect(svc.showPrompt, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('skippedUpdateVersion'), '1.2.0');

    // A fresh launch with the cached APK still hides that version.
    final again = build(client, '1.0.0');
    await again.start();
    expect(again.status, UpdateStatus.ready);
    expect(again.showPrompt, isFalse);
    again.dispose();
    svc.dispose();
  });

  test('a timed-out manual check explains itself', () async {
    final client = MockClient((req) async {
      throw TimeoutException('Future not completed');
    });
    final svc = build(client, '1.0.0');
    await svc.check(manual: true);
    expect(svc.status, UpdateStatus.failed);
    expect(svc.error, contains('超时'));
    expect(svc.error, isNot(contains('TimeoutException')));
    svc.dispose();
  });

  test('a transient connection drop is retried once', () async {
    var calls = 0;
    final client = MockClient((req) async {
      if (req.url.toString() == updateApiUrl) {
        calls++;
        if (calls == 1) throw SocketException('connection reset');
        return api(release(tag: 'v1.0.0'));
      }
      return http.Response('', 404);
    });
    final svc = build(client, '1.0.0');
    await svc.check(manual: true);
    expect(calls, 2);
    expect(svc.status, UpdateStatus.upToDate);
    expect(svc.error, isNull);
    svc.dispose();
  });

  test('a dropped TLS handshake shows a readable message', () async {
    final client = MockClient((req) async {
      throw HandshakeException('Connection terminated during handshake');
    });
    final svc = build(client, '1.0.0');
    await svc.check(manual: true);
    expect(svc.status, UpdateStatus.failed);
    expect(svc.error, '无法连接 GitHub，请检查网络后重试');
    svc.dispose();
  });

  test('a stalled download gives up instead of hanging forever', () async {
    final svc = UpdateService(
      client: _StallingClient(jsonEncode(release(tag: 'v1.2.0'))),
      currentVersion: '1.0.0',
      target: UpdateTarget.android,
      updatesDir: () async => dir,
      downloadStallTimeout: const Duration(milliseconds: 150),
    );
    await svc.check();
    expect(svc.status, UpdateStatus.failed);
    expect(svc.error, contains('下载超时'));
    expect(svc.readyPath, isNull);
    expect(dir.listSync(), isEmpty); // partial file cleaned up
    svc.dispose();
  });

  test('windows uses the exe asset', () async {
    final exeBytes = List<int>.generate(512, (i) => i % 97);
    final exeSha = sha256.convert(exeBytes).toString();
    final client = MockClient((req) async {
      if (req.url.toString() == updateApiUrl) {
        return api(release(
          assets: [
            {
              'name': 'MusicFlow.exe',
              'browser_download_url': 'https://example.test/MusicFlow.exe',
              'size': exeBytes.length,
              'digest': 'sha256:$exeSha',
            }
          ],
        ));
      }
      return http.Response.bytes(exeBytes, 200);
    });
    final svc = build(client, '1.0.0', target: UpdateTarget.windows);
    await svc.check();
    expect(svc.status, UpdateStatus.ready);
    expect(svc.readyPath!.endsWith('MusicFlow-1.2.0.exe'), isTrue);
    svc.dispose();
  });
}
