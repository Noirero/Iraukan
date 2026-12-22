import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:just_audio/just_audio.dart';
import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:path/path.dart' as p;
import 'package:smtc_windows/smtc_windows.dart';

import '../models/audio_track.dart';
import '../models/audio_gain_settings.dart';
import '../sources/unified_source_models.dart';
import 'cache_service.dart';
import 'caching_stream_audio_source.dart';
import 'audio_stream_strategy.dart';
import 'audio_file_url_resolver.dart';
import 'audio_haptics_service.dart';
import 'log_service.dart';
import 'playback_history_service.dart';
import 'playback_request.dart';
import 'playback_session_store.dart';
import 'track_playback_progress_store.dart';
import 'download_path_service.dart';
import 'storage_service.dart';
import 'vpn_controller.dart';
import 'vpn_route.dart';
import '../utils/image_blur_util.dart';
import '../utils/local_file_url.dart';

final _log = LogService.instance;

enum OpusFailure implements Exception { vpn, http, timeout, renderer, playback }

class AudioPlayerService {
  static AudioPlayerService? _instance;
  static AudioPlayerService get instance =>
      _instance ??= AudioPlayerService._();

  static Future<void> stopForRouteChange() async {
    final service = _instance;
    if (service == null || service._localSource) return;
    final track = service.currentTrack;
    if (track != null && AudioStreamStrategy.shouldTryHeaderAwareFallback(track)) {
      service._opusStatus('route closed');
    }
    await service.stop();
  }

  bool get _localSource {
    final source = _player.audioSource;
    return source is UriAudioSource && source.uri.scheme == 'file';
  }

  AudioPlayerService._() {
    if (Platform.isAndroid) {
      _androidLoudnessEnhancer = AndroidLoudnessEnhancer();
      _player = AudioPlayer(
        // Keep HLS manifest and segment headers on the native player.
        useProxyForRequestHeaders: false,
        audioPipeline: AudioPipeline(
          androidAudioEffects: [_androidLoudnessEnhancer!],
        ),
      );
    } else {
      _player = AudioPlayer();
    }
  }

  @visibleForTesting
  AudioPlayerService.forTesting(
    AudioPlayer player, {
    List<AudioTrack> queue = const [],
  }) {
    _player = player;
    _queue.addAll(queue);
    _setupPlayerListeners();
  }

  late final AudioPlayer _player;
  AndroidLoudnessEnhancer? _androidLoudnessEnhancer;
  final AudioHapticsService _hapticsService = AudioHapticsService.instance;
  final List<AudioTrack> _queue = [];
  int _currentIndex = 0;
  AudioHandler? _audioHandler;
  LoopMode _appLoopMode = LoopMode.off; // Track loop mode at app level
  String? _tempPlaybackFilePath; // 临时音频副本路径，用于规避字幕冲突
  Directory? _tempAudioDirectory;
  bool _isSwitchingTrack = false; // Flag to indicate track switching state

  static const Duration _sessionCheckpointInterval = Duration(seconds: 5);
  AudioTrack? _loadedTrack;
  final PlaybackSessionStore _playbackSessionStore =
      const SharedPreferencesPlaybackSessionStore();
  Future<void> _sessionWrite = Future.value();
  int _lastSessionPositionMs = 0;
  bool _isRestoringSession = false;
  bool _sessionCompleted = false;
  bool _handlingTrackCompletion = false;
  int _loadGeneration = 0;
  // Match the provider's receive budget. play() itself lasts until pause/end.
  static const _opusStartup = Duration(seconds: 24);
  Timer? _opusWatch;
  Object? _opusAttempt;
  CachingStreamAudioSource? _opusRange;
  bool _opusRetried = false;
  void Function(OpusFailure)? onOpusFailure;
  int _pauseGeneration = 0;
  String? _sessionOwnerKey;

  // 下一首预加载：剩余时长低于此阈值时提前缓存下一首，避免切歌空档
  // null 表示关闭预加载。默认 10 秒，可由设置更新。
  Duration? _preloadThreshold = const Duration(seconds: 10);
  String? _prefetchedNextHash; // 已为哪个 hash 触发过预取，避免重复

  static const List<String> _lyricExtensions = [
    '.lrc',
    '.srt',
    '.vtt',
    '.ass',
    '.ssa',
  ];

  static const Set<String> _audioExtensions = {
    '.mp3',
    '.wav',
    '.flac',
    '.m4a',
    '.aac',
    '.ogg',
    '.opus',
    '.wma',
    '.m4b',
  };

  // macOS specific: Track completion state to prevent duplicate triggers
  bool _completionHandled = false;
  Timer?
  _completionCheckTimer; // macOS workaround for StreamAudioSource completion bug

  // Windows SMTC support
  SMTCWindows? _smtc;

  // Privacy mode settings
  bool _privacyEnabled = false;
  bool _privacyBlurCover = true;
  bool _privacyMaskTitle = true;
  String _privacyCustomTitle = '正在播放音频';

  // Audio haptics settings
  bool _hapticsEnabled = false;
  double _hapticsIntensity = 0.85;

  // Logical user volume and the independent global gain setting.
  double _userVolume = 1;
  double _audioGainDecibels = AudioGainSettings.defaultDecibels;
  bool _audioPassthroughEnabled = false;

  // Stream controllers
  final StreamController<List<AudioTrack>> _queueController =
      StreamController.broadcast();
  final StreamController<AudioTrack?> _currentTrackController =
      StreamController.broadcast();
  final StreamController<bool> _trackLoadingController =
      StreamController<bool>.broadcast();
  // Synchronous delivery lets a sleep timer veto repeat/advance before it starts.
  final StreamController<void> _trackEndController =
      StreamController<void>.broadcast(sync: true);

  Stream<void> get trackEndStream => _trackEndController.stream;

  // Initialize the service
  Future<void> initialize() async {
    // Initialize audio service handler for system integration
    _audioHandler = await AudioService.init(
      builder: () => _AudioPlayerHandler(this),
      config: const AudioServiceConfig(
        androidNotificationChannelId:
            'com.example.kikoeru_flutter.channel.audio',
        androidNotificationChannelName: 'Kikoeru Audio',
        androidNotificationOngoing: false,
        androidStopForegroundOnPause: false,
        androidShowNotificationBadge: true,
      ),
    );

    // Set initial playback state for all platforms
    _updatePlaybackState();
    _hapticsService.attachPlaybackState(
      positionProvider: () => _player.position,
      playingProvider: () => _player.playing,
    );

    // Initialize Windows SMTC (System Media Transport Controls)
    if (Platform.isWindows) {
      try {
        _smtc = SMTCWindows(
          config: const SMTCConfig(
            fastForwardEnabled: false,
            nextEnabled: true,
            pauseEnabled: true,
            playEnabled: true,
            rewindEnabled: false,
            prevEnabled: true,
            stopEnabled: true,
          ),
        );

        // Register SMTC button callbacks
        _smtc!.buttonPressStream.listen((button) {
          if (_instance == null) return; // Prevent callback after disposal
          switch (button) {
            case PressedButton.play:
              play();
              break;
            case PressedButton.pause:
              pause();
              break;
            case PressedButton.next:
              if (hasNext) {
                unawaited(
                  skipToNext().catchError((error) {
                    _log.captureOutput(
                      '[AudioPlayerService] SMTC next failed: ${error.runtimeType}',
                    );
                  }),
                );
              }
              break;
            case PressedButton.previous:
              if (hasPrevious) {
                unawaited(
                  skipToPrevious().catchError((error) {
                    _log.captureOutput(
                      '[AudioPlayerService] SMTC previous failed: ${error.runtimeType}',
                    );
                  }),
                );
              }
              break;
            case PressedButton.stop:
              stop();
              break;
            default:
              break;
          }
        });

        // Enable SMTC
        _smtc!.enableSmtc();
      } catch (e) {
        _log.captureOutput(
          '[AudioPlayerService] Failed to initialize SMTC: ${e.runtimeType}',
        );
      }
    }

    _setupPlayerListeners();
  }

