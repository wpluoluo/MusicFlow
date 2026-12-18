import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:musicflow_app/core/update_service.dart';
import 'package:musicflow_app/ui/widgets/update_banner.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('mobile banner offers the downloaded update and can be skipped',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync('mf_banner_test');
    addTearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    final bytes = [1, 2, 3];
    final client = MockClient((req) async {
      if (req.url.toString() == updateApiUrl) {
        return http.Response(
            jsonEncode({
              'tag_name': 'v2.0.0',
              'body': '新功能',
              'assets': [
                {
                  'name': 'MusicFlow-Android.apk',
                  'browser_download_url': 'https://example.test/a.apk',
                  'size': bytes.length,
                }
              ],
            }),
            200,
            headers: {'content-type': 'application/json'});
      }
      return http.Response.bytes(bytes, 200);
    });
    final svc = UpdateService(
      client: client,
      currentVersion: '1.0.0',
      target: UpdateTarget.android,
      updatesDir: () async => dir,
    );
    // Widget tests run in a fake-async zone; real file and HTTP work must go
    // through runAsync or it never completes.
    await tester.runAsync(() async {
      await svc.check();
    });
    expect(svc.status, UpdateStatus.ready);
    expect(svc.showPrompt, isTrue);
    await tester.pumpWidget(ChangeNotifierProvider<UpdateService>.value(
      value: svc,
      child: const MaterialApp(
        home: Scaffold(body: Center(child: MobileUpdateBanner())),
      ),
    ));
    await tester.pump();
    expect(find.text('新版本 v2.0.0 已下载'), findsOneWidget);
    expect(find.text('立即更新'), findsOneWidget);

    await tester.tap(find.byTooltip('放弃更新'));
    await tester.pump();
    expect(find.text('新版本 v2.0.0 已下载'), findsNothing);
    svc.dispose();
  });
}
