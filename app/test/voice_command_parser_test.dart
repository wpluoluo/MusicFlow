import 'package:flutter_test/flutter_test.dart';
import 'package:musicflow_app/core/models.dart';
import 'package:musicflow_app/core/play_mode.dart';
import 'package:musicflow_app/core/voice_command_parser.dart';

Song _s(String id, String name, String artist, [String album = '专辑']) => Song(
      id: id,
      name: name,
      artist: artist,
      album: album,
      duration: 200,
      source: 'netease',
      cover: '',
      bitrate: 0,
      isVip: false,
    );

void main() {
  group('唤醒词剥离与基础清洗', () {
    test('剥唤醒词直达指令与纯唤醒词', () {
      expect(extractAfterWakeWord('小乐小乐播放晴天', '小乐小乐'), '播放晴天');
      expect(extractAfterWakeWord('小乐，小乐，播放晴天！', '小乐小乐'), '播放晴天');
      expect(extractAfterWakeWord('小乐小乐', '小乐小乐'), '');
      expect(extractAfterWakeWord('你好小乐小乐下一首', '小乐小乐'), '下一首');
      expect(extractAfterWakeWord('今天天气不错', '小乐小乐'), isNull);
    });

    test('剥前缀播放晴天与同一句带唤醒词直接解析', () {
      final c1 = parseVoiceCommand('播放晴天', allowBareQuery: false);
      expect(c1.type, VoiceCommandType.playQuery);
      expect(c1.query, '晴天');

      final c2 = parseVoiceCommand('小乐小乐播放晴天', stripWakePrefix: true);
      expect(c2.type, VoiceCommandType.playQuery);
      expect(c2.query, '晴天');

      final c3 = parseVoiceCommand('来一首周杰伦的晴天吧');
      expect(c3.type, VoiceCommandType.playQuery);
      expect(c3.query, '晴天');
      expect(c3.artist, '周杰伦');

      final c4 = parseVoiceCommand('我想听稻香');
      expect(c4.type, VoiceCommandType.playQuery);
      expect(c4.query, '稻香');

      final c5 = parseVoiceCommand('帮我播放一首夜曲');
      expect(c5.type, VoiceCommandType.playQuery);
      expect(c5.query, '夜曲');
    });
  });

  group('控制与本地可执行口令', () {
    test('下一首/上一首/暂停/继续', () {
      expect(parseVoiceCommand('下一首').type, VoiceCommandType.next);
      expect(parseVoiceCommand('换一首').type, VoiceCommandType.next);
      expect(parseVoiceCommand('上一首').type, VoiceCommandType.previous);
      expect(parseVoiceCommand('暂停').type, VoiceCommandType.pause);
      expect(parseVoiceCommand('先停一下').type, VoiceCommandType.pause);
      expect(parseVoiceCommand('继续播放').type, VoiceCommandType.resume);
      expect(parseVoiceCommand('继续').type, VoiceCommandType.resume);
    });

    test('四种循环模式', () {
      expect(parseVoiceCommand('单曲循环').mode, PlayMode.singleLoop);
      expect(parseVoiceCommand('列表循环').mode, PlayMode.listLoop);
      expect(parseVoiceCommand('随机播放').mode, PlayMode.shuffle);
      expect(parseVoiceCommand('随机').mode, PlayMode.shuffle);
      expect(parseVoiceCommand('顺序播放').mode, PlayMode.sequential);
    });

    test('音量大小/静音/最大/百分比/中文数字', () {
      expect(parseVoiceCommand('静音').type, VoiceCommandType.mute);
      expect(parseVoiceCommand('取消静音').type, VoiceCommandType.unmute);
      expect(parseVoiceCommand('音量最大').volumeLevel, 1.0);
      expect(parseVoiceCommand('调到最大').volumeLevel, 1.0);
      expect(parseVoiceCommand('音量大一点').volumeDelta, closeTo(0.15, 0.001));
      expect(parseVoiceCommand('音量调小').volumeDelta, closeTo(-0.15, 0.001));
      expect(parseVoiceCommand('音量调到百分之六十').volumeLevel, closeTo(0.6, 0.001));
      expect(parseVoiceCommand('调到50%').volumeLevel, closeTo(0.5, 0.001));
      expect(parseVoiceCommand('音量调到六十').volumeLevel, closeTo(0.6, 0.001));
      expect(parseChineseNumber('十五'), 15);
      expect(parseChineseNumber('八十'), 80);
      expect(parseChineseNumber('一百'), 100);
    });

    test('喜欢/取消喜欢/加到歌单（模糊匹配）/新建歌单加当前', () {
      expect(parseVoiceCommand('喜欢这首').type, VoiceCommandType.like);
      expect(parseVoiceCommand('收藏这首歌').type, VoiceCommandType.like);
      expect(parseVoiceCommand('取消喜欢').type, VoiceCommandType.unlike);

      final names = ['通勤路上', '摇滚之夜', '睡前轻音乐'];
      final c1 = parseVoiceCommand('把这首歌加到通勤歌单里', playlistNames: names);
      expect(c1.type, VoiceCommandType.addToPlaylist);
      expect(c1.query, '通勤');
      expect(bestFuzzyPlaylistMatch(c1.query, names), '通勤路上');

      final c2 = parseVoiceCommand('加到摇滚歌单', playlistNames: names);
      expect(c2.type, VoiceCommandType.addToPlaylist);
      expect(c2.query, '摇滚');
      expect(bestFuzzyPlaylistMatch('摇滚', names), '摇滚之夜');

      final c3 = parseVoiceCommand('加到歌单');
      expect(c3.type, VoiceCommandType.addToPlaylist);
      expect(c3.query, isEmpty);

      final c4 = parseVoiceCommand('新建歌单并加这首歌');
      expect(c4.type, VoiceCommandType.createPlaylistAndAdd);
      expect(c4.query, isEmpty);

      final c5 = parseVoiceCommand('新建歌单叫夜间高速');
      expect(c5.type, VoiceCommandType.createPlaylistAndAdd);
      expect(c5.query, '夜间高速');
    });

    test('播放我喜欢/最近/本地/指定歌单，退出车载/关闭语音助手/返回', () {
      expect(parseVoiceCommand('播放我喜欢的').type, VoiceCommandType.playLiked);
      expect(parseVoiceCommand('播放最近播放').type, VoiceCommandType.playRecent);
      expect(parseVoiceCommand('播放本地音乐').type, VoiceCommandType.playLocal);

      final c = parseVoiceCommand('播放通勤路上歌单', playlistNames: ['通勤路上']);
      expect(c.type, VoiceCommandType.playPlaylist);
      expect(c.query, '通勤路上');

      expect(parseVoiceCommand('退出车载').type, VoiceCommandType.exitCar);
      expect(parseVoiceCommand('关闭语音助手').type, VoiceCommandType.closeAssistant);
      expect(parseVoiceCommand('返回').type, VoiceCommandType.goBack);
    });

    test('听不懂绝不瞎执行；跟随窗口允许裸歌名', () {
      expect(parseVoiceCommand('今天外面天气怎么样啊', allowBareQuery: false).type,
          VoiceCommandType.unknown);
      expect(parseVoiceCommand('随便说点没用的废话', allowBareQuery: false).type,
          VoiceCommandType.unknown);
      expect(parseVoiceCommand('嗯啊', allowBareQuery: true).type,
          VoiceCommandType.unknown);
      expect(parseVoiceCommand('晴天', allowBareQuery: true).type,
          VoiceCommandType.playQuery);
      expect(parseVoiceCommand('晴天', allowBareQuery: false).type,
          VoiceCommandType.unknown);
    });
  });

  group('覆盖率打分、歌手消歧与同音编辑距离兜底', () {
    final catalog = [
      _s('1', '晴天', '周杰伦', '叶惠美'),
      _s('2', '晴天(现场版)', '其他歌手', '翻唱合集'),
      _s('3', '晴天娃娃', '某组合'),
      _s('4', '七里香', '周杰伦', '七里香'),
      _s('5', '告白气球', '周杰伦', '周杰伦的床边故事'),
      _s('6', '江南', '林俊杰', '第二天堂'),
    ];

    test('精确歌名优先，不受多余后缀干扰', () {
      final best = pickBestSongForVoice(catalog, '晴天');
      expect(best, isNotNull);
      expect(best!.id, '1');
    });

    test('歌手名消歧：林俊杰的江南不会选成别的歌', () {
      final best = pickBestSongForVoice(catalog, '江南', artist: '林俊杰');
      expect(best, isNotNull);
      expect(best!.id, '6');
    });

    test('同音错字用歌手名+编辑距离二次兜底：周杰伦的清天选中晴天', () {
      final homophoneOnly = pickBestSongForVoice(catalog, '清天');
      expect(homophoneOnly, isNull, reason: '无歌手上下文时 0.5 相似度不足不瞎播');

      final withArtist =
          pickBestSongForVoice(catalog, '清天', artist: '周杰伦');
      expect(withArtist, isNotNull);
      expect(withArtist!.name, '晴天');

      final partialTypo =
          pickBestSongForVoice(catalog, '告白汽球', artist: '周杰伦');
      expect(partialTypo, isNotNull);
      expect(partialTypo!.id, '5');
    });

    test('歌手不匹配直接排除，返回 null 由上层友好回复', () {
      final none = pickBestSongForVoice(catalog, '七里香', artist: '刘德华');
      expect(none, isNull);
      final empty = pickBestSongForVoice(catalog, '完全不存在的外语长句子xyzabc');
      expect(empty, isNull);
    });

    test('字符串基础工具：覆盖率、编辑距离、中文数字边界', () {
      expect(charCoverageScore('晴天', '晴天'), 1.0);
      expect(normalizedEditSimilarity('告白汽球', '告白气球'), closeTo(0.75, 0.001));
      expect(bestFuzzyPlaylistMatch('不存在歌单xyz', ['通勤', '摇滚']), isNull);
    });
  });
}
