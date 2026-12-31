import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/library_store.dart';
import 'package:musicflow_app/core/player_controller.dart';
import 'package:musicflow_app/core/settings_store.dart';
import 'package:musicflow_app/core/theme_store.dart';
import 'package:musicflow_app/ui/screens/settings_screen.dart';
import 'package:musicflow_app/ui/themes.dart';
import 'package:musicflow_app/ui/widgets/cloud_sync_bootstrap.dart';
import 'package:musicflow_app/ui/widgets/fnos_sync_section.dart';

class _SyncFakeEngine extends EngineClient {
  _SyncFakeEngine({this.loggedIn = false}) : super(port: 1);

  bool loggedIn;
  String username = '';
  String savedPass = '';
  String url = 'https://dav.limaoyuan-nas.fnos.net:443';
  String folder = 'MusicFlow';
  bool autoSync = true;
  int lastSyncAt = 0;
  String lastError = '';

  int runSyncCalls = 0;
  int loginCalls = 0;
  int logoutCalls = 0;
  int libraryCalls = 0;
  int saveConfigCalls = 0;
  Map<String, dynamic>? lastLoginArgs;
  Map<String, dynamic>? lastSaveArgs;

  Map<String, dynamic> _state() => {
        'ok': true,
        'loggedIn': loggedIn,
        'username': username,
        'hasPassword': savedPass.isNotEmpty,
        'url': url,
        'defaultUrl': 'https://dav.limaoyuan-nas.fnos.net:443',
        'folder': folder,
        'defaultFolder': 'MusicFlow',
        'autoSync': autoSync,
        'lastSyncAt': lastSyncAt,
        'lastStatus': lastError.isEmpty ? 'ok' : 'error',
        'lastError': lastError,
        'syncing': false,
      };

  @override
  Future<Map<String, dynamic>> engineSettings() async => {
        'downloadDir': '/tmp/downloads',
        'libraryPath': '/tmp/library.json',
      };

  @override
  Future<Map<String, dynamic>> library() async {
    libraryCalls++;
    return {
      'playlists': [],
      'liked': [],
      'recent': [],
    };
  }

  @override
  Future<Map<String, dynamic>> syncConfig() async => _state();

  @override
  Future<Map<String, dynamic>> loginSync({
    required String username,
    required String password,
  }) async {
    loginCalls++;
    lastLoginArgs = {'username': username, 'password': password};
    if (password != 'good-pass') {
      return {'ok': false, 'error': '账户或密码错误，请重试'};
    }
    loggedIn = true;
    this.username = username;
    savedPass = password;
    return _state();
  }

  @override
  Future<Map<String, dynamic>> saveSyncConfig({
    String? url,
    String? folder,
    String? username,
    String? password,
    bool? autoSync,
  }) async {
    saveConfigCalls++;
    lastSaveArgs = {
      if (url != null) 'url': url,
      if (folder != null) 'folder': folder,
      if (username != null) 'username': username,
      if (password != null && password.isNotEmpty) 'password': password,
      if (autoSync != null) 'autoSync': autoSync,
    };
    if (username != null) this.username = username;
    if (password != null && password.isNotEmpty) savedPass = password;
    if (url != null) this.url = url;
    if (folder != null) this.folder = folder;
    if (autoSync != null) this.autoSync = autoSync;
    return _state();
  }

  @override
  Future<Map<String, dynamic>> runSync() async {
    runSyncCalls++;
    lastSyncAt = 1766000000000;
    lastError = '';
    return {
      ..._state(),
      'ok': true,
      'message': '同步完成',
      'uploaded': true,
      'playlists': 1,
      'liked': 2,
    };
  }

  @override
  Future<Map<String, dynamic>> logoutSync() async {
    logoutCalls++;
    loggedIn = false;
    username = '';
    savedPass = '';
    lastError = '';
    return _state();
  }
}

Widget _wrap(EngineClient engine, Widget home) {
  return MultiProvider(
    providers: [
      Provider<EngineClient>.value(value: engine),
      ChangeNotifierProvider(create: (_) => ThemeStore()),
      ChangeNotifierProvider(create: (_) => SettingsStore()),
      ChangeNotifierProvider(create: (_) => LibraryStore(engine)),
      ChangeNotifierProvider(create: (_) => PlayerController(engine)),
    ],
    child: MaterialApp(
      theme: buildThemeFromPalette(paletteById('midnight')),
      home: home,
    ),
  );
}

