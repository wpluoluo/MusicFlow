import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:musicflow_app/core/backup_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('musicflow/native');
  final calls = <MethodCall>[];

  void mock(Future<Object?> Function(MethodCall call) handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) {
      calls.add(call);
      return handler(call);
    });
  }

  setUp(calls.clear);
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('backupFileName matches the engine naming', () {
    expect(backupFileName(DateTime(2025, 3, 7, 9, 5, 1)),
        'musicflow-backup-20250307-090501.json');
  });

  test('save writes to the public folder and returns the shown path', () async {
    mock((call) async => 'Download/MusicFlow/${call.arguments['name']}');
    final store = BackupStore(mobile: true);
    final path = await store.save('musicflow-backup-x.json', '{"a":1}');
    expect(path, 'Download/MusicFlow/musicflow-backup-x.json');
    expect(calls.single.method, 'saveBackupFile');
    expect(calls.single.arguments,
        {'name': 'musicflow-backup-x.json', 'content': '{"a":1}'});
  });

  test('save falls back when the platform refuses the write', () async {
    // Callers then use the engine's private folder instead of failing.
    mock((call) async => null);
    expect(await BackupStore(mobile: true).save('a.json', '{}'), isNull);
  });

  test('list marks public backups and ignores malformed entries', () async {
    mock((call) async => [
          {'uri': 'content://1', 'name': 'musicflow-backup-1.json', 'bytes': 10, 'at': 1},
          'junk',
        ]);
    final list = await BackupStore(mobile: true).list();
    expect(list, hasLength(1));
    expect(list.single['uri'], 'content://1');
    expect(list.single['source'], 'public');
  });

  test('read and pick return the file text, null on failure', () async {
    mock((call) async =>
        call.method == 'readBackupFile' ? '{"library":{}}' : '{"picked":true}');
    final store = BackupStore(mobile: true);
    expect(await store.read('content://1'), '{"library":{}}');
    expect(calls.last.arguments, {'uri': 'content://1'});
    expect(await store.pick(), '{"picked":true}');

    mock((call) async => throw PlatformException(code: 'read_failed'));
    expect(await store.read('content://1'), isNull);
    expect(await store.pick(), isNull);
    expect(await store.list(), isEmpty);
  });

  test('desktop uses the engine folder and never calls the channel', () async {
    mock((call) async => fail('channel must not be used on desktop'));
    final store = BackupStore(mobile: false);
    expect(store.supported, isFalse);
    expect(await store.save('a.json', '{}'), isNull);
    expect(await store.list(), isEmpty);
    expect(await store.read('x'), isNull);
    expect(await store.pick(), isNull);
    expect(calls, isEmpty);
  });
}
