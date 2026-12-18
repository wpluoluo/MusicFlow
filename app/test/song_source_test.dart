import 'package:flutter_test/flutter_test.dart';

import 'package:musicflow_app/core/models.dart';

Song _song(String source) => Song(
      id: '1',
      name: '歌',
      artist: '人',
      album: '',
      duration: 100,
      source: source,
      cover: '',
      bitrate: 0,
      isVip: false,
    );

void main() {
  test('primarySource returns the first credited platform', () {
    expect(_song('netease,qq').primarySource, 'netease');
    expect(_song(' qq , kugou ').primarySource, 'qq');
    expect(_song('kugou').primarySource, 'kugou');
  });

  test('primarySource is empty instead of throwing for a sourceless row', () {
    // Rows restored from an old library or an edited backup can carry no
    // source; `sources.first` threw a StateError and blanked the screen.
    expect(_song('').sources, isEmpty);
    expect(_song('').primarySource, '');
  });
}
