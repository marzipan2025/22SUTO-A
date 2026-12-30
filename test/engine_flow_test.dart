/// 만들기와 재생이 서로를 막지 않는지.
///
/// just_audio 의 `play()` 는 재생이 **끝나거나 멈출 때** 비로소 돌아온다.
/// 그것을 모르고 기다리면 읽는 내내 만드는 쪽이 멎거나, 자리를 옮겨도 앞
/// 소리가 끝날 때까지 꿈쩍하지 않는다. 가짜 재생기도 똑같이 굴게 했다.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:suto_a/helper.dart';
import 'package:suto_a/narration_engine.dart';

/// 문장 하나를 소리 내는 데 걸리는 시간
const clip = Duration(milliseconds: 400);

class FakePlatform extends JustAudioPlatform {
  FakePlayer? last;
  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async =>
      last = FakePlayer(request.id, last?.heard ?? []);
  @override
  Future<DisposePlayerResponse> disposePlayer(
      DisposePlayerRequest request) async {
    last?.halt();
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
          DisposeAllPlayersRequest request) async =>
      DisposeAllPlayersResponse();
}

class FakePlayer extends AudioPlayerPlatform {
  FakePlayer(super.id, this.heard);

  /// 귀에 닿은 파일과 그때
  final List<(String, DateTime)> heard;
  final _events = StreamController<PlaybackEventMessage>.broadcast();
  final _list = <String>[];
  int _at = 0;
  bool _playing = false;
  bool _ended = false;
  Timer? _timer;
  Completer<PlayResponse>? _play;

  void _emit() => _events.add(PlaybackEventMessage(
        processingState: _list.isEmpty
            ? ProcessingStateMessage.idle
            : _ended
                ? ProcessingStateMessage.completed
                : ProcessingStateMessage.ready,
        updateTime: DateTime.now(),
        updatePosition: Duration.zero,
        bufferedPosition: Duration.zero,
        duration: clip,
        icyMetadata: null,
        currentIndex: _at,
        androidAudioSessionId: null,
      ));

  void _run() {
    _timer?.cancel();
    if (!_playing || _ended || _at >= _list.length) return;
    heard.add((_list[_at].split('/').last, DateTime.now()));
    _timer = Timer(clip, () {
      if (_at + 1 < _list.length) {
        _at++;
        _emit();
        _run();
      } else {
        _ended = true;
        _emit();
        _finishPlay();
      }
    });
  }

  void _finishPlay() {
    final p = _play;
    _play = null;
    if (p != null && !p.isCompleted) p.complete(PlayResponse());
  }

  void halt() {
    _timer?.cancel();
    _playing = false;
    _finishPlay();
  }