  /// 更新音频会话配置（直通/独占模式）
  Future<void> updateAudioSessionConfig(bool enablePassthrough) async {
    _audioPassthroughEnabled = enablePassthrough;
    await _applyOutputLevel();

    if (!Platform.isAndroid && !Platform.isIOS) return;

    // iOS 平台如果用户认为不支持，则不应用直通配置，或者仅应用基础配置
    // 这里根据需求，如果是在 iOS 上，我们可能不希望开启 "movie" 模式，或者保持默认
    // 但为了代码一致性，我们还是允许配置，但可以通过平台判断来调整参数
    if (Platform.isIOS && enablePassthrough) {
      // 如果用户明确说 iOS 不支持，我们可以选择在这里直接返回，或者应用一个"无害"的配置
      // 暂时保持与 Android 一致的逻辑，但如果用户反馈有问题，可以随时禁用
      // _log.captureOutput('[AudioPlayerService] iOS passthrough requested but might not be fully supported.');
    }

    try {
      _log.captureOutput(
        '[AudioPlayerService] Updating AudioSession config. Passthrough enabled: $enablePassthrough',
      );
      final session = await AudioSession.instance;

      if (enablePassthrough) {
        // Keep Apple playback non-mixable so this app can own the system Now
        // Playing session. The Android attributes remain movie-oriented.
        await session.configure(
          const AudioSessionConfiguration(
            avAudioSessionCategory: AVAudioSessionCategory.playback,
            avAudioSessionMode: AVAudioSessionMode.moviePlayback,
            androidAudioAttributes: AndroidAudioAttributes(
              contentType: AndroidAudioContentType.movie,
              flags: AndroidAudioFlags.none,
              usage: AndroidAudioUsage.media,
            ),
            androidAudioFocusGainType: AndroidAudioFocusGainType.gain,
            androidWillPauseWhenDucked: true,
          ),
        );
      } else {
        await session.configure(const AudioSessionConfiguration.music());
      }
      _log.captureOutput(
        '[AudioPlayerService] AudioSession updated successfully.',
      );
    } catch (e) {
      _log.captureOutput(
        '[AudioPlayerService] Error updating AudioSession: ${e.runtimeType}',
      );
    }
  }

  void _setupPlayerListeners() {
    // On Android a post-prepare ExoPlayer failure is sent on the event
    // channel. play() can still be pending and playerStateStream omits errors.
    _player.playbackEventStream.listen(null, onError: (Object error) {
      final track = currentTrack;
      if (track == null || _opusAttempt == null || !_player.playing) return;
      unawaited(_recoverHeaderAwarePlayback(track, error));
    });

    // 预加载下一首：当前剩余时长低于阈值时，后台提前缓存队列中下一首
    _player.positionStream.listen((absolutePosition) {
      if (_isSwitchingTrack) return;
      final logicalPosition = _logicalPosition(absolutePosition);
      if (_opusWatch != null && logicalPosition > Duration.zero) {
        _cancelOpusWatch();
        _opusStatus('position advanced');
      }
      final logicalDuration = _logicalDuration(_player.duration);
      _maybePreloadNextTrack(logicalPosition, logicalDuration);
      _checkpointPlaybackSession(logicalPosition);
      _maybeCompleteActiveSegment(absolutePosition);
    });

    // Listen to player state changes
    _player.playerStateStream.listen((state) {
      if (_opusAttempt != null) {
        _opusStatus('state');
      }
      if (!_isSwitchingTrack && state.playing && state.processingState == ProcessingState.completed) {
        if (Platform.isMacOS) {
          // macOS: Use dedicated handler to prevent duplicate triggers
          if (!_completionHandled) {
            _completionHandled = true;
            unawaited(_handleTrackCompletion());
          }
        } else {
          // Other platforms: Use simple direct handling
          unawaited(_handleTrackCompletion());
        }
      }

      // Update audio service playback state
      _updatePlaybackState();
    });

    // macOS specific: Additional position-based completion detection
    if (Platform.isMacOS) {
      Duration lastPosition = Duration.zero;
      _player.positionStream.listen((position) {
        final duration = _player.duration;

        // Reset completion flag when track changes or seeks backward
        if (position < lastPosition - const Duration(seconds: 1)) {
          _completionHandled = false;
        }

        // Fallback: detect completion when position reaches duration
        if (duration != null &&
            position >= duration - const Duration(milliseconds: 100) &&
            _player.playing &&
            !_completionHandled) {
          // Check if position is stuck at the end
          if (lastPosition != Duration.zero &&
              (position - lastPosition).inMilliseconds.abs() < 50 &&
              position >= duration - const Duration(milliseconds: 100)) {
            _completionHandled = true;
            unawaited(_handleTrackCompletion());
          }
        }

        lastPosition = position;
        _updatePlaybackState();
      });

      // Start periodic completion check timer as final fallback
      _startCompletionCheckTimer();
    } else {
      // Other platforms: Simple position stream for playback state updates
      _player.positionStream.listen((position) {
        _updatePlaybackState();
      });
    }
  }