Future<void> _pumpSteps(WidgetTester tester, [int steps = 12]) async {
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    CloudSyncSession.resetForTest();
  });

  testWidgets('首次进入设置自动弹出登录框，登录窗只有账户和密码两个输入框',
      (tester) async {
    final engine = _SyncFakeEngine(loggedIn: false);
    await tester.pumpWidget(_wrap(engine, const SettingsScreen()));
    await _pumpSteps(tester);

    expect(find.widgetWithText(ListTile, '云同步'), findsOneWidget);
    expect(find.text('云同步登录'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
    expect(find.byKey(const Key('sync_login_username')), findsOneWidget);
    expect(find.byKey(const Key('sync_login_password')), findsOneWidget);
    // Login dialog must never show a brand name or any server address text.
    expect(find.textContaining('飞牛'), findsNothing);
    expect(find.textContaining('fnos'), findsNothing);
    expect(find.textContaining('dav.'), findsNothing);
    expect(find.textContaining('服务器'), findsNothing);
    expect(find.textContaining('地址'), findsNothing);
    expect(find.textContaining('WebDAV'), findsNothing);

    // Cancel: dialog closes, card keeps a manual login entry, no re-popup loop.
    await tester.tap(find.byKey(const Key('sync_login_cancel')));
    await _pumpSteps(tester);
    expect(find.text('云同步登录'), findsNothing);
    expect(find.byKey(const Key('sync_login_entry')), findsOneWidget);

    await _pumpSteps(tester, 20);
    expect(find.text('云同步登录'), findsNothing);

    // Tapping 登录 opens it again manually.
    await tester.tap(find.byKey(const Key('sync_login_entry')));
    await _pumpSteps(tester);
    expect(find.text('云同步登录'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
  });

  testWidgets('登录失败弹窗内显示原因，登录成功立即同步并展示已登录状态',
      (tester) async {
    final engine = _SyncFakeEngine(loggedIn: false);
    await tester.pumpWidget(_wrap(engine, const SettingsScreen()));
    await _pumpSteps(tester);
    expect(find.text('云同步登录'), findsOneWidget);

    await tester.enterText(
        find.byKey(const Key('sync_login_username')), 'alice');
    await tester.enterText(
        find.byKey(const Key('sync_login_password')), 'bad-pass');
    await tester.tap(find.byKey(const Key('sync_login_submit')));
    await _pumpSteps(tester);

    expect(find.text('云同步登录'), findsOneWidget);
    expect(find.byKey(const Key('sync_login_error')), findsOneWidget);
    expect(find.textContaining('账户或密码错误'), findsOneWidget);
    expect(find.textContaining('飞牛'), findsNothing);
    expect(engine.loginCalls, 1);
    expect(engine.runSyncCalls, 0);
    // Login request carried only account and password (no URL field).
    expect(engine.lastLoginArgs!.keys.toSet(), {'username', 'password'});

    await tester.enterText(
        find.byKey(const Key('sync_login_password')), 'good-pass');
    await tester.tap(find.byKey(const Key('sync_login_submit')));
    await _pumpSteps(tester, 20);

    expect(find.text('云同步登录'), findsNothing);
    expect(find.textContaining('云同步 · alice'), findsOneWidget);
    expect(engine.loginCalls, 2);
    expect(engine.runSyncCalls, 1);
    expect(engine.libraryCalls, greaterThan(0));
    expect(engine.savedPass, 'good-pass');
  });

  testWidgets('已登录自动同步且无手动按钮、开关自动同步、编辑与退出登录流程正确',
      (tester) async {
    final engine = _SyncFakeEngine(loggedIn: true)
      ..username = 'alice'
      ..savedPass = 'stored-secret'
      ..lastSyncAt = 1766000000000;
    await tester.pumpWidget(_wrap(engine, const SettingsScreen()));
    await _pumpSteps(tester, 20);

    // Already logged in: no login popup, one entry auto-sync ran.
    expect(find.text('云同步登录'), findsNothing);
    expect(find.textContaining('云同步 · alice'), findsOneWidget);
    expect(engine.runSyncCalls, 1);

    expect(find.byKey(const Key('sync_now_button')), findsNothing);
    expect(find.text('立即同步'), findsNothing);
    expect(find.text('打开、退出与每 3 分钟自动同步'), findsOneWidget);
    expect(find.text('自动同步已开启'), findsOneWidget);
    await _pumpSteps(tester, 16);
    expect(engine.runSyncCalls, 1);

    // Auto-sync switch persists via saveSyncConfig.
    await tester.tap(find.byKey(const Key('sync_auto_switch')));
    await _pumpSteps(tester);
    expect(engine.autoSync, isFalse);

    // Edit without touching password keeps stored password.
    await tester.tap(find.byKey(const Key('sync_edit_entry')));
    await _pumpSteps(tester);
    expect(find.text('编辑同步设置'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));

    // Changing account without password is rejected inline.
    await tester.enterText(
        find.byKey(const Key('sync_edit_username')), 'bob');
    await tester.tap(find.byKey(const Key('sync_edit_save')));
    await _pumpSteps(tester);
    expect(find.text('更换账户后请同时输入新密码'), findsOneWidget);
    expect(engine.saveConfigCalls, 1); // only the autoSync toggle so far

    // Restore username, expand advanced to verify URL is editable here.
    await tester.enterText(
        find.byKey(const Key('sync_edit_username')), 'alice');
    await tester.tap(find.text('服务器与同步目录（高级）'));
    await _pumpSteps(tester);
    expect(find.byKey(const Key('sync_edit_url')), findsOneWidget);
    expect(
        tester
            .widget<TextField>(find.byKey(const Key('sync_edit_url')))
            .controller!
            .text,
        'https://dav.limaoyuan-nas.fnos.net:443');

    await tester.tap(find.byKey(const Key('sync_edit_save')));
    await _pumpSteps(tester, 16);
    expect(find.text('编辑同步设置'), findsNothing);
    expect(engine.saveConfigCalls, 2);
    expect(engine.lastSaveArgs!.containsKey('password'), isFalse);
    expect(engine.savedPass, 'stored-secret');

    // Logout asks for confirmation then clears credentials without auto-popup.
    await tester.tap(find.byKey(const Key('sync_logout_button')));
    await _pumpSteps(tester);
    expect(find.text('退出云同步？'), findsOneWidget);
    await tester.tap(find.byKey(const Key('sync_logout_confirm')));
    await _pumpSteps(tester, 16);
    expect(engine.logoutCalls, 1);
    expect(engine.savedPass, isEmpty);
    expect(find.byKey(const Key('sync_login_entry')), findsOneWidget);
    expect(find.text('云同步登录'), findsNothing);
  });

  testWidgets('窄屏 360x640 下登录弹窗与已登录卡片无布局溢出', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final loggedOut = _SyncFakeEngine(loggedIn: false);
    await tester.pumpWidget(_wrap(loggedOut, const SettingsScreen()));
    await _pumpSteps(tester);
    expect(tester.takeException(), isNull);

    final loggedIn = _SyncFakeEngine(loggedIn: true)
      ..username = 'alice'
      ..savedPass = 'x'
      ..lastError = '尚未放行远程 WebDAV，请检查设置中的开关与重连状态';
    await tester.pumpWidget(_wrap(loggedIn, const SettingsScreen()));
    await _pumpSteps(tester, 20);
    expect(find.byType(FnosSyncSection), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('App 首次启动未登录即弹登录框（无需进设置），登录后立即同步且进设置不重复弹',
      (tester) async {
    final engine = _SyncFakeEngine(loggedIn: false);
    await tester.pumpWidget(_wrap(
      engine,
      const CloudSyncBootstrap(
        initialDelay: Duration.zero,
        child: Scaffold(body: Text('首页内容')),
      ),
    ));
    await _pumpSteps(tester, 20);

    expect(find.text('首页内容'), findsOneWidget);
    expect(find.text('云同步登录'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
    expect(find.textContaining('飞牛'), findsNothing);
    expect(find.textContaining('fnos'), findsNothing);
    expect(find.textContaining('dav.'), findsNothing);
    expect(find.textContaining('服务器'), findsNothing);
    expect(find.textContaining('地址'), findsNothing);
    expect(find.textContaining('WebDAV'), findsNothing);
    expect(CloudSyncSession.loginPromptedThisLaunch, isTrue);

    await tester.enterText(
        find.byKey(const Key('sync_login_username')), 'yinyue');
    await tester.enterText(
        find.byKey(const Key('sync_login_password')), 'good-pass');
    await tester.tap(find.byKey(const Key('sync_login_submit')));
    await _pumpSteps(tester, 25);

    expect(find.text('云同步登录'), findsNothing);
    expect(engine.loginCalls, 1);
    expect(engine.runSyncCalls, 1, reason: 'login at launch must sync immediately');
    expect(engine.libraryCalls, greaterThan(0));

    // Opening Settings later in the same launch must not stack another login
    // dialog or run a second startup sync.
    await tester.pumpWidget(_wrap(engine, const SettingsScreen()));
    await _pumpSteps(tester, 20);
    expect(find.text('云同步登录'), findsNothing);
    expect(engine.runSyncCalls, 1);
  });

  testWidgets('App 启动取消登录后本次不再反复弹，也不触发同步', (tester) async {
    final cancelled = _SyncFakeEngine(loggedIn: false);
    await tester.pumpWidget(_wrap(
      cancelled,
      const CloudSyncBootstrap(
        initialDelay: Duration.zero,
        child: Scaffold(body: Text('首页内容')),
      ),
    ));
    await _pumpSteps(tester, 20);
    expect(find.text('云同步登录'), findsOneWidget);
    await tester.tap(find.byKey(const Key('sync_login_cancel')));
    await _pumpSteps(tester, 20);
    expect(find.text('云同步登录'), findsNothing);
    expect(cancelled.runSyncCalls, 0);
    await _pumpSteps(tester, 20);
    expect(find.text('云同步登录'), findsNothing);
  });

  testWidgets('已登录启动云同步：后台静默同步一次并刷新曲库，不弹登录框', (tester) async {
    final loggedIn = _SyncFakeEngine(loggedIn: true)
      ..username = 'yinyue'
      ..savedPass = 'saved';
    await tester.pumpWidget(_wrap(
      loggedIn,
      const CloudSyncBootstrap(
        initialDelay: Duration.zero,
        child: Scaffold(body: Text('首页内容')),
      ),
    ));
    await _pumpSteps(tester, 20);
    expect(find.text('云同步登录'), findsNothing);
    expect(loggedIn.runSyncCalls, 1);
    expect(loggedIn.libraryCalls, greaterThan(0));
  });
}