  Iterable<String> _uris(AudioSourceMessage m) => switch (m) {
        ConcatenatingAudioSourceMessage() => m.children.expand(_uris),
        UriAudioSourceMessage() => [m.uri],
        _ => const [],
      };

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    _list
      ..clear()
      ..addAll(_uris(request.audioSourceMessage));
    _at = request.initialIndex ?? 0;
    _ended = false;
    _emit();
    _run();
    return LoadResponse(duration: clip);
  }

  @override
  Future<PlayResponse> play(PlayRequest request) async {
    if (_playing) return PlayResponse();
    _playing = true;
    if (_ended) return PlayResponse();
    final c = _play = Completer<PlayResponse>();
    _run();
    return c.future;
  }

  @override
  Future<PauseResponse> pause(PauseRequest request) async {
    halt();
    return PauseResponse();
  }

  @override
  Future<SeekResponse> seek(SeekRequest request) async {
    _at = request.index ?? _at;
    _ended = false;
    _emit();
    _run();
    return SeekResponse();
  }

  @override
  Future<ConcatenatingInsertAllResponse> concatenatingInsertAll(
      ConcatenatingInsertAllRequest request) async {
    _list.insertAll(request.index, request.children.expand(_uris));
    return ConcatenatingInsertAllResponse();
  }

  @override
  Future<ConcatenatingRemoveRangeResponse> concatenatingRemoveRange(
      ConcatenatingRemoveRangeRequest request) async {
    _list.removeRange(request.startIndex, request.endIndex);
    return ConcatenatingRemoveRangeResponse();
  }

  @override
  Future<DisposeResponse> dispose(DisposeRequest request) async {
    halt();
    return DisposeResponse();
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest r) async =>
      SetVolumeResponse();
  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest r) async =>
      SetSpeedResponse();
  @override
  Future<SetPitchResponse> setPitch(SetPitchRequest r) async =>
      SetPitchResponse();
  @override
  Future<SetSkipSilenceResponse> setSkipSilence(
          SetSkipSilenceRequest r) async =>
      SetSkipSilenceResponse();
  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest r) async =>
      SetLoopModeResponse();
  @override
  Future<SetShuffleModeResponse> setShuffleMode(
          SetShuffleModeRequest r) async =>
      SetShuffleModeResponse();
  @override
  Future<SetShuffleOrderResponse> setShuffleOrder(
          SetShuffleOrderRequest r) async =>
      SetShuffleOrderResponse();
  @override
  Future<SetAndroidAudioAttributesResponse> setAndroidAudioAttributes(
          SetAndroidAudioAttributesRequest r) async =>
      SetAndroidAudioAttributesResponse();
}

/// 소리보다 네 배 빨리 만드는 가짜 합성기
class FakeTts implements TextToSpeech {
  static const cost = Duration(milliseconds: 100);
  final made = <(String, DateTime)>[];
  final failing = <String>{};

  @override
  int get sampleRate => 100;

