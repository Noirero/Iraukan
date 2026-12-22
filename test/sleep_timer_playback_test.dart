import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:just_audio/just_audio.dart';
import 'package:kikoeru_flutter/src/models/audio_track.dart';
import 'package:kikoeru_flutter/src/providers/audio_provider.dart';
import 'package:kikoeru_flutter/src/services/audio_player_service.dart';
import 'package:kikoeru_flutter/src/services/storage_service.dart';
import 'package:kikoeru_flutter/src/services/vpn_route.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _first = AudioTrack(
  id: '1',
  title: 'First',
  url: 'https://example.test/1',
);
const _second = AudioTrack(
  id: '2',
  title: 'Second',
  url: 'https://example.test/2',
);

class _Player extends Fake implements AudioPlayer {
  @override
  Stream<PlaybackEvent> get playbackEventStream => const Stream.empty();
  @override
  AudioSource? get audioSource => null;
  final states = StreamController<PlayerState>.broadcast();
  int plays = 0;
  int seeks = 0;
  int loads = 0;
  Completer<Duration?>? loading;
  Completer<void>? seeking;

  @override
  bool playing = true;
  @override
  ProcessingState processingState = ProcessingState.ready;
  @override
  PlayerState get playerState => PlayerState(playing, processingState);
  @override
  Stream<PlayerState> get playerStateStream => states.stream;
  @override
  Stream<Duration> get positionStream => positions.stream;
  final positions = StreamController<Duration>.broadcast();
  @override
  Stream<Duration?> get durationStream => const Stream.empty();
  @override
  Duration get duration => const Duration(minutes: 10);
  @override
  Duration position = Duration.zero;

  void complete() {
    processingState = ProcessingState.completed;
    states.add(playerState);
  }

  @override
  Future<void> play() async {
    plays++;
    playing = true;
  }

  @override
  Future<void> pause() async {
    playing = false;
    states.add(playerState); // Pausing at EOF emits another completed state.
  }

  @override
  Future<void> seek(Duration? position, {int? index}) async {
    seeks++;
    await seeking?.future;
    this.position = position ?? Duration.zero;
    processingState = ProcessingState.ready;
  }

  @override
  Future<Duration?> setUrl(
    String url, {
    Map<String, String>? headers,
    Duration? initialPosition,
    bool preload = true,
    dynamic tag,
  }) async {
    loads++;
    await loading?.future;
    processingState = ProcessingState.ready;
    return const Duration(minutes: 10);
  }

  @override
  Future<void> setLoopMode(LoopMode mode) async {}

  @override
  Future<void> dispose() async {
    await positions.close();
    await states.close();
  }
}

// Keep persistence out of these tests while exercising the real playback logic.
class _Service extends AudioPlayerService {
  _Service(super.player, {required super.queue}) : super.forTesting();

  @override
  Future<void> persistPlaybackPosition() async {}
  @override
  Future<void> persistPlaybackSession() async {}
}

