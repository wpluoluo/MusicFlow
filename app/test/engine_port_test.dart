import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:musicflow_app/core/artwork_url.dart';
import 'package:musicflow_app/core/engine_client.dart';
import 'package:musicflow_app/core/engine_port.dart';

void main() {
  test('enginePort defaults to 7788 when MUSICFLOW_PORT is absent', () {
    // The launcher only sets the variable when it had to move off the default,
    // so an absent one must still mean 7788.
    expect(enginePort, 7788);
    expect(engineBase, 'http://127.0.0.1:7788');
  });

  test('EngineClient follows enginePort rather than a hard-coded number', () {
    expect(EngineClient().port, enginePort);
  });

  test('artworkUrl proxies through the chosen engine port', () {
    final url = artworkUrl('https://example.com/cover.jpg', source: 'netease');
    expect(url, contains(':$enginePort/cover'));
    expect(url, contains(Uri.encodeComponent('https://example.com/cover.jpg')));
  });

  test('artworkUrl leaves local URLs alone', () {
    // A URL already pointing at the engine must not be proxied a second time.
    const local = 'http://127.0.0.1:7788/cover?u=x';
    expect(artworkUrl(local), local);
    expect(artworkUrl(''), '');
  });

  test('MUSICFLOW_PORT is what the launcher passes down', () {
    // Documented contract: the launcher sets it for both the engine and the UI.
    // Parsing it is the only place the number is read on the Dart side.
    final env = Platform.environment['MUSICFLOW_PORT'];
    if (env != null) {
      expect(int.tryParse(env), enginePort);
    }
  });

  test('overrideEnginePort moves every client and can be reset', () {
    // Android has no launcher: when an old engine cannot be stopped the app
    // moves to a free port and records it here, so artwork and beats follow.
    try {
      overrideEnginePort(7811);
      expect(enginePort, 7811);
      expect(engineBase, 'http://127.0.0.1:7811');
      expect(EngineClient().port, 7811);
      expect(artworkUrl('https://example.com/a.jpg', source: 'netease'),
          contains(':7811/cover'));
    } finally {
      overrideEnginePort(null);
    }
    expect(enginePort, 7788);
    expect(EngineClient().port, 7788);
  });

  test('isCurrentEngineInfo rejects engines without identity fields', () {
    // Builds before the identity fields cannot say where they came from, so
    // they are treated as stale and replaced.
    const exe = '/data/app/abc/lib/arm64/libmusicflow_engine.so';
    expect(isCurrentEngineInfo(<String, dynamic>{'ok': true}, exe), isFalse);
    expect(isCurrentEngineInfo(<String, dynamic>{'app': 'other', 'exe': exe}, exe),
        isFalse);
  });

  test('isCurrentEngineInfo compares the exe path on Android', () {
    // A reinstall puts the library under a new /data/app/<hash> directory, so
    // an old engine still answering from the previous path must be replaced.
    final exe = '/data/app/abc/lib/arm64/libmusicflow_engine.so';
    const info = <String, dynamic>{'app': 'musicflow-engine', 'ok': true};
    expect(isCurrentEngineInfo({...info, 'exe': exe}, exe), isTrue);
    expect(
        isCurrentEngineInfo(
            {...info, 'exe': '/data/app/old/lib/arm64/libmusicflow_engine.so'},
            exe),
        isFalse);
    // Without a known executable path only the app name can be checked.
    expect(isCurrentEngineInfo(info, null), isTrue);
    expect(isCurrentEngineInfo(info, ''), isTrue);
  });
}
