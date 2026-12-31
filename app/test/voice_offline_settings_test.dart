import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/core/settings_store.dart';
import 'package:musicflow_app/core/theme_store.dart';
import 'package:musicflow_app/core/voice_assistant_service.dart';
import 'package:musicflow_app/ui/screens/settings_screen.dart';

class _OfflineSettingsFakeEngine extends EngineClient {
  _OfflineSettingsFakeEngine() : super(port: 1);

  @override
  Future<Map<String, dynamic>> engineSettings() async =>
      {'downloadDir': '', 'libraryPath': ''};

  @override
  Future<Map<String, dynamic>> library() async =>
      {'playlists': const [], 'liked': const [], 'recent': const []};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('设置页显示端侧离线模型状态，下载在设置行内显示进度且不弹语音浮层', (tester) async {
    tester.view.physicalSize = const Size(420, 800);
    tester.view.devicePixelRatio = 1;
    SharedPreferences.setMockInitialValues({});

    const voiceChannel = MethodChannel('musicflow/voice');
    var downloadRequested = false;
    final voiceCalls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(voiceChannel, (call) async {
      voiceCalls.add(call.method);
      switch (call.method) {
        case 'getOfflineAsrStatus':
          return {
            'supported': true,
            'modelReady': false,
            'downloading': false,
            'progress': 0.0,
          };
        case 'downloadOfflineAsrModel':
          downloadRequested = true;
          return true;
        default:
          return true;
      }
    });

    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(voiceChannel, null);
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final engine = _OfflineSettingsFakeEngine();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<EngineClient>.value(value: engine),
          ChangeNotifierProvider(create: (_) => ThemeStore()),
          ChangeNotifierProvider(create: (_) => SettingsStore()),
          ChangeNotifierProvider(create: (_) => LibraryStore(engine)),
          ChangeNotifierProvider(create: (_) => PlayerController(engine)),
        ],
        child: const MaterialApp(
          home: SettingsScreen(initialSection: 'voice'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    final btnFinder = find.byKey(const Key('settings_download_offline_model'));
    await tester.scrollUntilVisible(
      btnFinder,
      300,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pump();
    expect(btnFinder, findsOneWidget);
    expect(find.textContaining('未下载（约 21 MB'), findsOneWidget);

    await tester.tap(btnFinder);
    await tester.pump();
    expect(downloadRequested, isTrue);
    expect(VoiceAssistantService.instance.offlineModelDownloading, isTrue);
    expect(VoiceAssistantService.instance.isOverlayShowing, isFalse);
    expect(find.textContaining('正在下载本地语音模型'), findsOneWidget);
    expect(find.text('取消'), findsWidgets);

    await VoiceAssistantService.instance.handleVoiceEvent({
      'type': 'offlineModelProgress',
      'progress': 0.5,
      'stage': 'download',
    });
    await tester.pump();
    expect(find.textContaining('50%'), findsOneWidget);

    await VoiceAssistantService.instance.handleVoiceEvent({
      'type': 'offlineModelReady',
      'modelReady': true,
    });
    await tester.pump();
    expect(VoiceAssistantService.instance.offlineModelReady, isTrue);
    expect(VoiceAssistantService.instance.offlineModelDownloading, isFalse);
    expect(find.textContaining('已就绪，无系统语音服务的机型自动使用'), findsOneWidget);
    expect(find.text('重新下载'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    VoiceAssistantService.instance.resetForTest();
    expect(voiceCalls, contains('getOfflineAsrStatus'));
  });
}