  @override
  Future<({Float32List wav, double duration})> call(
      String text, String lang, Style style, int totalStep,
      {double speed = 1.05,
      double silenceDuration = 0.3,
      bool Function()? cancelled}) async {
    for (var step = 0; step < 5; step++) {
      if (cancelled?.call() ?? false) throw const SynthCancelled();
      await Future<void>.delayed(cost ~/ 5);
    }
    if (failing.any(text.contains)) throw StateError('못 만드는 문장');
    made.add((text, DateTime.now()));
    return (wav: Float32List(10), duration: 0.1);
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class FakeStyle implements Style {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

String sentence(int i) =>
    '이것은 재생과 합성이 맞물리는 순서를 확인하려고 적어 둔 문장이고 번호는 $i 번입니다.';
String textOf(int n) => [for (var i = 1; i <= n; i++) sentence(i)].join('\n');

int numberOf(String file) => int.parse(file.substring(1, 5)) + 1;

Future<void> until(bool Function() ok,
    {Duration limit = const Duration(seconds: 6)}) async {
  final end = DateTime.now().add(limit);
  while (!ok()) {
    if (DateTime.now().isAfter(end)) fail('기다리던 일이 일어나지 않았다');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late FakePlatform platform;
  late NarrationEngine engine;
  late FakeTts tts;

  setUp(() {
    root = Directory.systemTemp.createTempSync('suto_test');
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => root.path);
    for (final c in ['com.ryanheise.audio_session', 'com.ryanheise.android_audio_manager']) {
      m.setMockMethodCallHandler(MethodChannel(c), (_) async => null);
    }
    JustAudioPlatform.instance = platform = FakePlatform();
    engine = NarrationEngine();
    tts = FakeTts();
    engine.attachForTest(tts, FakeStyle());
  });

  tearDown(() async {
    await engine.park();
    engine.dispose();
    // 쓰던 파일은 딴 일꾼이 마저 쓴다. 그 사이에 지우면 서로 부딪힌다.
    await Future<void>.delayed(const Duration(milliseconds: 100));
    root.deleteSync(recursive: true);
  });

  List<(String, DateTime)> heard() => platform.last?.heard ?? [];

  test('첫 문장을 읽는 동안에도 다음 문장을 만든다', () async {
    await engine.start(textOf(6), sourceId: 'a');
    await until(() => heard().length >= 3);
    final h = heard();
    for (var i = 1; i < 3; i++) {
      final gap = h[i].$2.difference(h[i - 1].$2) - clip;
      expect(gap.inMilliseconds, lessThan(60),
          reason: '문장 $i 와 ${i + 1} 사이가 벌어졌다');
    }
  });

  test('다 만들어 둔 글은 곧바로 소리가 난다', () async {
    await engine.start(textOf(3), sourceId: 'a');
    await until(() => tts.made.length == 3);
    await engine.park();
    heard().clear();

    await engine.start(textOf(3), sourceId: 'a');
    await until(() => heard().isNotEmpty, limit: const Duration(seconds: 1));
    expect(tts.made.length, 3);
  });

  test('앞이 만들어져 있으면 뒤를 만들기 전에 소리부터 난다', () async {
    await engine.start(textOf(6), sourceId: 'a');
    await until(() => tts.made.length == 3);
    await engine.park();
    heard().clear();
    final before = tts.made.length;

    await engine.start(textOf(6), sourceId: 'a');
    await until(() => heard().isNotEmpty);
    expect(tts.made.length, before);
  });

  test('읽는 도중에 자리를 옮기면 앞 소리가 곧바로 멎는다', () async {
    await engine.start(textOf(8), sourceId: 'a');
    await until(() => tts.made.length == 8);
    unawaited(engine.seekToUnit(3));
    await until(() => heard().any((h) => numberOf(h.$1) == 4));
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final t = DateTime.now();
    unawaited(engine.seekToUnit(6));
    await until(() => heard().any((h) => numberOf(h.$1) == 7));
    expect(DateTime.now().difference(t).inMilliseconds, lessThan(200));
  });

  test('옮긴 뒤 곧바로 멈추면 바로 멈춘다', () async {
    await engine.start(textOf(4), sourceId: 'a');
    await until(() => tts.made.length == 4);
    unawaited(engine.seekToUnit(1));
    await until(() => heard().any((h) => numberOf(h.$1) == 2));

    final t = DateTime.now();
    await engine.park();
    expect(DateTime.now().difference(t).inMilliseconds, lessThan(150));
  });

  test('마지막 문장을 못 만들어도 끝은 난다', () async {
    tts.failing.add('번호는 3 번');
    await engine.start(textOf(3), sourceId: 'a');
    await until(() => !engine.isRunning, limit: const Duration(seconds: 3));
  });

  test('끝까지 읽은 뒤에 다시 만들라고 일러도 만든다', () async {
    await engine.start(textOf(2), sourceId: 'a');
    await until(() => !engine.isRunning);
    final before = tts.made.length;
    await engine.remake(0, voice: 'F1', speed: 1.0, steps: 6);
    await until(() => tts.made.length == before + 1,
        limit: const Duration(seconds: 1));
    await until(() => engine.items[0].voice == 'F1');
  });

  test('만드는 중인 문장을 다시 만들라고 이르면 옛 설정의 파일이 남지 않는다', () async {
    await engine.start(textOf(3), sourceId: 'a');
    await until(() => engine.synthesizingIndex == 1);
    await engine.remake(1, voice: 'F2', speed: 1.0, steps: 6);
    await until(() => engine.items[1].voice == 'F2');
    final files = Directory('${root.path}/voice/a')
        .listSync()
        .map((f) => f.path.split('/').last)
        .where((n) => n.startsWith('s0001_'))
        .toList();
    expect(files, hasLength(1));
    expect(files.single, contains('_F2_'));
  });

  test('듣고 있는 문장을 다시 만들라고 일러도 소리는 이어지고 만들어진다', () async {
    await engine.start(textOf(3), sourceId: 'a');
    await until(() => tts.made.length == 3 && engine.currentIndex == 1);
    await engine.remake(1, voice: 'F3', speed: 1.0, steps: 6);
    await until(() => engine.items[1].voice == 'F3');
    await until(() => !engine.isRunning);
    expect(heard().map((h) => numberOf(h.$1)), [1, 2, 3]);
  });

  test('멀리 옮기면 만들던 것을 놓고 그 자리부터 만든다', () async {
    await engine.start(textOf(20), sourceId: 'a');
    await until(() => engine.synthesizingIndex == 2);
    await engine.seekToUnit(15);
    await until(() => tts.made.length >= 3);
    expect(tts.made[2].$1, contains('번호는 16 번'));
  });

  test('이어폰이 빠져 재생기가 멎으면 멈춘 것으로 보인다', () async {
    await engine.start(textOf(3), sourceId: 'a');
    await until(() => heard().isNotEmpty);
    await engine.player.pause(); // 우리가 아니라 재생기 스스로
    await until(() => engine.isPaused);

    unawaited(engine.player.play()); // 전화가 끝나 스스로 이어 읽는다
    await until(() => !engine.isPaused);
  });

  test('자리를 옮기는 것은 멈춘 것으로 치지 않는다', () async {
    await engine.start(textOf(6), sourceId: 'a');
    await until(() => tts.made.length == 6);
    for (final i in [3, 1, 4]) {
      await engine.seekToUnit(i);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(engine.isPaused, isFalse);
      expect(engine.player.playing, isTrue);
    }
  });

  test('문장이 넘어가는 찰나에 옮겨도 그 자리부터 읽는다', () async {
    // 넘어가는 순간은 10ms 남짓이라, 앞뒤로 조금씩 옮겨 가며 누른다
    for (var ms = -14; ms <= 6; ms += 2) {
      await engine.start(textOf(8), sourceId: 'a');
      await until(() => engine.items.every((it) => it.filePath != null));
      final from = engine.currentIndex;
      await until(() => engine.currentIndex > from && engine.currentIndex < 6);
      await Future<void>.delayed(clip + Duration(milliseconds: ms));
      heard().clear();
      await engine.seekToUnit(6);
      await until(() => heard().any((h) => numberOf(h.$1) == 7),
          limit: const Duration(seconds: 1));
      expect(engine.isPaused, isFalse);
      await engine.park();
    }
  });

  test('세워 둔 채로 옮기면 서 있고, 이으면 그 자리부터 읽는다', () async {
    await engine.start(textOf(6), sourceId: 'a');
    await until(() => tts.made.length == 6);
    await engine.pause();
    heard().clear();
    await engine.seekToUnit(4);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(heard(), isEmpty);
    await engine.resume();
    await until(() => heard().isNotEmpty);
    expect(numberOf(heard().first.$1), 5);
  });

  test('긴 글이라도 순서대로 빠짐없이 읽는다', () async {
    await engine.start(textOf(8), sourceId: 'a');
    await until(() => !engine.isRunning);
    expect(heard().map((h) => numberOf(h.$1)), [1, 2, 3, 4, 5, 6, 7, 8]);
    expect(engine.doneCount, 8);
  });

  test('쓰다 만 파일은 만들어 둔 음성으로 치지 않는다', () async {
    await engine.start(textOf(2), sourceId: 'a');
    // 다 만든 것과 파일로 다 쓴 것은 다르다. 쓰기까지 끝나기를 기다린다.
    await until(() => engine.items.every((it) => it.filePath != null));
    await engine.park();
    final dir = Directory('${root.path}/voice/a');
    expect(dir.listSync().where((f) => f.path.endsWith('.part')), isEmpty);
    for (final f in dir.listSync()) {
      f.renameSync('${f.path}.part');
    }
    final flags = await NarrationEngine.madeFlags(
        sourceId: 'a', text: textOf(2), langChoice: 'auto');
    expect(flags, everyElement(isFalse));
  });
}