void main() {
  // Track completion writes progress and the next URL reads session settings.
  late Directory temp;
  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('sleep-playback-');
    Hive.init(temp.path);
    SharedPreferences.setMockInitialValues({});
    await StorageService.init();
  });
  tearDownAll(() async {
    await Hive.close();
    await temp.delete(recursive: true);
  });

  testWidgets('active chapter advances without a reload or rewind; skips seek the shared stream', (t) async {
    final player = _Player();
    final service = _Service(player, queue: []);
    final names = <String?>[];
    service.currentTrackStream.listen((track) => names.add(track?.title));
    final tracks = [
      for (var i = 0; i < 9; i++)
        AudioTrack(
          id: 'p$i', sourceTrackId: 'p$i', title: 'Part $i', hash: 'same',
          sourceKey: 'japanese_asmr', sourceWorkId: 'RJ01778597',
          url: 'https://v.weeab0o.xyz/RJ01778597.m3u8',
          startOffset: Duration(seconds: i * 60), endOffset: Duration(seconds: (i + 1) * 60),
        ),
    ];
    await service.updateQueue(tracks, startIndex: 3);
    expect(player.position.inSeconds, 180);
    await service.seek(const Duration(seconds: 7));
    expect(player.position.inSeconds, 187);
    player.positions.add(player.position = const Duration(milliseconds: 239950));
    await t.pump();
    expect(service.currentIndex, 3);
    player.positions.add(player.position = const Duration(milliseconds: 240180));
    await t.pump();
    expect(service.currentIndex, 4);
    expect(service.position.inMilliseconds, 180);
    expect(names.last, 'Part 4');
    expect([player.loads, player.seeks, player.plays], [1, 2, 0]);
    await service.skipToNext();
    expect(player.position.inSeconds, 300);
    await service.skipToPrevious();
    expect(player.position.inSeconds, 240);
    await service.skipToIndex(0);
    expect(player.position, Duration.zero);
    expect(player.loads, 1);
    await service.dispose();
  });

  testWidgets('VPN interruption ignores a late end of stream during remote playback', (tester) async {
    final player = _Player();
    final service = _Service(player, queue: [_first, _second]);
    addTearDown(() => VpnRoute.blocked = false);
    var ended = false;
    service.trackEndStream.listen((_) => ended = true);
    VpnRoute.close();
    player.complete();
    await tester.pump();
    expect(ended, isFalse);
    expect(service.currentTrack, _first);
    expect(player.loads, 0);
    expect(player.plays, 0);
    await service.dispose();
  });

  for (final mode in LoopMode.values) {
    testWidgets('normal playback still advances or repeats in $mode', (
      tester,
    ) async {
      final player = _Player();
      final service = _Service(player, queue: [_first, _second]);
      await service.setRepeatMode(mode);
      player.complete();
      await tester.pump();
      expect(player.plays, 1);
      expect(player.seeks, mode == LoopMode.one ? 1 : 0);
      expect(player.loads, mode == LoopMode.one ? 0 : 1);
      await service.dispose();
    });

    testWidgets('sleep completion prevents advance/repeat in $mode', (
      tester,
    ) async {
      final player = _Player();
      final service = _Service(player, queue: [_first, _second]);
      final timer = SleepTimerController(
        service,
        pause: service.pause,
        now: tester.binding.clock.now,
      );
      await service.setRepeatMode(mode);
      timer.setTimer(const Duration(seconds: 5), finishCurrentTrack: true);
      await tester.pump(const Duration(seconds: 5));
      player.complete();
      await tester.pump();
      // Flush the second completed notification caused by pause as well.
      await tester.pump();
      expect(player.playing, isFalse);
      expect(player.plays, 0);
      expect(player.loads, 0);
      expect(player.seeks, 0);
      expect(timer.state.isActive, isFalse);
      timer.dispose();
      await service.dispose();
    });
  }

  testWidgets(
    'timer pause during next-track loading is not undone by autoplay',
    (tester) async {
      final player = _Player()..loading = Completer<Duration?>();
      final service = _Service(player, queue: [_first, _second]);
      final timer = SleepTimerController(
        service,
        pause: service.pause,
        now: tester.binding.clock.now,
      );
      timer.setTimer(const Duration(seconds: 5));
      final switching = service.skipToNext();
      await tester.pump();
      expect(player.loads, 1);
      await tester.pump(const Duration(seconds: 5));
      expect(player.playing, isFalse);
      player.loading!.complete(const Duration(minutes: 10));
      await switching;
      expect(player.plays, 0);
      timer.dispose();
      await service.dispose();
    },
  );

  testWidgets('timer pause during repeat seek is not undone by autoplay', (
    tester,
  ) async {
    final player = _Player()..seeking = Completer<void>();
    final service = _Service(player, queue: [_first]);
    final timer = SleepTimerController(
      service,
      pause: service.pause,
      now: tester.binding.clock.now,
    );
    await service.setRepeatMode(LoopMode.one);
    timer.setTimer(const Duration(seconds: 5));
    player.complete();
    await tester.pump();
    expect(player.seeks, 1);
    await tester.pump(const Duration(seconds: 5));
    player.seeking!.complete();
    await tester.pump();
    expect(player.playing, isFalse);
    expect(player.plays, 0);
    timer.dispose();
    await service.dispose();
  });
}
