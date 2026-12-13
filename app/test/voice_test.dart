import 'package:flutter_test/flutter_test.dart';
import 'package:dafeiyu_console/api/types.dart';

void main() {
  test('语音配置：参考音频与模型都能解析出来', () {
    final info = VoiceInfo.fromJson(<String, dynamic>{
      'engine': 'local',
      'ref': r'C:\index-tts\work\ref_mp4.wav',
      'edgeVoice': 'zh-CN-XiaoyiNeural',
      'localModel': 'qwen0.6bemo4-merge',
      'tts': <String, dynamic>{'up': true, 'modelLoaded': true},
      'asrUp': true,
      'refs': <dynamic>[
        <String, dynamic>{
          'path': r'C:\index-tts\work\ref_mp4.wav',
          'name': 'ref_mp4.wav',
          'dir': 'work',
          'size': 1542346,
          'seconds': 47.8,
        },
        <String, dynamic>{'name': 'broken.wav'},
      ],
      'models': <dynamic>[
        <String, dynamic>{'id': 'qwen0.6bemo4-merge', 'size': 1208014946},
      ],
      'edgeVoices': <dynamic>[
        <String, dynamic>{'id': 'zh-CN-XiaoyiNeural', 'label': '晓伊 · 女声 · 甜'},
      ],
    });

    expect(info.isLocal, isTrue);
    expect(info.ttsUp, isTrue);
    expect(info.modelLoaded, isTrue);
    expect(info.refs, hasLength(2));
    expect(info.refs.first.secondsLabel, '47.8 秒');
    expect(info.refs.first.sizeLabel, '1.5 MB');
    expect(info.refs.last.secondsLabel, '时长未知');
    expect(info.models.single.sizeLabel, '1.13 GB');
    expect(info.edgeVoices.single.label, contains('晓伊'));
  });

  test('语音配置：edge 引擎与空字段不炸', () {
    final info = VoiceInfo.fromJson(<String, dynamic>{
      'engine': 'edge',
      'edgeVoice': 'zh-CN-YunxiNeural',
      'tts': <String, dynamic>{'up': false},
    });
    expect(info.isLocal, isFalse);
    expect(info.ttsUp, isFalse);
    expect(info.models, isEmpty);
    expect(info.refs, isEmpty);
    expect(info.edgeVoices, isEmpty);
  });
}