  // Update audio service playback state for system controls
  void _updatePlaybackState() {
    if (_audioHandler == null) return;

    final blocked = VpnRoute.blocked && !_localSource;
    final playing = !blocked && _player.playing;
    final processingState = blocked ? ProcessingState.idle : _player.processingState;

    // Determine the effective processing state
    // If we are switching tracks, force buffering state to keep system controls active
    final effectiveProcessingState = _isSwitchingTrack
        ? AudioProcessingState.buffering
        : {
                ProcessingState.idle: AudioProcessingState.idle,
                ProcessingState.loading: AudioProcessingState.loading,
                ProcessingState.buffering: AudioProcessingState.buffering,
                ProcessingState.ready: AudioProcessingState.ready,
                ProcessingState.completed: AudioProcessingState.completed,
              }[processingState] ??
              AudioProcessingState.idle;

    (_audioHandler as _AudioPlayerHandler).playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          if (playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
        },
        androidCompactActionIndices: const [0, 1, 2],
        processingState: effectiveProcessingState,
        playing: playing,
        updatePosition: position,
        bufferedPosition: _logicalPosition(_player.bufferedPosition),
        speed: _player.speed,
        queueIndex: _currentIndex >= 0 ? _currentIndex : null,
      ),
    );

    // Update Windows SMTC playback status
    if (Platform.isWindows && _smtc != null) {
      _smtc!.setPlaybackStatus(
        playing ? PlaybackStatus.Playing : PlaybackStatus.Paused,
      );
    }
  }

  // Queue management
  Future<void> updateQueue(
    List<AudioTrack> tracks, {
    int startIndex = 0,
  }) async {
    if (tracks.isEmpty) {
      await clearQueue();
      return;
    }

    _sessionCompleted = false;
    _sessionOwnerKey = _currentSessionOwnerKey();
    _queue.clear();
    _queue.addAll(tracks);
    _currentIndex = startIndex.clamp(0, tracks.length - 1);

    _queueController.add(List.from(_queue));

    // Load the current track
    if (tracks.isNotEmpty && _currentIndex < tracks.length) {
      try {
        await _loadTrack(tracks[_currentIndex]);
      } on PlayerInterruptedException {
        rethrow;
      } catch (_) {
        await clearQueue();
        rethrow;
      }
    }
  }

  Future<void> clearQueue() async {
    _loadedTrack = null;
    _loadGeneration++;
    _opusRange?.retire();
    _opusRange = null;
    if (_isSwitchingTrack) {
      _isSwitchingTrack = false;
      _trackLoadingController.add(false);
    }
    _queue.clear();
    _currentIndex = 0;
    _queueController.add(const []);
    _currentTrackController.add(null);
    await stop();
    if (_audioHandler case final _AudioPlayerHandler handler) {
      handler.mediaItem.add(null);
    }
    // A closed VPN gate during cold start is temporary. Keep the saved
    // queue and position for the next restore, but expose no loaded track.
    if (!_isRestoringSession || !VpnRoute.blocked) await _clearPlaybackSession();
  }

  Future<void> _loadTrack(
    AudioTrack track, {
    bool emitCurrentTrack = true,
    bool continuous = false,
  }) async {
    final previous = _loadedTrack;
    _loadedTrack = null;
    final reuse = previous != null && previous.isSegmented && track.isSegmented &&
        previous.hash != null && previous.hash == track.hash && previous.url == track.url &&
        previous.workId == track.workId && previous.sourceKey == track.sourceKey &&
        previous.sourceWorkId == track.sourceWorkId && mapEquals(previous.playbackHeaders, track.playbackHeaders) &&
        _player.processingState == ProcessingState.ready && !_isSwitchingTrack &&
        (_localSource || !VpnRoute.blocked);
    final localPath = LocalFileUrl.pathFromUrl(track.url);
    final useStreamingCache = AudioStreamStrategy.shouldUseCachingStream(track);
    final generation = ++_loadGeneration;
    final pauseGeneration = _pauseGeneration;
    final opus = AudioStreamStrategy.shouldTryHeaderAwareFallback(track);
    void checkStartup() {
      if (generation != _loadGeneration || pauseGeneration != _pauseGeneration) {
        throw PlayerInterruptedException('Playback interrupted');
      }
      VpnRoute.requireOpen();
    }
    _log.captureOutput('[Audio] Loading index=$_currentIndex');

    // 换曲目后清空预加载标记，让新的"下一首"可重新触发预取
    _prefetchedNextHash = null;
    if (!reuse) {
      _cancelOpusWatch();
      _opusAttempt = null;
      _opusRange?.retire();
      _opusRange = null;
      _opusRetried = false;
    }
    _sessionCompleted = false;
    _lastSessionPositionMs = 0;

    if (!reuse) _trackLoadingController.add(true);

    // Set switching flag and update state to buffering immediately
    _isSwitchingTrack = true;
    if (!reuse) _updatePlaybackState();

    // Reset completion flag for new track (macOS specific)
    if (Platform.isMacOS) {
      _completionHandled = false;
    }

    Future<void> loadSource() async {
      // 清理上一首歌创建的临时文件
      await _cleanupTempPlaybackFile();
      await _hapticsService.stop();

      String? audioFilePath;
      String? fallbackStreamUrl;
      bool loaded = false;

      // 优先检查是否是本地文件（file:// 协议）
      if (localPath != null) {
        final localFile = File(localPath);

        if (await localFile.exists()) {
          final isCachedAudio =
              track.hash != null &&
              localPath.toLowerCase().endsWith('.audio') &&
              await CacheService.isAudioCachePath(localPath, track.hash!);
          if (isCachedAudio) {
            loaded = await _tryPlayCachedAudio(localPath, track);
            if (!loaded) {
              fallbackStreamUrl = _remoteAudioUrlForHash(track.hash!);
            }
          } else {
            final playbackPath =
                await _prepareLocalPlaybackPath(localPath) ?? localPath;
            await _player.setFilePath(playbackPath);
            await _prepareHapticsForDownloadedFile(
              track,
              downloadPath: localPath,
              analysisPath: playbackPath,
            );
            _log.captureOutput('[Audio] Local playback');
            loaded = true;
          }
        } else {
          _log.captureOutput('[Audio] Local file missing');
        }
      }

      // 如果不是本地文件，且有 hash，尝试使用缓存
      if (!loaded &&
          useStreamingCache &&
          track.hash != null &&
          track.hash!.isNotEmpty) {
        final streamUrl = fallbackStreamUrl ?? track.url;
        audioFilePath = await CacheService.settleAudioCacheDownload(
          track.hash!,
        );

        if (audioFilePath != null) {
          loaded = await _tryPlayCachedAudio(audioFilePath, track);
        }

        if (!loaded) {
          CachingStreamAudioSource? source;
          try {
            await CacheService.resetAudioCachePartial(track.hash!);
            source = CachingStreamAudioSource(
              uri: Uri.parse(streamUrl),
              hash: track.hash!,
              headers: track.playbackHeaders,
            );
            VpnRoute.requireOpen();
            await _player.setAudioSource(source);
            unawaited(_hapticsService.prepareForTrack(track));
            _log.captureOutput('[Audio] Streaming with cache');
            loaded = true;
          } catch (error) {
            if (source?.redirectRejected == true) rethrow;
            _log.captureOutput('[Audio] Cache stream failed: ${error.runtimeType}');
          }
        }
      }

      if (!loaded) {
        var streamUrl = fallbackStreamUrl ?? track.url;
        if (localPath == null || fallbackStreamUrl != null) {
          streamUrl = PlaybackRequest(streamUrl, track.playbackHeaders).initialUrl;
        }
        if (opus) {
          // Native redirects replay default headers. Keep every provider GET
          // on the guarded range source, including the first read at zero.
          checkStartup();
          try {
            await _prepareOpusRange(track, streamUrl);
          } catch (error) {
            checkStartup();
            if (!_canRetryOpus(error)) rethrow;
            _opusStatus('prepare failed', error);
            await _player.stop();
            checkStartup();
            await _prepareOpusRange(track, streamUrl, retry: true);
          }
          checkStartup();
        } else {
          VpnRoute.requireOpen();
          final protectedSource = track.sourceKey?.trim().toLowerCase() == UnifiedSourceKind.asmrHentaiNet.id;
          await _player.setUrl(
            streamUrl,
            headers: protectedSource || track.playbackHeaders.isEmpty ? null : track.playbackHeaders,
          );
          _log.captureOutput('[Audio] Direct stream ready');
        }
        unawaited(_hapticsService.prepareForTrack(track));
      }

      await _seekToSegmentStart(track);
    }

    try {
      if (!reuse) {
        await loadSource();
      } else if (!continuous || previous.segmentEnd != track.segmentStart) {
        // Seeking back on a natural boundary replays the audio since the
        // last position event. Only explicit jumps need a seek.
        await _player.seek(track.segmentStart);
        _hapticsService.seek(track.segmentStart);
      }
      if (generation != _loadGeneration) throw PlayerInterruptedException('Track replaced');

      // Do not replace system Now Playing metadata until the source itself is
      // known to be usable. Metadata failure must not invalidate playable audio.
      try {
        await _updateMediaItem(
          track,
          privacyEnabled: _privacyEnabled,
          blurCover: _privacyBlurCover,
          maskTitle: _privacyMaskTitle,
          customTitle: _privacyCustomTitle,
        );
      } catch (error) {
        _log.captureOutput('[Audio] Failed to update media item: ${error.runtimeType}');
      }
    } catch (e) {
      if (generation != _loadGeneration ||
          (opus && (pauseGeneration != _pauseGeneration || e is PlayerInterruptedException))) {
        throw PlayerInterruptedException('Playback interrupted');
      }
      if (opus) {
        _opusStatus('load failed', e);
        _opusRange?.retire();
        await _player.stop();
        if (generation != _loadGeneration) throw PlayerInterruptedException('Track replaced');
        throw _opusFailure(e);
      }
      _log.captureOutput('Error loading audio source: ${e.runtimeType}');
      // Upstream callers and the app zone also log failures. Never pass
      // through a backend exception containing the signed request.
      throw StateError('Audio source failed to load (${e.runtimeType})');
    } finally {
      if (generation == _loadGeneration) {
        _isSwitchingTrack = false;
        if (!reuse) _trackLoadingController.add(false);
        _updatePlaybackState();
      }
    }

    if (opus) checkStartup();
    if (generation != _loadGeneration) {
      throw PlayerInterruptedException('Track replaced');
    }
    // Publish and persist only after the source is ready. A failed URL or a
    // missing local file must never become the app's current resumable track.
    _loadedTrack = track;
    if (emitCurrentTrack) {
      _currentTrackController.add(track);
    }
    await persistPlaybackSession();
    if (opus) checkStartup();
  }

  Future<void> _seekToSegmentStart(AudioTrack track) async {
    final start = track.segmentStart;
    if (start <= Duration.zero) return;
    await _player.seek(start);
  }

  Duration _logicalPosition(Duration absolutePosition) {
    final track = currentTrack;
    if (track == null || !track.isSegmented) return absolutePosition;
    return track.toRelativePosition(absolutePosition);
  }

  Duration? _logicalDuration(Duration? sourceDuration) {
    final track = currentTrack;
    if (track == null) return sourceDuration;
    if (!track.isSegmented) return sourceDuration ?? track.duration;

    final explicit = track.segmentDuration;
    if (explicit != null) return explicit;
    if (sourceDuration == null) return null;

    final remaining = sourceDuration - track.segmentStart;
    return remaining < Duration.zero ? Duration.zero : remaining;
  }

  void _maybeCompleteActiveSegment(Duration absolutePosition) {
    final track = currentTrack;
    final end = track?.segmentEnd;
    if (track == null ||
        end == null ||
        !_player.playing ||
        _handlingTrackCompletion) {
      return;
    }
    if (absolutePosition < end) return;
    unawaited(_handleTrackCompletion(continuous: true));
  }

  // Update media item for system notification
  // privacySettings: 可选的防社死设置，如果提供则应用隐私保护
  Future<void> _updateMediaItem(
    AudioTrack track, {
    bool privacyEnabled = false,
    bool blurCover = true,
    bool maskTitle = true,
    String customTitle = '正在播放音频',
  }) async {
    if (_audioHandler == null) return;

    // 应用防社死设置
    String displayTitle = track.title;
    String? displayArtworkUrl = track.artworkUrl;

    if (privacyEnabled) {
      // 替换标题
      if (maskTitle) {
        displayTitle = customTitle;
      }

      // 模糊封面
      if (blurCover && displayArtworkUrl != null) {
        try {
          // 生成模糊后的封面并保存到临时文件
          final blurredFilePath = await ImageBlurUtil.blurNetworkImageToFile(
            displayArtworkUrl,
          );
          if (blurredFilePath != null) {
            displayArtworkUrl = blurredFilePath;
          } else {
            // 模糊失败，隐藏封面
            displayArtworkUrl = null;
          }
        } catch (e) {
          _log.captureOutput('模糊封面失败: ${e.runtimeType}');
          displayArtworkUrl = null;
        }
      }
    }

    (_audioHandler as _AudioPlayerHandler).mediaItem.add(
      MediaItem(
        id: track.id,
        album: track.album ?? '',
        title: displayTitle,
        artist: track.artist ?? '',
        duration: track.segmentDuration ?? track.duration,
        artUri: displayArtworkUrl != null ? Uri.parse(displayArtworkUrl) : null,
      ),
    );

    // Update Windows SMTC media info
    if (Platform.isWindows && _smtc != null) {
      _smtc!.updateMetadata(
        MusicMetadata(
          title: displayTitle,
          artist: track.artist ?? '',
          album: track.album ?? '',
          thumbnail: displayArtworkUrl,
        ),
      );
    }

    // Update playback state immediately after media item change
    _updatePlaybackState();
  }

  // Handle track completion logic
  Future<void> _handleTrackCompletion({bool continuous = false}) async {
    if (VpnRoute.blocked && !_localSource) return;
    if (!_player.playing || _sessionCompleted || _handlingTrackCompletion) {
      return;
    }
    _handlingTrackCompletion = true;
    try {
      final pauseGeneration = _pauseGeneration;
      final generation = _loadGeneration;
      final completedTrack = currentTrack;
      if (completedTrack != null) {
        await TrackPlaybackProgressStore.instance.save(
          completedTrack,
          duration ?? position,
          duration: duration ?? completedTrack.segmentDuration,
          completed: true,
        );
      }
      if (generation != _loadGeneration || !identical(currentTrack, completedTrack)) return;
      _trackEndController.add(null);
      if (pauseGeneration != _pauseGeneration) return;
      if (_appLoopMode == LoopMode.one) {
        // Single track repeat - replay current track
        // macOS: Reset completion flag before replaying to allow next completion detection
        if (Platform.isMacOS) {
          _completionHandled = false;
        }
        await seek(Duration.zero);
        if (pauseGeneration != _pauseGeneration) return;
        unawaited(play());
      } else if (_currentIndex < _queue.length - 1) {
        // Has next track - play it
        await _switchToIndexAndPlay(_currentIndex + 1, continuous: continuous);
      } else if (_appLoopMode == LoopMode.all && _queue.isNotEmpty) {
        // List repeat - go back to first track
        await _switchToIndexAndPlay(0);
      } else {
        // A naturally completed non-looping queue must not reappear next launch.
        _sessionCompleted = true;
        await pause();
        await _clearPlaybackSession();
      }
    } on OpusFailure catch (failure) {
      onOpusFailure?.call(failure);
    } catch (e) {
      _log.captureOutput('[Audio] Failed to advance playback queue: ${e.runtimeType}');
    } finally {
      _handlingTrackCompletion = false;
    }
  }

  // 预加载下一首：当当前曲目接近播放结束（剩余 < _preloadThreshold），
  // 在后台提前把下一首流式音频拉到缓存，切歌时即可命中本地缓存，避免卡顿空档。
  // 单曲循环、本地文件、已缓存曲目均自动跳过，不影响正常播放逻辑。
  void _maybePreloadNextTrack(Duration position, Duration? duration) {
    final threshold = _preloadThreshold;
    if (threshold == null || threshold <= Duration.zero) return;
    if (_appLoopMode == LoopMode.one) return;
    if (duration == null || duration <= Duration.zero) return;

    final remaining = duration - position;
    if (remaining > threshold) return;

    if (!hasNext) return;
    final nextTrack = _queue[_currentIndex + 1];
    if (nextTrack.isSegmented && nextTrack.url == currentTrack?.url) return;

    final hash = nextTrack.hash;
    final url = nextTrack.url;
    if (hash == null || hash.isEmpty) return;

    // 本地文件 / 已预取过 / 已缓存：无需再次预取
    if (_prefetchedNextHash == hash) return;

    final localPath = LocalFileUrl.pathFromUrl(url);
    if (localPath != null) return; // 本地文件，秒加载，无需预取

    _prefetchedNextHash = hash;
    unawaited(_preloadNextTrackToCache(nextTrack));
  }

  Future<void> _preloadNextTrackToCache(AudioTrack track) async {
    if (!AudioStreamStrategy.shouldUseCachingStream(track)) {
      _log.captureOutput(
        '[Audio] Lewati preload cache untuk external/adaptive stream',
      );
      return;
    }

    final hash = track.hash;
    if (hash == null || hash.isEmpty) return;
    final url = track.url;

    var succeeded = false;
    try {
      // 若已命中缓存（含已下载文件），直接跳过
      final cached = await CacheService.getCachedAudioFile(hash);
      if (cached != null) {
        _log.captureOutput('[Audio] Next track already cached');
        succeeded = true;
        return;
      }

      // 复用 CacheService 的下载 + finalize 流程，把整首流式音频写到本地缓存
      _log.captureOutput('[Audio] Preloading next track');
      final cachedPath = await CacheService.cacheAudioFile(
        hash: hash,
        url: url,
        headers: track.playbackHeaders,
      );
      if (cachedPath == null) {
        _log.captureOutput('[Audio] Preload incomplete');
        return;
      }
      succeeded = true;
      _log.captureOutput('[Audio] Preload complete');
    } catch (e) {
      _log.captureOutput('[Audio] Preload failed: ${e.runtimeType}');
    } finally {
      if (!succeeded && _prefetchedNextHash == hash) {
        _prefetchedNextHash = null;
      }
    }
  }

  // macOS specific: Start periodic timer to check for track completion
  // This is needed because StreamAudioSource on macOS doesn't properly fire completion events
  void _startCompletionCheckTimer() {
    if (!Platform.isMacOS) return;

    _completionCheckTimer?.cancel();
    _completionCheckTimer = Timer.periodic(const Duration(milliseconds: 500), (
      timer,
    ) {
      final position = _player.position;
      final duration = _player.duration;
      final processingState = _player.processingState;
      final playing = _player.playing;

      if (playing && !_completionHandled) {
        // Check if track is completed
        if (processingState == ProcessingState.completed) {
          _completionHandled = true;
          unawaited(_handleTrackCompletion());
        } else if (duration != null &&
            duration > Duration.zero &&
            position >= duration - const Duration(milliseconds: 50)) {
          _completionHandled = true;
          unawaited(_handleTrackCompletion());
        }
      }
    });
  }

  // Playback controls
  void _cancelOpusWatch() {
    _opusWatch?.cancel();
    _opusWatch = null;
  }

  int? _nativeCode(Object? error) => switch (error) {
    PlatformException(:final code) => int.tryParse(code),
    PlayerException(:final code) => code,
    _ => null,
  };

  OpusFailure _opusFailure(Object error) {
    if (VpnRoute.blocked) return OpusFailure.vpn;
    if ((_opusRange?.lastStatus ?? 0) >= 400) return OpusFailure.http;
    if (error is TimeoutException) return OpusFailure.timeout;
    if (Platform.isAndroid && _nativeCode(error) == 1) return OpusFailure.renderer;
    return OpusFailure.playback;
  }

  bool _canRetryOpus(Object error) =>
      !_opusRetried && _opusRange?.rejected != true &&
      error is! PlayerInterruptedException && _opusFailure(error) != OpusFailure.renderer;

  void _opusStatus(String stage, [Object? error]) {
    // just_audio Android reports ExoPlaybackException.type, not the
    // underlying HTTP status or a specific decoder failure.
    final path = _opusRetried ? 'retry' : 'initial';
    final route = VpnRoute.blocked ? 'blocked' : VpnController.instance.phase.name;
    final detail = error == null ? '' : ' error=${_nativeCode(error) ?? error.runtimeType}';
    final message = 'ASMR Hentai Opus $path $stage$detail '
        'state=${_player.processingState.name} playing=${_player.playing} '
        'zero=${_player.position == Duration.zero} route=$route';
    if (error == null) {
      _log.info(message, tag: 'Audio');
    } else {
      _log.warning(message, tag: 'Audio');
    }
  }

  Future<void> _prepareOpusRange(AudioTrack track, String url, {bool retry = false}) async {
    VpnRoute.requireOpen();
    _opusRetried = retry;
    _opusRange?.retire();
    final source = _opusRange = CachingStreamAudioSource(
      uri: Uri.parse(url),
      hash: track.hash ?? track.id,
      headers: track.playbackHeaders,
      contentTypeOverride: 'audio/ogg',
    );
    _opusStatus('prepare');
    await _player.setAudioSource(source).timeout(_opusStartup);
    if (identical(source, _opusRange)) _opusStatus('prepared');
  }

  Future<void> play() async {
    if (VpnRoute.blocked && !_localSource) return;
    _sessionCompleted = false;

    // macOS specific: Ensure completion check timer is running
    if (Platform.isMacOS &&
        (_completionCheckTimer == null || !_completionCheckTimer!.isActive)) {
      _startCompletionCheckTimer();
    }

    // just_audio can fail before the position write completes. Observe it
    // immediately, without awaiting the lifetime of the playing track.
    final track = currentTrack;
    final attempt = !_isSwitchingTrack && track != null &&
        AudioStreamStrategy.shouldTryHeaderAwareFallback(track)
        ? Object()
        : null;
    _cancelOpusWatch();
    _opusAttempt = attempt;
    if (attempt != null && track != null) {
      _opusStatus('play');
      _opusWatch = Timer(_opusStartup, () {
        _opusWatch = null;
        if (!identical(attempt, _opusAttempt) || VpnRoute.blocked ||
            !_player.playing || _player.position != Duration.zero) {
          return;
        }
        final state = _player.processingState;
        if (state == ProcessingState.buffering || state == ProcessingState.loading) {
          unawaited(_recoverHeaderAwarePlayback(track, TimeoutException('Startup')));
        }
      });
    }
    unawaited(
      Future<void>.sync(_player.play).catchError((Object error) {
        _log.captureOutput('[Audio] Playback failed: ${error.runtimeType}');
        if (track != null && attempt != null && identical(attempt, _opusAttempt)) {
          unawaited(_recoverHeaderAwarePlayback(track, error));
        }
      }),
    );
    _updatePlaybackState();
    if (_hapticsEnabled) {
      _hapticsService.start();
    }
    await persistPlaybackPosition();

    // macOS specific: Check if track completed immediately (workaround for immediate completion bug)
    if (Platform.isMacOS &&
        _player.processingState == ProcessingState.completed) {
      Future.delayed(const Duration(milliseconds: 100), () {
        if (!_completionHandled) {
          _completionHandled = true;
          unawaited(_handleTrackCompletion());
        }
      });
    }
  }

  Future<void> _recoverHeaderAwarePlayback(
    AudioTrack track,
    Object originalError,
  ) async {
    if (!identical(track, currentTrack) || VpnRoute.blocked) return;
    // The original play Future may fail as well. Only this attempt may
    // resume after stopping; pause, a new load or a route stop cancels it.
    final recovery = Object();
    _cancelOpusWatch();
    _opusAttempt = recovery;
    bool current() => identical(recovery, _opusAttempt) &&
        identical(track, currentTrack) && !VpnRoute.blocked;
    _opusStatus('play failed', originalError);
    final resumePosition = _logicalPosition(_player.position);
    try {
      if (!_canRetryOpus(originalError)) {
        final failure = _opusFailure(originalError);
        final paused = pause();
        onOpusFailure?.call(failure);
        await paused;
        return;
      }
      await _player.stop();
      if (!current()) return;
      await _prepareOpusRange(track, track.url, retry: true);
      if (!current()) return;

      final absolutePosition = track.isSegmented
          ? track.toAbsolutePosition(resumePosition)
          : resumePosition;
      if (absolutePosition > Duration.zero) {
        await _player.seek(absolutePosition);
        if (!current()) return;
      }

      VpnRoute.requireOpen();
      await play();
    } catch (error) {
      if (!current()) return;
      _opusAttempt = null;
      _opusStatus('recovery failed', error);
      _opusRange?.retire();
      onOpusFailure?.call(_opusFailure(error));
      if (error is TimeoutException) await _player.stop();
    }
  }

  Future<void> pause() async {
    _cancelOpusWatch();
    _opusAttempt = null;
    _pauseGeneration++;
    await _player.pause();
    _updatePlaybackState();
    await _hapticsService.pause();
    await persistPlaybackPosition();
  }

  Future<void> stop() async {
    _loadedTrack = null;
    _cancelOpusWatch();
    _opusAttempt = null;
    _pauseGeneration++;
    await _player.stop();
    _updatePlaybackState();
    await _hapticsService.stop();
    await persistPlaybackPosition();
  }

  Future<void> seek(Duration position) async {
    // macOS specific: Reset completion flag when seeking to allow new completion detection
    if (Platform.isMacOS) {
      _completionHandled = false;
    }
    final track = currentTrack;
    final absolutePosition = track?.isSegmented == true
        ? track!.toAbsolutePosition(position)
        : (position < Duration.zero ? Duration.zero : position);
    await _player.seek(absolutePosition);
    _hapticsService.seek(absolutePosition);
    _updatePlaybackState();
    await persistPlaybackPosition();
  }

  Future<void> seekForward(Duration amount) async {
    final totalDuration = duration;
    if (totalDuration == null) return;
    final newPosition = position + amount;
    await seek(newPosition > totalDuration ? totalDuration : newPosition);
  }

  Future<void> seekBackward(Duration amount) async {
    final newPosition = position - amount;
    await seek(newPosition < Duration.zero ? Duration.zero : newPosition);
  }

  Future<void> skipToNext() async {
    if (_queue.isNotEmpty && _currentIndex < _queue.length - 1) {
      await _switchToIndexAndPlay(_currentIndex + 1);
    } else {
      // No next track available
      throw Exception('没有下一首可播放');
    }
  }

  Future<void> skipToPrevious() async {
    if (_queue.isNotEmpty && _currentIndex > 0) {
      await _switchToIndexAndPlay(_currentIndex - 1);
    } else {
      // No previous track available
      throw Exception('没有上一首可播放');
    }
  }

  Future<void> skipToIndex(int index) async {
    if (index >= 0 && index < _queue.length) {
      await _switchToIndexAndPlay(index);
    }
  }

  Future<void> _switchToIndexAndPlay(int index, {bool continuous = false}) async {
    final pauseGeneration = _pauseGeneration;
    final previousIndex = _currentIndex;
    _currentIndex = index;
    try {
      final track = _queue[index];
      await _loadTrack(track, continuous: continuous);
      if (pauseGeneration != _pauseGeneration || !identical(currentTrack, track)) return;
      if (continuous && _player.playing && _player.processingState == ProcessingState.ready) return;
      await play();
    } on PlayerInterruptedException {
      rethrow;
    } catch (_) {
      _currentIndex = previousIndex;
      rethrow;
    }
  }

  Future<void> removeTrackAt(int index) async {
    if (index < 0 || index >= _queue.length) return;

    final wasCurrent = index == _currentIndex;
    final currentTrackId = (_queue.isNotEmpty && _currentIndex < _queue.length)
        ? _queue[_currentIndex].id
        : null;

    _queue.removeAt(index);
    _queueController.add(List.from(_queue));

    if (_queue.isEmpty) {
      _currentIndex = 0;
      await stop();
      _currentTrackController.add(null);
      await _clearPlaybackSession();
      return;
    }

    if (wasCurrent) {
      if (_currentIndex >= _queue.length) {
        _currentIndex = _queue.length - 1;
      }
      await _loadTrack(_queue[_currentIndex]);
      await play();
      return;
    }

    if (currentTrackId != null) {
      final updatedIndex = _queue.indexWhere(
        (track) => track.id == currentTrackId,
      );
      if (updatedIndex != -1) {
        _currentIndex = updatedIndex;
      }
    }
    await persistPlaybackSession();
  }

  Future<void> moveTrack(int oldIndex, int newIndex) async {
    if (oldIndex < 0 || oldIndex >= _queue.length) return;

    if (newIndex < 0) {
      newIndex = 0;
    } else if (newIndex > _queue.length) {
      newIndex = _queue.length;
    }

    if (newIndex > oldIndex) {
      newIndex -= 1;
    }

    if (oldIndex == newIndex) return;

    final currentTrackId = (_queue.isNotEmpty && _currentIndex < _queue.length)
        ? _queue[_currentIndex].id
        : null;

    final track = _queue.removeAt(oldIndex);
    _queue.insert(newIndex, track);

    if (currentTrackId != null) {
      final updatedIndex = _queue.indexWhere(
        (element) => element.id == currentTrackId,
      );
      if (updatedIndex != -1) {
        _currentIndex = updatedIndex;
      }
    }

    _queueController.add(List.from(_queue));
    await persistPlaybackSession();
  }

  Future<Map<String, int>> appendTracks(List<AudioTrack> tracks) async {
    final indexMap = <String, int>{};
    if (tracks.isEmpty) return indexMap;

    if (_queue.isEmpty) {
      await updateQueue(tracks);
      for (var i = 0; i < _queue.length; i++) {
        indexMap[_queue[i].id] = i;
      }
      return indexMap;
    }

    final existingIndex = <String, int>{};
    for (var i = 0; i < _queue.length; i++) {
      existingIndex[_queue[i].id] = i;
    }

    bool changed = false;
    for (final track in tracks) {
      var entry = track;
      var existing = existingIndex[entry.id];
      if (existing != null && LocalFileUrl.isLocalFileUrl(track.url) &&
          track.workId != null && track.hash?.isNotEmpty == true) {
        // A restored online entry must not win over the file just verified
        // by Downloads or Favorites. Legacy native tracks lack a source key.
        final source = track.sourceKey ?? UnifiedSourceKind.asmrOne.id;
        final queued = _queue[existing];
        if (queued.workId != track.workId || queued.hash != track.hash ||
            (queued.sourceKey ?? UnifiedSourceKind.asmrOne.id) != source) {
          // Disambiguate the queue slot only; retain the logical track ID.
          entry = track.copyWith(
            id: 'offline:$source:${track.workId}:${track.id}',
            sourceTrackId: track.sourceTrackId ?? track.id,
          );
          existing = existingIndex[entry.id];
        }
        if (existing != null && _queue[existing].url != entry.url) {
          _queue[existing] = entry;
          changed = true;
        }
      }
      if (existing != null) {
        indexMap[track.id] = existing;
        continue;
      }

      _queue.add(entry);
      final newIndex = _queue.length - 1;
      existingIndex[entry.id] = newIndex;
      indexMap[track.id] = newIndex;
      changed = true;
    }

    if (changed) {
      _queueController.add(List.from(_queue));
      await persistPlaybackSession();
    }

    return indexMap;
  }

  void _checkpointPlaybackSession(Duration position) {
    if (_queue.isEmpty ||
        _isRestoringSession ||
        _isSwitchingTrack ||
        _sessionCompleted) {
      return;
    }

    final positionMs = position.inMilliseconds;
    if ((positionMs - _lastSessionPositionMs).abs() <
        _sessionCheckpointInterval.inMilliseconds) {
      return;
    }
    _lastSessionPositionMs = positionMs;
    unawaited(persistPlaybackPosition());
  }

  Future<void> persistPlaybackSession() {
    if (_queue.isEmpty ||
        _isRestoringSession ||
        _isSwitchingTrack ||
        _sessionCompleted) {
      return _sessionWrite;
    }

    final snapshot = PlaybackSessionSnapshot(
      queue: List<AudioTrack>.from(_queue),
      currentIndex: _currentIndex,
      position: position,
      ownerKey: _sessionOwnerKey ??= _currentSessionOwnerKey() ?? '',
    );
    if (snapshot.ownerKey.isEmpty) return _sessionWrite;
    _lastSessionPositionMs = snapshot.position.inMilliseconds;
    return _enqueueSessionWrite(() => _playbackSessionStore.save(snapshot));
  }

  Future<void> persistPlaybackPosition() {
    if (_queue.isEmpty || _isRestoringSession || _sessionCompleted) {
      return _sessionWrite;
    }
    final logicalPosition = position;
    _lastSessionPositionMs = logicalPosition.inMilliseconds;
    return _enqueueSessionWrite(
      () => _playbackSessionStore.savePosition(logicalPosition),
    );
  }

  Future<void> _clearPlaybackSession() {
    return _enqueueSessionWrite(_playbackSessionStore.clear);
  }

  Future<void> _enqueueSessionWrite(Future<void> Function() operation) {
    _sessionWrite = _sessionWrite.then((_) => operation()).catchError((error) {
      _log.captureOutput('[AudioSession] Failed to persist session: ${error.runtimeType}');
    });
    return _sessionWrite;
  }

  Future<void> restorePlaybackSession() async {
    final snapshot = await _playbackSessionStore.load();
    if (snapshot == null) return;
    final currentOwnerKey = _currentSessionOwnerKey();
    if (currentOwnerKey == null || snapshot.ownerKey != currentOwnerKey) {
      await _clearPlaybackSession();
      return;
    }

    _isRestoringSession = true;
    _sessionCompleted = false;
    _sessionOwnerKey = currentOwnerKey;
    try {
      _queue
        ..clear()
        ..addAll(snapshot.queue.map(_refreshStoredTrackCredentials));
      _currentIndex = snapshot.currentIndex;
      _queueController.add(List<AudioTrack>.from(_queue));
      _log.captureOutput(
        '[AudioSession] Loading restored source at index=$_currentIndex',
      );
      await _loadTrack(_queue[_currentIndex], emitCurrentTrack: false);

      var restoredPosition = snapshot.position;
      final trackDuration = duration;
      if (trackDuration != null &&
          trackDuration > Duration.zero &&
          restoredPosition >= trackDuration) {
        restoredPosition = trackDuration > const Duration(milliseconds: 1)
            ? trackDuration - const Duration(milliseconds: 1)
            : Duration.zero;
      }
      await seek(restoredPosition);
      _lastSessionPositionMs = restoredPosition.inMilliseconds;
      _updatePlaybackState();
      _currentTrackController.add(_queue[_currentIndex]);
      _log.captureOutput(
        '[AudioSession] Restored ${_queue.length} tracks at '
        'index=$_currentIndex position=${restoredPosition.inMilliseconds}ms',
      );
    } on PlayerInterruptedException {
      return;
    } catch (error) {
      _log.captureOutput('[AudioSession] Failed to restore session: ${error.runtimeType}');
      await clearQueue();
    } finally {
      _isRestoringSession = false;
    }
  }

  String? _currentSessionOwnerKey() {
    final host = StorageService.getString(
      'server_host',
    )?.trim().replaceFirst(RegExp(r'/+$'), '').toLowerCase();
    final userName = StorageService.getMap(
      'current_user',
    )?['name']?.toString().trim();
    if (host == null || host.isEmpty || userName == null || userName.isEmpty) {
      return null;
    }
    return '$host\n$userName';
  }

  AudioTrack _refreshStoredTrackCredentials(AudioTrack track) {
    return track.copyWith(
      url: _refreshStoredUrlToken(track.url) ?? track.url,
      artworkUrl: _refreshStoredUrlToken(track.artworkUrl),
      lyricUrl: _refreshStoredUrlToken(track.lyricUrl),
    );
  }

  String? _refreshStoredUrlToken(String? value) {
    if (value == null || value.isEmpty) return value;
    final token = StorageService.getString('auth_token');
    if (token == null || token.isEmpty) return value;

    final uri = AudioFileUrlResolver.httpUri(value);
    final server = AudioFileUrlResolver.serverUri(StorageService.getString('server_host'));
    if (uri == null) return value;
    if (uri.origin != server?.origin) {
      return AudioFileUrlResolver.withoutSessionToken(value, token);
    }
    if (!uri.queryParameters.containsKey('token')) {
      return value;
    }
    return uri
        .replace(queryParameters: {...uri.queryParametersAll, 'token': token})
        .toString();
  }

  // Getters and Streams
  Stream<PlayerState> get playerStateStream => _player.playerStateStream;
  Stream<Duration> get positionStream =>
      _player.positionStream.map(_logicalPosition);
  Stream<Duration?> get durationStream =>
      _player.durationStream.map(_logicalDuration);
  Stream<List<AudioTrack>> get queueStream => _queueController.stream;
  Stream<AudioTrack?> get currentTrackStream => _currentTrackController.stream;
  Stream<bool> get trackLoadingStream => _trackLoadingController.stream;

  Duration get position => _logicalPosition(_player.position);
  Duration? get duration => _logicalDuration(_player.duration);
  bool get playing => _player.playing;
  PlayerState get playerState => _player.playerState;

  AudioTrack? get currentTrack =>
      _queue.isNotEmpty && _currentIndex < _queue.length
      ? _queue[_currentIndex]
      : null;

  List<AudioTrack> get queue => List.unmodifiable(_queue);
  int get currentIndex => _currentIndex;

  bool get hasNext => _currentIndex < _queue.length - 1;
  bool get hasPrevious => _currentIndex > 0;

  // Audio settings
  Future<void> setRepeatMode(LoopMode mode) async {
    // Store the mode at app level
    _appLoopMode = mode;
    // Always keep the player's loop mode off to prevent single-track looping
    // We handle all repeat logic in the app layer via playerStateStream listener
    await _player.setLoopMode(LoopMode.off);
  }

  Future<void> setShuffleMode(bool enabled) async {
    await _player.setShuffleModeEnabled(enabled);
  }

  Future<void> setVolume(double volume) async {
    _userVolume = volume.clamp(0.0, 1.0).toDouble();
    await _applyOutputLevel();
  }

  Future<void> updateAudioGain(double decibels) async {
    _audioGainDecibels = AudioGainSettings.normalize(decibels);
    await _applyOutputLevel();
  }

  Future<void> _applyOutputLevel() async {
    final gainDecibels = _audioPassthroughEnabled
        ? AudioGainSettings.defaultDecibels
        : _audioGainDecibels;

    if (Platform.isAndroid) {
      final enhancer = _androidLoudnessEnhancer;
      if (enhancer != null) {
        await enhancer.setTargetGain(math.max(gainDecibels, 0));
        await enhancer.setEnabled(gainDecibels > 0);
      }
      final effectiveVolume = gainDecibels < 0
          ? _userVolume * AudioGainSettings.linearMultiplier(gainDecibels)
          : _userVolume;
      await _player.setVolume(effectiveVolume);
      return;
    }

    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      final effectiveVolume =
          _userVolume * AudioGainSettings.linearMultiplier(gainDecibels);
      await _player.setVolume(effectiveVolume);
      return;
    }

    // AVPlayer cannot boost above its native 1.0 ceiling, but attenuation is
    // reliable. Ignore positive values instead of pretending they work.
    final effectiveVolume =
        _userVolume *
        AudioGainSettings.linearMultiplier(math.min(gainDecibels, 0));
    await _player.setVolume(effectiveVolume);
  }

  Future<void> setSpeed(double speed) async {
    await _player.setSpeed(speed.clamp(0.5, 2.0));
  }

  // Privacy mode settings
  /// 更新防社死设置
  Future<void> updatePrivacySettings({
    required bool enabled,
    required bool blurCover,
    required bool maskTitle,
    required String customTitle,
  }) async {
    _privacyEnabled = enabled;
    _privacyBlurCover = blurCover;
    _privacyMaskTitle = maskTitle;
    _privacyCustomTitle = customTitle;

    // 如果当前有正在播放的音轨，立即更新媒体信息
    if (currentTrack != null) {
      await _updateMediaItem(
        currentTrack!,
        privacyEnabled: _privacyEnabled,
        blurCover: _privacyBlurCover,
        maskTitle: _privacyMaskTitle,
        customTitle: _privacyCustomTitle,
      );
    }
  }

  Future<void> updateHapticsSettings({
    required bool enabled,
    required double intensity,
  }) async {
    _hapticsEnabled = enabled;
    _hapticsIntensity = intensity.clamp(0.2, 1.0);
    await _hapticsService.updateSettings(
      enabled: _hapticsEnabled,
      intensity: _hapticsIntensity,
    );
  }

  /// 更新下一首预加载阈值，null 表示关闭预加载。
  void updatePreloadThreshold(Duration? threshold) {
    if (threshold != null && threshold < Duration.zero) {
      threshold = Duration.zero;
    }
    _preloadThreshold = threshold;
    if (threshold == null) {
      _log.captureOutput('[Audio] 预加载下一首已关闭');
    } else {
      _log.captureOutput('[Audio] 预加载阈值已更新: ${threshold.inSeconds} 秒');
    }
  }

  // Cleanup
  Future<void> dispose() async {
    _loadGeneration++;
    _opusRange?.retire();
    _cancelOpusWatch();
    _opusAttempt = null;
    await persistPlaybackPosition();
    _completionCheckTimer?.cancel();
    await _hapticsService.stop();
    await _cleanupTempPlaybackFile();
    await _queueController.close();
    await _currentTrackController.close();
    await _trackEndController.close();
    await _player.dispose();
  }

  Future<void> _prepareHapticsForDownloadedFile(
    AudioTrack track, {
    required String downloadPath,
    String? analysisPath,
  }) async {
    if (!await _isInDownloadDirectory(downloadPath)) {
      _log.captureOutput('[Audio] Haptics analysis skipped');
      await _hapticsService.skipForTrack(track);
      return;
    }

    final resolvedAnalysisPath = analysisPath ?? downloadPath;
    if (!p.equals(
      p.normalize(resolvedAnalysisPath),
      p.normalize(downloadPath),
    )) {
      _log.captureOutput('[Audio] Analyzing playback copy');
    }

    await _hapticsService.prepareForTrack(
      track.copyWith(sourcePath: resolvedAnalysisPath),
    );
  }

  Future<bool> _isInDownloadDirectory(String filePath) async {
    try {
      final downloadDir = await DownloadPathService.getDownloadDirectory();
      final root = p.normalize(downloadDir.path);
      final path = p.normalize(filePath);

      if (p.equals(path, root)) return true;
      return p.isWithin(root, path);
    } catch (e) {
      _log.captureOutput('[Audio] 检查下载目录失败: ${e.runtimeType}');
      return false;
    }
  }

  Future<void> _cleanupTempPlaybackFile() async {
    if (_tempPlaybackFilePath == null) return;
    try {
      final tempFile = File(_tempPlaybackFilePath!);
      if (await tempFile.exists()) {
        await tempFile.delete();
        _log.captureOutput('[Audio] Removed temporary audio');
      }
    } catch (e) {
      _log.captureOutput('[Audio] 删除临时音频文件失败: ${e.runtimeType}');
    } finally {
      _tempPlaybackFilePath = null;
    }
  }

  Future<String?> _prepareLocalPlaybackPath(String originalPath) async {
    final lowerPath = originalPath.toLowerCase();
    final shouldInspect =
        lowerPath.endsWith('.wav') ||
        lowerPath.endsWith('.flac') ||
        lowerPath.endsWith('.m4a') ||
        lowerPath.endsWith('.aac') ||
        lowerPath.endsWith('.ogg') ||
        lowerPath.endsWith('.opus') ||
        lowerPath.endsWith('.mp3');

    if (!shouldInspect) {
      return null;
    }

    final file = File(originalPath);
    final directory = file.parent;
    final baseName = p.basenameWithoutExtension(originalPath);
    final ext = p.extension(originalPath);

    // 检查文件名是否包含非 ASCII 字符（可能导致 MPV 崩溃）
    final hasNonAscii = baseName.codeUnits.any((c) => c > 127);

    // 检查是否有同名字幕文件
    bool hasLyricFile = false;
    for (final lyricExt in _lyricExtensions) {
      final lyricPath = p.join(directory.path, '$baseName$lyricExt');
      final lyricFile = File(lyricPath);
      if (await lyricFile.exists()) {
        hasLyricFile = true;
        _log.captureOutput('[Audio] Matching subtitle detected');
        break;
      }
    }

    // 如果有非 ASCII 字符或同名字幕文件，复制到临时目录使用纯 ASCII 文件名
    if (hasNonAscii || hasLyricFile) {
      final reason = hasNonAscii ? '文件名含非ASCII字符' : '存在同名字幕文件';
      _log.captureOutput('[Audio] $reason，需要使用临时文件');

      final tempDir = await _getTempAudioDirectory();
      // 使用纯 ASCII 文件名：时间戳 + 简单哈希
      final hash = originalPath.hashCode.abs().toRadixString(16);
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final newName = 'audio_${timestamp}_$hash$ext';
      final tempPath = p.join(tempDir.path, newName);

      try {
        await file.copy(tempPath);
        _tempPlaybackFilePath = tempPath;
        _log.captureOutput('[Audio] Created temporary audio');
        return tempPath;
      } catch (e) {
        _log.captureOutput('[Audio] 复制文件失败: ${e.runtimeType}');
        return null;
      }
    }

    return null;
  }

  /// AVFoundation may reject the historical hash-based `.audio` cache because
  /// it has no media extension. Keep that cache format for compatibility, but
  /// give Darwin a temporary copy with the track's real extension.
  Future<String?> _prepareCachedPlaybackPath(
    String originalPath,
    AudioTrack track,
  ) async {
    if (!(Platform.isIOS || Platform.isMacOS) ||
        !originalPath.toLowerCase().endsWith('.audio')) {
      return null;
    }

    final file = File(originalPath);
    if (!await file.exists()) return null;

    final extension = _audioExtensionForTrack(track);
    final tempDir = await _getTempAudioDirectory();
    final hash = originalPath.hashCode.abs().toRadixString(16);
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final tempPath = p.join(
      tempDir.path,
      'cached_audio_${timestamp}_$hash$extension',
    );

    try {
      await file.copy(tempPath);
      _tempPlaybackFilePath = tempPath;
      _log.captureOutput('[Audio] Created cache playback copy');
      return tempPath;
    } catch (error) {
      _log.captureOutput('[Audio] 创建缓存播放副本失败: ${error.runtimeType}');
      return null;
    }
  }

  Future<bool> _tryPlayCachedAudio(String cachePath, AudioTrack track) async {
    try {
      final playbackPath = await _prepareCachedPlaybackPath(cachePath, track);
      await _player.setFilePath(playbackPath ?? cachePath);
      await _prepareHapticsForDownloadedFile(
        track,
        downloadPath: cachePath,
        analysisPath: playbackPath,
      );
      _log.captureOutput('[Audio] Playing cached audio');
      return true;
    } catch (error) {
      _log.captureOutput('[Audio] 缓存文件无法播放，清除后回退到远程流: ${error.runtimeType}');
      try {
        final hash = track.hash;
        if (hash != null && hash.isNotEmpty) {
          await CacheService.invalidateAudioCache(hash);
        }
      } catch (invalidateError) {
        _log.captureOutput('[Audio] 清除失效音频缓存失败: ${invalidateError.runtimeType}');
      }
      await _cleanupTempPlaybackFile();
      return false;
    }
  }

  String _audioExtensionForTrack(AudioTrack track) {
    final candidates = <String>[track.title];
    final uri = Uri.tryParse(track.url);
    if (uri != null && uri.path.isNotEmpty) {
      candidates.add(uri.path);
    }

    for (final candidate in candidates) {
      final extension = p.extension(candidate).toLowerCase();
      if (_audioExtensions.contains(extension)) return extension;
    }
    return '.mp3';
  }

  String? _remoteAudioUrlForHash(String hash) {
    final host = StorageService.getString('server_host')
        ?.trim()
        .replaceFirst(RegExp(r'/+$'), '');
    if (host == null || host.isEmpty) return null;

    return AudioFileUrlResolver.mediaUrl(
      '/api/media/stream/$hash',
      host,
      StorageService.getString('auth_token') ?? '',
    );
  }

  Future<Directory> _getTempAudioDirectory() async {
    if (_tempAudioDirectory != null) return _tempAudioDirectory!;
    final dir = Directory(
      p.join(Directory.systemTemp.path, 'kikoflu_audio_temp'),
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _tempAudioDirectory = dir;
    return dir;
  }
}

// Custom AudioHandler for system integration
class _AudioPlayerHandler extends BaseAudioHandler with SeekHandler {
  final AudioPlayerService _service;

  _AudioPlayerHandler(this._service);

  @override
  Future<void> play() => _service.play();

  @override
  Future<void> pause() async {
    await _service.pause();
    // 系统通知栏/锁屏暂停时也要立即落盘历史
    PlaybackHistoryService.instance.onPaused();
  }

  @override
  Future<void> stop() async {
    await _service.stop();
    // 系统通知栏停止时立即落盘历史
    PlaybackHistoryService.instance.onStopped();
  }

  @override
  Future<void> onTaskRemoved() async {
    await stop();
  }

  @override
  Future<void> seek(Duration position) async {
    await _service.seek(position);
    // 系统通知栏/锁屏 seek 时立即落盘历史
    PlaybackHistoryService.instance.onSeekCommitted(position);
  }

  @override
  Future<void> skipToNext() async {
    if (!_service.hasNext) return;
    await _service.skipToNext();
  }

  @override
  Future<void> skipToPrevious() async {
    if (!_service.hasPrevious) return;
    await _service.skipToPrevious();
  }
}
