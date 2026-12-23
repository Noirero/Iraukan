import 'dart:async';
import 'dart:io' show Platform, SocketException;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart' show CancelToken, DioException, DioExceptionType;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:just_audio/just_audio.dart' show PlayerInterruptedException;
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/app_localizations.dart';
import '../models/audio_tap_playlist_mode.dart';
import '../models/audio_track.dart';
import '../models/download_task.dart';
import '../models/local_work_mark.dart';
import '../models/work.dart';
import '../providers/audio_provider.dart';
import '../providers/auth_provider.dart';
import '../providers/local_work_marks_provider.dart';
import '../providers/recommendation_provider.dart';
import '../sources/catalog_filter.dart';
import '../providers/subtitle_controller_provider.dart';
import '../providers/work_detail_display_provider.dart';
import '../services/audio_file_url_resolver.dart';
import '../services/audio_player_service.dart' show OpusFailure;
import '../services/download_service.dart';
import '../services/history_database.dart';
import '../services/kikoeru_api_service.dart' show KikoeruApiException;
import '../services/source_subtitle_service.dart';
import '../services/track_playback_progress_store.dart';
import '../services/vpn_controller.dart';
import '../services/vpn_route.dart';
import '../sources/ero_voice_source_adapter.dart';
import '../sources/hentai_asmr_source_adapter.dart';
import '../sources/japanese_asmr_source_adapter.dart';
import '../sources/unified_source_models.dart';
import '../sources/unified_source_preferences.dart';
import '../sources/unified_source_provider.dart';
import '../sources/unified_source_registry.dart';
import '../utils/local_file_url.dart';
import '../utils/source_request_headers.dart';
import '../widgets/extension_detail_header.dart';
import '../widgets/extension_detail_metadata.dart';
import '../widgets/detail_appearance_menu.dart';
import '../widgets/global_audio_player_wrapper.dart';
import '../widgets/review_progress_dialog.dart';
import '../widgets/unified_resource_files.dart';
import '../widgets/unified_work_library_actions.dart';
import 'ero_voice_browser.dart';
import 'work_detail_screen.dart';

final sourceSubtitleServiceProvider = Provider((ref) => SourceSubtitleService.instance);

// A language preference, a catalog flag and a successful Info request are
// not transcripts. Stop at the first real match, independently of playback.
final _netSubtitle = FutureProvider.autoDispose.family<({String? language})?, ResolvedSourceTracks>(
  (ref, resolved) async {
    final service = ref.watch(sourceSubtitleServiceProvider);
    final cancel = CancelToken();
    ref.onDispose(cancel.cancel);
    final seen = <String>{};
    final deadline = Timer(const Duration(seconds: 8), cancel.cancel);
    try {
      for (final entry in resolved.trackIndices.entries) {
        final track = resolved.tracks[entry.value];
        if (cancel.isCancelled) break;
        if (track.sourceTrackId == null || !seen.add(track.sourceTrackId!)) continue;
        final transcript = await service.load(track, cancelToken: cancel);
        if (transcript != null && transcript.lyrics.isNotEmpty) {
          return (language: entry.key['declaredSubtitleLanguage'] as String?);
        }
      }
      return null;
    } finally {
      deadline.cancel();
    }
  },
);

class UnifiedWorkDetailScreen extends ConsumerStatefulWidget {
  final Work work;
  final UnifiedSourceKind? historySource;

  final bool chooseDownloads;
  const UnifiedWorkDetailScreen({super.key, required this.work, this.historySource, this.chooseDownloads = false});

  @override
  ConsumerState<UnifiedWorkDetailScreen> createState() => _UnifiedWorkDetailScreenState();
}

class _UnifiedWorkDetailScreenState extends ConsumerState<UnifiedWorkDetailScreen> {
  UnifiedWorkBundle? _hydratedBundle;
  UnifiedSourceRef? _source;
  Work? _detail;
  ResolvedSourceTracks? _resolved;
  ResolvedSourceTracks? _downloadList;
  Map<String, String> _offline = const {};
  ProviderSubscription<AsyncValue<Map<String, String>>>? _offlineSubscription;
  StreamSubscription<ConnectivityResult>? _connectivity;
  bool _localOnly = false;
  String? _fileFailure;
  HentaiDetailDenied? _reader;
  final _resources = GlobalKey();
  late final AppLifecycleListener _lifecycle;
  List<AudioTrack> get _tracks => _resolved?.tracks ?? const [];
  bool get _readerDownloadsOnly =>
      _resolved?.source.source == UnifiedSourceKind.hentaiAsmr &&
      _resolved?.detail?.children?.firstOrNull?.type == 'download';
  UnifiedSourceKind? _preferredSource;
  bool _fromHistory = false;
  bool _restoring = true;
  late bool _chooseDownloads = widget.chooseDownloads;
  bool _loadingDetail = false;
  bool _loadingTracks = false;
  bool _detailError = false;
  bool _trackError = false;
  int _generation = 0;
  int _progressRequest = 0;
  int _playRequest = 0;
  Map<String, TrackPlaybackProgress> _progress = const {};
  late final StreamSubscription<String> _progressSubscription;
  final _store = TrackPlaybackProgressStore.instance;
  bool _active(int generation) => mounted && generation == _generation;
  bool get _id => Localizations.localeOf(context).languageCode == 'id';
  String _text(String id, String en) => _id ? id : en;

  UnifiedWorkBundle? get _bundle =>
      _hydratedBundle ??
      UnifiedSourceRegistry.instance.bundleForWork(widget.work) ??
      UnifiedSourceRegistry.instance.ensureFromWork(widget.work, origin: widget.historySource);

  UnifiedSourceKind? _manualSource(UnifiedWorkBundle bundle) {
    final preferred = _preferredSource;
    if (preferred == null) return null;
    return _fromHistory ||
            ref.read(unifiedSourceServiceProvider).availableForPlayback(bundle, preferred)
        ? preferred
        : null;
  }

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: () {
      _checkDisk();
      _checkRoute();
    });
    if (Platform.isAndroid || Platform.isIOS) {
      _connectivity = Connectivity().onConnectivityChanged.listen((_) => _checkRoute());
      VpnController.instance.addListener(_checkRoute);
    }
    _progressSubscription = _store.changes.listen((identity) {
      if (_tracks.any((track) => _store.identityFor(track) == identity)) {
        unawaited(_reloadProgress(_generation));
      }
    });
    _restorePreferenceAndLoad();
  }

  @override
  void didUpdateWidget(UnifiedWorkDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.work != oldWidget.work || widget.historySource != oldWidget.historySource) {
      _chooseDownloads = widget.chooseDownloads;
      _hydratedBundle = null;
      _preferredSource = null;
      _fromHistory = false;
      _restorePreferenceAndLoad();
    }
  }

  @override
  void dispose() {
    _reader?.cancel();
    VpnController.instance.removeListener(_checkRoute);
    _connectivity?.cancel();
    _lifecycle.dispose();
    _progressSubscription.cancel();
    super.dispose();
  }

  void _switchTo(UnifiedSourceRef? source) {
    _reader?.cancel();
    _reader = null;
    _offlineSubscription?.close();
    _offlineSubscription = null;
    _downloadList = null;
    _localOnly = false;
    _fileFailure = null;
    _offline = const {};
    _source = source;
    _detail = source == null ? null : UnifiedSourceRegistry.instance.cachedDetail(widget.work.id, source);
    _resolved = null;
    _progress = const {};
    _detailError = _trackError = false;
    _loadingDetail = _loadingTracks = false;
    if (source != null && source.source.canDownload) {
      final disk = unifiedOfflineProvider((widget.work.id, source.source));
      final only = source.source.isDownloadOnly;
      _offline = ref.read(disk).valueOrNull ?? const {};
      _offlineSubscription = ref.listenManual(disk, (_, next) {
        if (!mounted || _source != source || !next.hasValue || next.isLoading) return;
        setState(() {
          _offline = next.requireValue;
          if (only || _localOnly) _updateLocalFiles();
        });
        if ((only || _localOnly) && _tracks.isNotEmpty) unawaited(_reloadProgress(_generation));
      });
      if (only) _updateLocalFiles();
    }
  }

  void _checkDisk() {
    if (mounted && _offlineSubscription != null) {
      ref.invalidate(unifiedOfflineProvider((widget.work.id, _source!.source)));
    }
  }

  Future<bool> _offlineRoute() async {
    if (VpnRoute.blocked) return true;
    if (!Platform.isAndroid && !Platform.isIOS) return false;
    try {
      final connection = await Connectivity().checkConnectivity();
      return VpnRoute.blocked || connection == ConnectivityResult.none;
    } on Exception {
      return VpnRoute.blocked;
    }
  }

  Future<void> _checkRoute() async {
    final source = _source;
    if (source == null || (source.source != UnifiedSourceKind.asmrOne && !_hasChapters(source))) return;
    final generation = _generation;
    final offline = await _offlineRoute();
    if (_active(generation) && offline != _localOnly) await _refresh();
  }

  bool _hasChapters(UnifiedSourceRef source) => source.source.canDownload && source.source.canPlay &&
      ref.read(unifiedDownloadsProvider).tasks.any((task) =>
          task.workId == widget.work.id && task.status == DownloadStatus.completed &&
          task.chapters?['source'] == source.source.id && task.chapters?['work'] == source.localId);

  void _showResources() {
    final target = _resources.currentContext;
    if (target != null) {
      Scrollable.ensureVisible(target, duration: const Duration(milliseconds: 250));
    }
  }

  void _updateLocalFiles() {
    final list =
        _downloadList ??
        ResolvedSourceTracks(source: _source!, files: const [], usedFallback: false);
    _resolved = UnifiedFiles(
      list,
      widget.work,
      ref.read(unifiedDownloadsProvider),
      ref.read(authProvider).host,
      offline: _offline,
    ).localAudio();
    if (_localOnly) _trackError = _tracks.isEmpty;
  }

  static const _localTimeout = Duration(seconds: 5);

  Future<T> _bounded<T>(UnifiedSourceKind? source, Future<T> request,
      {Duration limit = extensionLoadTimeout}) =>
      source == null || source == UnifiedSourceKind.asmrOne
          ? request
          : request.timeout(limit);

  Future<void> _restorePreferenceAndLoad() async {
    final generation = ++_generation;
    final history = widget.historySource;
    _restoring = true;
    // Paint the tapped row while saved mirrors and the preferred source load.
    // A preview must never steer automatic playback or override history.
    final catalog = UnifiedSourceRegistry.instance.catalogBundle(widget.work);
    final preview = history == null
        ? catalog?.sources.firstOrNull
        : catalog?.sources.where((s) => s.source == history).firstOrNull;
    final origin = history ?? preview?.source ?? UnifiedSourceRegistry.sourceForUrl(widget.work.sourceUrl);
    setState(() => _switchTo(preview?.source == UnifiedSourceKind.asmrOne ? null : preview));
    try {
      final service = ref.read(unifiedSourceServiceProvider);
      final bundle = await _bounded(origin, service.hydrateWork(widget.work, origin: history),
          limit: _localTimeout);
      if (!_active(generation)) return;
      final preferred = history ?? await _bounded(origin, UnifiedSourcePreferences.loadPreferredSource(),
          limit: _localTimeout);
      if (!_active(generation)) return;
      _hydratedBundle = bundle;
      _preferredSource = preferred;
      _fromHistory = history != null;
      _restoring = false;
    } catch (_) {
      if (_active(generation)) setState(() => _trackError = true);
      return;
    }
    await _loadContent(initial: true);
  }

  Future<void> _loadContent({
    UnifiedSourceKind? filesOnly,
    bool initial = false,
    bool retryFiles = false,
  }) async {
    if (_restoring) return _restorePreferenceAndLoad();
    _reader?.cancel();
    _reader = null;
    // Hydration and the first load belong to the same navigation, including
    // a source picker opened before the saved preference arrived.
    final generation = initial ? _generation : ++_generation;
    final bundle = _bundle;
    if (bundle == null || bundle.sources.isEmpty) {
      setState(() => _trackError = true);
      return;
    }
    final manual = filesOnly ?? _manualSource(bundle);
    final target = manual == null
        ? (!initial && _source?.source.canPlay == true ? _source : null) ??
              bundle.playableSources.firstOrNull ??
              bundle.sources.first
        : bundle.sources.where((s) => s.source == manual).firstOrNull;
    final keepDetail = retryFiles && target == _source && _detail != null && !_loadingDetail && !_detailError &&
        target?.source != UnifiedSourceKind.hentaiAsmr;
    setState(() {
      if (_source != target) _switchTo(target);
      if (target?.source == UnifiedSourceKind.eroVoice && _downloadList != null) {
        _downloadList = null;
        _updateLocalFiles();
      }
      _fileFailure = null;
      _detailError = _trackError = false;
      _loadingTracks = target != null;
      _loadingDetail = _loadingTracks && !keepDetail;
      if (target == null) _trackError = true;
    });
    if (target == null) return;
    if (target.source == UnifiedSourceKind.asmrOne || _hasChapters(target) || _localOnly) {
      final bool offline;
      try {
        offline = await _bounded(target.source, _offlineRoute(), limit: _localTimeout);
      } on TimeoutException {
        if (_active(generation)) {
          setState(() {
            _loadingTracks = _loadingDetail = false;
            _trackError = true;
            _fileFailure = _text('Pemeriksaan jaringan kehabisan waktu.', 'Network check timed out.');
          });
        }
        return;
      }
      if (!_active(generation)) return;
      if (offline || _localOnly) {
        setState(() {
          _localOnly = offline;
          _resolved = null;
          if (offline) {
            _loadingTracks = _loadingDetail = false;
            _updateLocalFiles();
          }
        });
        if (offline) {
          if (_tracks.isNotEmpty) await _reloadProgress(generation);
          return;
        }
      }
    }
    await Future.wait([
      if (!keepDetail && target.source != UnifiedSourceKind.hentaiAsmr) _loadDetail(generation, target),
      _loadFiles(generation, target, manual),
    ]);
  }

  // A merged search result may borrow a cover or duration from a mirror.
  // Only use the active source's catalog fields as detail fallbacks.
  Work _catalog(UnifiedSourceRef source) {
    final work = widget.work;
    final single = _bundle?.sources.length == 1;
    final same = work.sourceUrl == source.detailUrl || (single && work.sourceUrl == null);
    final current = same && source.source != UnifiedSourceKind.asmrOne &&
        UnifiedSourceRegistry.instance.isCatalogRow(work);
    // Old JapaneseASMR history can contain raw page text in tags and
    // descriptions. Only the current parser can establish these credits.
    if (single &&
        same &&
        source.source != UnifiedSourceKind.japaneseAsmr &&
        source.source != UnifiedSourceKind.eroVoice) {
      return work.copyWith(
        sourceUrl: source.detailUrl,
        sourceId: work.sourceId ?? source.canonicalId,
      );
    }
    return Work(
      id: work.id,
      title: current ? work.title : source.title ?? (same ? work.title : work.sourceId ?? source.source.label),
      name: source.circle ?? (same ? work.name : null),
      vas: current ? work.vas : null,
      tags: current ? work.tags : null,
      rateAverage: current ? work.rateAverage : null,
      release: current ? work.release : null,
      duration: source.durationSeconds,
      images: source.coverUrl != null ? [source.coverUrl!] : (single && same ? work.images : null),
      sourceId: work.sourceId ?? source.canonicalId,
      sourceUrl: source.detailUrl,
    );
  }

  Future<void> _loadDetail(int generation, UnifiedSourceRef source) async {
    final catalog = _catalog(source);
    try {
      final service = ref.read(unifiedSourceServiceProvider);
      final detail = await _bounded(source.source, service.resolveDetail(
        catalog,
        preferredSource: source.source,
        allowFallback: false,
        alreadyHydrated: _hydratedBundle != null && source.source != UnifiedSourceKind.asmrOne,
      ));
      if (!_active(generation) || _source != source) return;
      setState(() {
        _detailError = identical(detail, catalog) ||
            (source.source != UnifiedSourceKind.asmrOne && detail.sourceUrl != source.detailUrl);
        if (!_detailError) {
          final previous = _detail ?? catalog;
          final fromPage =
              source.source == UnifiedSourceKind.japaneseAsmr ||
              source.source == UnifiedSourceKind.asmrHentaiNet ||
              source.source == UnifiedSourceKind.eroVoice;
          _detail = detail.copyWith(
            name: detail.name ?? previous.name,
            release: detail.release ?? previous.release,
            duration: detail.duration ?? previous.duration,
            vas: detail.vas ?? (fromPage ? catalog.vas : previous.vas),
            tags: detail.tags ?? (fromPage ? catalog.tags : previous.tags),
            rateAverage: source.source == UnifiedSourceKind.asmrOne ? detail.rateAverage :
                detail.rateAverage ?? catalog.rateAverage,
            description: switch (source.source) {
              UnifiedSourceKind.asmrOne => detail.description ?? previous.description,
              _ => detail.description,
            },
            images: detail.images ?? previous.images,
          );
          UnifiedSourceRegistry.instance.rememberDetail(source, _detail!);
        }
        _loadingDetail = false;
      });
    } catch (_) {
      if (!_active(generation) || _source != source) return;
      setState(() {
        _detailError = true;
        _loadingDetail = false;
      });
    }
  }

  Future<void> _readPublicDetail(HentaiDetailDenied offer) async {
    if (_reader != offer || _loadingTracks || _source != offer.source) return;
    final generation = ++_generation;
    setState(() {
      _trackError = false;
      _fileFailure = null;
      _loadingTracks = _loadingDetail = true;
    });
    await _loadFiles(generation, offer.source, offer.source.source, reader: offer);
  }

  Future<void> _loadFiles(
    int generation,
    UnifiedSourceRef target,
    UnifiedSourceKind? manual, {
    HentaiDetailDenied? reader,
  }) async {
    final service = ref.read(unifiedSourceServiceProvider);
    final hentai = target.source == UnifiedSourceKind.hentaiAsmr;
    ResolvedSourceTracks? result;
    Object? failure;
    var expired = false;
    try {
      if (target.source.isDownloadOnly) {
        final downloads = await _bounded(target.source, service.resolveDownloads(
          widget.work,
          alreadyHydrated: _hydratedBundle != null,
          preferredSource: target.source,
          allowFallback: false,
        ));
        result = ResolvedSourceTracks(
          source: downloads.source,
          files: downloads.files,
          usedFallback: false,
        );
      } else {
        final auth = ref.read(authProvider);
        final request = service.resolveTracks(
          widget.work,
          alreadyHydrated: _hydratedBundle != null && target.source != UnifiedSourceKind.asmrOne,
          preferredSource: manual,
          allowFallback: manual == null,
          reader: reader,
          reportFailureFor: hentai && manual == null ? target.source : null,
          isCurrent: target.source == UnifiedSourceKind.asmrOne ? null : () => !expired && _active(generation),
          host: auth.host ?? '',
          token: auth.token ?? '',
        );
        // The public reader already owns its deadline and diagnostic stages.
        result = reader == null ? await _bounded(target.source, request) : await request;
      }
    } on SourcePlaybackUnavailableException catch (error) {
      failure = error.lastError;
      // Keep real bonus files even if no audio URL survived validation.
      if (_resolved == null || error.resources?.detail != null) result = error.resources;
    } catch (error) {
      expired = error is TimeoutException;
      if (target.source != UnifiedSourceKind.asmrOne) failure = error;
      // Keep the current source's last readable tree on a failed refresh.
    }
    if (!_active(generation)) return;
    // A retry can use a newer catalog permalink than the one on screen.
    final denied = hentai && reader == null && result == null &&
        (failure is HentaiDetailDenied || (failure is DioException && failure.response?.statusCode == 403));
    final offer = denied && failure is HentaiDetailDenied && failure.matches(service.registry.bundleForWork(widget.work))
        ? failure
        : null;
    final source = result?.source ?? offer?.source ?? target;
    final changed = source != target;
    final direct = source.source == UnifiedSourceKind.hentaiAsmr;
    final cause = failure is KikoeruApiException ? failure.originalError : failure;
    setState(() {
      if (changed) {
        _switchTo(source);
        _loadingDetail = true;
      }
      if (source.source == UnifiedSourceKind.eroVoice) {
        _downloadList = result;
        _updateLocalFiles();
      } else if (result != null) {
        _resolved = result;
      }
      _loadingTracks = false;
      _trackError = result == null || (source.source.canPlay && _tracks.isEmpty && !_readerDownloadsOnly);
      // A VPN interface can still be present when the transport has gone.
      if (source.source == UnifiedSourceKind.asmrOne && result == null &&
          (VpnRoute.blocked || cause is SocketException ||
              (cause is DioException && cause.response == null))) {
        _localOnly = true;
        _updateLocalFiles();
      }
      if (direct) {
        _loadingDetail = false;
        _reader = null;
        if (result?.detail case final detail?) {
          _detail = detail;
          UnifiedSourceRegistry.instance.rememberDetail(source, detail);
        }
        if (_trackError && (denied || manual != null || _bundle?.playableSources.length == 1)) {
          _resolved = null;
          _reader = offer;
          _fileFailure = _directMessage(failure, reader: reader);
        }
      }
      if (reader == null && source.source != UnifiedSourceKind.asmrOne && result == null) {
        if (_timedOut(failure)) {
          _fileFailure = _tracks.isEmpty || source.source.isDownloadOnly
              ? _text('Waktu memuat file habis.', 'Loading files timed out.')
              : _text('Waktu memuat file habis. Menampilkan daftar sebelumnya.',
                  'Loading files timed out. Showing the previous list.');
        } else if (!direct && _tracks.isEmpty && (failure is SocketException || failure is DioException)) {
          _fileFailure = _text('Daftar file gagal dimuat.', 'Could not load files.');
        }
      }
      if (result == null && _resolved == null && _hasChapters(source)) {
        _localOnly = true;
        _updateLocalFiles();
      }
    });
    await Future.wait([
      if (direct ? result != null && result.detail == null : changed) _loadDetail(generation, source),
      if (_tracks.isNotEmpty) _reloadProgress(generation),
    ]);
  }

  bool _timedOut(Object? error) => switch (error) {
    TimeoutException() || DioException(type: DioExceptionType.connectionTimeout ||
        DioExceptionType.receiveTimeout || DioExceptionType.sendTimeout) => true,
    _ => false,
  };

  String _readerMessage(HentaiDetailDenied reader, Object? error) {
    final status = reader.status;
    final reason = switch (reader.stage) {
      HentaiReaderStage.target => _text(
        'Sumber atau tautan karya tidak dapat dikonfirmasi.',
        'Could not confirm the source or work link.',
      ),
      _ when reader.stage == HentaiReaderStage.redirect || (status != null && status >= 300 && status < 400) =>
        _text('Pengalihan Jina diblokir.', 'Jina redirect blocked.'),
      _ when status == 401 || status == 403 => _text('Jina menolak akses.', 'Jina denied access.'),
      _ when status == 429 => _text('Batas permintaan Jina tercapai.', 'Jina rate limit reached.'),
      _ when status != null && status != 200 =>
        _text('Respons HTTP Jina ditolak.', 'Unexpected HTTP response from Jina.'),
      HentaiReaderStage.request || HentaiReaderStage.body => switch (error) {
        _ when _timedOut(error) =>
          _text('Koneksi ke Jina gagal: waktu habis.', 'The connection to Jina timed out.'),
        DioException(type: DioExceptionType.cancel) =>
          _text('Permintaan Jina dibatalkan.', 'Jina request cancelled.'),
        _ => _text(
          'Koneksi ke Jina gagal. Periksa jaringan dan VPN.',
          'Could not connect to Jina. Check the network and VPN.',
        ),
      },
      HentaiReaderStage.size || HentaiReaderStage.markup =>
        _text('Respons Jina melebihi batas.', 'The Jina response exceeds the limit.'),
      HentaiReaderStage.document when error is HentaiAsmrChallenge => _text(
        'Jina menampilkan halaman verifikasi atau login.',
        'Jina returned a verification or login page.',
      ),
      HentaiReaderStage.mime || HentaiReaderStage.empty || HentaiReaderStage.encoding ||
          HentaiReaderStage.document =>
        _text('Respons Jina kosong atau tidak terbaca.', 'Empty or unreadable Jina response.'),
      HentaiReaderStage.origin || HentaiReaderStage.canonical || HentaiReaderStage.metadata ||
          HentaiReaderStage.identity || HentaiReaderStage.article =>
        _text('Identitas karya tidak dapat diverifikasi.', 'Could not verify the work identity.'),
      HentaiReaderStage.cdn => _text('Tautan audio tidak valid.', 'Invalid audio link.'),
      HentaiReaderStage.playlist => _text(
        'Playlist atau tautan unduhan tidak dapat diverifikasi.',
        'Could not verify a playlist or download link.',
      ),
      HentaiReaderStage.playback =>
        _text('Audio tidak dapat disiapkan.', 'Could not prepare audio.'),
      _ => _text('Daftar audio tidak lengkap atau tidak valid.', 'Incomplete or invalid audio list.'),
    };
    final http = status == null ? '' : 'HTTP $status · ';
    final stage = reader.stage.name;
    final structure = reader.structure;
    return '$reason\nJina · $http${_text('Tahap', 'Stage')}: $stage · '
        '${_text('Track valid', 'Valid tracks')}: ${reader.validTracks} · '
        '${_text('URL valid', 'Valid URLs')}: ${reader.validUrls}.'
        '${structure == null ? '' : _readerStructure(structure)}';
  }

  String _readerStructure(HentaiReaderStructure s) {
    String count(int n) => n >= 100 ? '100+' : '$n';
    final id = switch (s.postArticles) {
      0 => '0',
      1 => s.validId ? _text('format sesuai', 'valid format') : _text('format salah', 'malformed'),
      _ => '2+',
    };
    final body = switch (s.bodyIds) {
      0 => '0',
      1 when !s.validId => '1',
      1 => s.bodyMatches ? _text('cocok', 'match') : _text('berbeda', 'mismatch'),
      _ => '2+',
    };
    final hints = [
      if (s.ogUrl) 'OG',
      if (s.classMatches) _text('kelas cocok', 'class match'),
      if (s.bodyIds == 0 && s.rawPostId) _text('teks postid', 'postid text'),
      if (s.password) _text('kolom sandi', 'password field'),
      if (s.challenge) _text('verifikasi', 'challenge'),
      if (s.ageGate) _text('batas usia', 'age gate'),
      if (s.redirect) _text('skrip pengalihan', 'redirect script'),
      if (s.downloadButton) _text('tombol unduh', 'download button'),
      if (s.missingEnd) _text('penutup HTML kurang', 'missing HTML end tag'),
    ];
    return '\n${_text('Struktur', 'Structure')}: ${s.size} · '
        '${_text('Artikel', 'Articles')}: ${count(s.articles)} · ${_text('ID post', 'Post ID')}: $id · postid: $body · '
        '${_text('Penanda playlist', 'Playlist markers')}: ${count(s.entries)} · '
        '${_text('Tautan unduhan', 'Download links')}: ${count(s.downloads)}'
        '${hints.isEmpty ? '' : ' · ${hints.join(', ')}'}.';
  }

  String _directMessage(Object? error, {required HentaiDetailDenied? reader}) {
    final status = error is DioException ? error.response?.statusCode : null;
    final reason = reader != null ? _readerMessage(reader, error) : switch (error) {
      _ when error is HentaiDetailDenied || status == 403 => _text(
        'HentaiASMR menolak akses langsung (HTTP 403).',
        'HentaiASMR denied direct access (HTTP 403).',
      ),
      DioException() when status != null && status >= 300 && status < 400 => _text(
        'Pengalihan detail HentaiASMR diblokir (HTTP $status).',
        'HentaiASMR detail redirect blocked (HTTP $status).',
      ),
      DioException() when status != null => _text(
        'Detail HentaiASMR gagal dimuat (HTTP $status).',
        'HentaiASMR details failed to load (HTTP $status).',
      ),
      DioException() => _text(
        'Koneksi langsung ke HentaiASMR gagal. Periksa jaringan dan VPN.',
        'Direct connection to HentaiASMR failed. Check the network and VPN.',
      ),
      HentaiAsmrChallenge() => _text(
        'HentaiASMR menampilkan verifikasi, bukan detail karya.',
        'HentaiASMR returned a verification page instead of work details.',
      ),
      FormatException() => _text(
        'Tautan atau identitas karya HentaiASMR tidak valid.',
        'The HentaiASMR link or work identity is invalid.',
      ),
      _ => _text(
        'Tautan audio HentaiASMR tidak ditemukan atau tidak valid.',
        'No valid HentaiASMR audio links were found.',
      ),
    };
    if (reader == null && _reader == null &&
        (error is HentaiDetailDenied || status == 403 || error is FormatException)) {
      return '$reason ${_text(
        'Tautan publik belum dapat diverifikasi. Buka kembali karya dari katalog HentaiASMR atau pilih sumber lain.',
        'Could not verify the public link. Reopen this work from the HentaiASMR catalog or choose another source.',
      )}';
    }
    return '$reason ${_text("Coba lagi atau pilih sumber lain.", "Retry or choose another source.")}';
  }

  Future<void> _reloadProgress(int generation) async {
    final request = ++_progressRequest;
    final tracks = _tracks;
    try {
      final progress = await _store.loadForTracks(tracks);
      if (progress.isEmpty) {
        // A restored history entry may predate per-chapter progress.
        final history = await HistoryDatabase.instance.getHistoryByWorkId(widget.work.id);
        final saved = history?.lastTrack;
        if (saved != null && history!.lastPositionMs > 0) {
          final key = _store.identityFor(saved);
          final match = tracks.where((t) => _store.identityFor(t) == key).singleOrNull;
          if (match != null) {
            progress[key] = TrackPlaybackProgress(
              position: Duration(milliseconds: history.lastPositionMs),
              duration: match.segmentDuration,
              completed: false,
              updatedAt: history.lastPlayedTime,
            );
          }
        }
      }
      if (!_active(generation) || request != _progressRequest || tracks != _tracks) return;
      setState(() => _progress = progress);
    } catch (_) {
      // Missing optional history never blocks the source queue.
    }
  }

  Future<void> _refresh({bool retryFiles = false}) {
    _checkDisk();
    return _loadContent(
      filesOnly: _source?.source.isDownloadOnly == true ? _source!.source : null,
      retryFiles: retryFiles && !_localOnly,
    );
  }

  Future<void> _retryFile(String hash, bool resume) async {
    final generation = _generation + 1;
    await _refresh();
    if (!mounted || !_active(generation) || _resolved == null) return;
    final files = UnifiedFiles(
      _resolved!,
      widget.work,
      ref.read(unifiedDownloadsProvider),
      ref.read(authProvider).host,
      offline: _offline,
    );
    if (!files.downloads.containsKey(hash)) {
      _message(_text('Tautan file belum tersedia.', 'The file link is unavailable.'));
      return;
    }
    await files.enqueue(context, [hash], () => _active(generation), resume: resume);
  }

  Future<void> _select(UnifiedSourceKind? source) async {
    if (source?.isDownloadOnly == true) {
      _restoring = false;
      return _loadContent(filesOnly: source);
    }
    if (!_fromHistory &&
        _preferredSource == source &&
        !_restoring &&
        _source?.source.isDownloadOnly != true) {
      return;
    }
    _restoring = _fromHistory = false;
    _preferredSource = source;
    final load = _loadContent();
    final generation = _generation;
    try {
      await UnifiedSourcePreferences.savePreferredSource(source);
    } catch (_) {
      if (_active(generation)) {
        _message(_text('Pilihan belum tersimpan.', 'Could not save your choice.'));
      }
    }
    await load;
  }

  Future<void> _pickSource(UnifiedWorkBundle bundle, UnifiedSourceKind? selected, UnifiedFiles? files) async {
    final generation = _generation;
    final service = ref.read(unifiedSourceServiceProvider);
    final choices = bundle.sources.map((s) => s.source).toSet();
    final result = await showModalBottomSheet<({UnifiedSourceKind? source})>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheet) {
        Widget option(UnifiedSourceKind? kind, String subtitle, {bool enabled = true}) => ListTile(
          enabled: enabled,
          selected: selected == kind,
          leading: Icon(kind == null ? Icons.auto_awesome : kind.isDownloadOnly
              ? Icons.file_download_outlined : Icons.headphones),
          title: Text(kind?.label ?? _text('Otomatis', 'Automatic')),
          subtitle: Text(subtitle),
          trailing: selected == kind ? const Icon(Icons.check) : null,
          onTap: () => Navigator.pop(sheet, (source: kind)),
        );
        String capability(UnifiedSourceKind kind) {
          if (kind.isDownloadOnly) return _text('Khusus unduhan', 'Download only');
          if (!service.availableForPlayback(bundle, kind)) return _text('Tidak tersedia', 'Unavailable');
          if (kind == _source?.source) {
            if (_loadingTracks) return _text('Memeriksa file…', 'Checking files…');
            return [
              if (_tracks.isNotEmpty) _text('Audio tersedia', 'Audio available')
              else _text('Audio belum tersedia', 'Audio unavailable'),
              if (files?.canChoose == true) _text('Unduh', 'Download'),
            ].join(' · ');
          }
          return kind.canDownload
              ? _text('Cek audio dan unduhan', 'Check audio and downloads')
              : _text('Cek audio', 'Check audio');
        }
        return SafeArea(child: ListView(shrinkWrap: true, children: [
          ListTile(title: Text(_text('Pilih sumber', 'Choose source'),
              style: Theme.of(sheet).textTheme.titleLarge)),
          option(null, bundle.canPlay
              ? _text('Coba sumber audio yang tersedia', 'Try available audio sources')
              : _text('Khusus unduhan', 'Download only')),
          for (final kind in choices)
            option(kind, capability(kind),
                enabled: kind.isDownloadOnly || service.availableForPlayback(bundle, kind)),
        ]));
      },
    );
    if (result == null || !_active(generation)) return;
    await _select(result.source);
  }

  void _message(String message) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));

  Future<void> _play(UnifiedFiles files, int index, {Duration? resume, bool all = false}) async {
    if (_resolved != files.resolved) return;
    final generation = _generation;
    final request = ++_playRequest;
    final tracks = _tracks;
    bool current() => _active(generation) && request == _playRequest && tracks == _tracks;
    if (index < 0 || index >= tracks.length) return;
    try {
      final player = ref.read(audioPlayerControllerProvider.notifier);
      final downloads = ref.read(unifiedDownloadsProvider);
      final offline = <String, String>{};
      final hashes = {
        for (final track in tracks)
          if (files.resolved.source.source.isDownloadOnly || _localOnly)
            track.hash!: track.hash!
          else if (files.taskHash(track.hash) case final key?)
            key: track.hash!,
      };
      for (final task in downloads.tasks) {
        if (task.workId != widget.work.id ||
            task.status != DownloadStatus.completed ||
            (files.resolved.source.source == UnifiedSourceKind.asmrOne &&
                DownloadService.isExtensionTask(task)) ||
            task.hash == null ||
            !hashes.containsKey(task.hash)) {
          continue;
        }
        try {
          final path = await downloads.getDownloadedFilePath(task.workId, task.hash);
          if (path != null) offline[hashes[task.hash]!] = path;
        } catch (_) {
          // Storage can be unmounted. The validated source is still playable.
        }
        if (!current()) return;
      }
      if (!current()) return;
      if (files.resolved.source.source == UnifiedSourceKind.asmrOne && !_localOnly &&
          await _offlineRoute()) {
        if (current()) await _refresh();
        return;
      }
      if (!current()) return;
      if ((files.resolved.source.source.isDownloadOnly || _localOnly) &&
          (offline.isEmpty || tracks.any((track) => !offline.containsKey(track.hash)))) {
        _checkDisk();
        _message(_text('File lokal berubah. Coba lagi.', 'Local files changed. Try again.'));
        return;
      }
      final work = _detail ?? _catalog(_source!);
      await player.playTracks(
        [
          for (final track in tracks)
            track.copyWith(
              artist: work.name,
              album: work.title,
              artworkUrl: work.images?.firstOrNull,
              url: offline.containsKey(track.hash)
                  ? LocalFileUrl.fromPath(offline[track.hash]!)
                  : null,
              playbackHeaders: offline.containsKey(track.hash) ? const {} : null,
            ),
        ],
        startIndex: index,
        work: work,
        playlistMode: resume != null || all ||
            (tracks[index].isSegmented && tracks.where((t) => t.hash == tracks[index].hash).length > 1)
            ? AudioTapPlaylistMode.replaceQueue : null,
      );
      final active = resume == null ? null : player.currentTrack;
      if (resume != null &&
          current() &&
          active != null &&
          _store.identityFor(active) == _store.identityFor(tracks[index])) {
        await player.seek(resume);
      }
    } on PlayerInterruptedException {
      return;
    } on OpusFailure catch (failure) {
      if (current()) _message(opusFailureMessage(failure, _id));
    } catch (_) {
      if (current()) {
        _message(_text('Audio gagal diputar. Coba lagi.', 'Playback failed. Try again.'));
      }
    }
  }

  Future<void> _openSource(UnifiedSourceRef source) async {
    final uri = source.source == UnifiedSourceKind.eroVoice
        ? EroVoiceSourceAdapter.publicPage(source.detailUrl)
        : AudioFileUrlResolver.httpUri(
            source.source == UnifiedSourceKind.asmrOne
                ? source.detailUrl
                : source.detailUrl.split(RegExp('[?#]')).first,
          );
    try {
      if (uri != null && await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // No external handler.
    }
    if (mounted) _message(_text('Halaman tidak dapat dibuka.', 'Could not open the page.'));
  }

  String _markLabel(LocalMarkStatus status) => switch (status) {
    LocalMarkStatus.listening when _id => 'Sedang didengarkan',
    LocalMarkStatus.listened when _id => 'Sudah didengarkan',
    LocalMarkStatus.replay when _id => 'Dengarkan ulang',
    _ => ReviewProgressDialog.getProgressLabel(status.name, context),
  };

  Future<void> _mark(Work work, LocalMarkStatus? current) async {
    final original = widget.work;
    final s = S.of(context);
    var selected = current;
    final result = await showModalBottomSheet<({LocalMarkStatus? status})>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => StatefulBuilder(
        builder: (context, update) => SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(s.markWork, style: Theme.of(context).textTheme.titleMedium),
                Text(_text('Disimpan di perangkat ini.', 'Saved on this device.')),
                for (final status in LocalMarkStatus.values)
                  ListTile(
                    selected: selected == status,
                    leading: Icon(ReviewProgressDialog.getProgressIcon(status.name)),
                    title: Text(_markLabel(status)),
                    trailing: selected == status ? const Icon(Icons.check) : null,
                    onTap: () => update(() => selected = status),
                  ),
                if (current != null)
                  ListTile(
                    leading: const Icon(Icons.delete_outline),
                    title: Text(s.remove),
                    onTap: () => Navigator.pop(sheet, (status: null)),
                  ),
                Wrap(
                  spacing: 12,
                  children: [
                    TextButton(onPressed: () => Navigator.pop(sheet), child: Text(s.cancel)),
                    FilledButton(
                      onPressed: selected == null
                          ? null
                          : () => Navigator.pop(sheet, (status: selected)),
                      child: Text(s.confirm),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted || result == null || original != widget.work) return;
    try {
      await ref.read(localWorkMarksProvider.notifier).setStatus(work, result.status);
    } catch (_) {
      if (mounted) {
        _message(_text('Mark gagal disimpan. Coba lagi.', 'Could not save Mark. Try again.'));
      }
      return;
    }
    if (!mounted || result.status == null || original != widget.work) return;
    final active = ref.read(currentTrackProvider).valueOrNull;
    if (active == null || active.workId != original.id || !active.isSegmented ||
        active.sourceKey == UnifiedSourceKind.asmrOne.id ||
        !_tracks.any((t) => t.hash == active.hash && _store.identityFor(t) == _store.identityFor(active))) {
      return;
    }
    final position = ref.read(positionProvider).valueOrNull;
    if (position == null || position <= Duration.zero) return;
    try {
      await _store.save(active, position, duration: active.segmentDuration ?? ref.read(durationProvider).valueOrNull);
    } catch (_) {
      if (mounted) _message(_text('Mark tersimpan, posisi gagal disimpan.', 'Mark saved, position not saved.'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final bundle = _bundle;
    final source = _source;
    final external = source != null && source.source != UnifiedSourceKind.asmrOne;
    final work = _detail ?? (source == null ? widget.work : _catalog(source));
    final s = S.of(context);
    final auth = ref.watch(authProvider);
    final style = Theme.of(context).textTheme;
    final loading = ref.watch(localWorkMarksProvider).isLoading;
    final status = ref.read(localWorkMarksProvider.notifier).markFor(work)?.status;
    final code = [work.sourceId?.trim(), source?.localId].whereType<String>()
        .where((id) => id.isNotEmpty && !id.contains('://')).firstOrNull;
    final label = code ?? _text('Detail karya', 'Work details');
    final title = work.title
        .trim()
        .replaceFirst(
          RegExp('^\\[?${RegExp.escape(label)}\\]?\\s*[-:：|]?\\s*', caseSensitive: false),
          '',
        )
        .trim();
    final externalTitle = external && RegExp(r'^RJ\d+$', caseSensitive: false).hasMatch(label)
        ? title.replaceAll(RegExp('\\[?\\b$label\\b\\]?', caseSensitive: false), '')
            .replaceFirst(RegExp(r'^[\s:：|–—-]+'), '').trim()
        : title;
    final resolved = _resolved;
    final files = resolved == null
        ? null
        : UnifiedFiles(
            resolved,
            work,
            ref.watch(unifiedDownloadsProvider),
            auth.host,
            offline: _offline,
          );
    if (_chooseDownloads && !_restoring && !_loadingTracks && files != null) {
      _chooseDownloads = false;
      final generation = _generation;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_active(generation) || ModalRoute.of(context)?.isCurrent != true) return;
        if (files.canChoose) {
          files.choose(context, () => _active(generation));
        } else {
          _showResources();
        }
      });
    }
    final active = ref.watch(currentTrackProvider).valueOrNull;
    final subtitle = ref.watch(currentTimedSubtitleProvider);
    final activeSubtitle =
        active != null &&
        subtitle != null &&
        !subtitle.isEmpty &&
        subtitle.trackId == active.id &&
        (subtitle.sourceKey == null || subtitle.sourceKey == active.sourceKey) &&
        (subtitle.sourceWorkId == null || subtitle.sourceWorkId == active.sourceWorkId) &&
        (subtitle.workId == null || subtitle.workId == work.id) &&
        _tracks.any((track) => _store.identityFor(track) == _store.identityFor(active));
    final net = source?.source == UnifiedSourceKind.asmrHentaiNet;
    final transcript = net && resolved != null && files?.hasSubtitle != true
        ? ref.watch(_netSubtitle(resolved)).valueOrNull
        : null;
    final languages = {
      ...?files?.subtitleLanguages,
      if (transcript?.language != null) transcript!.language!,
      // The legacy player assigns its configured input language to original
      // lyrics, even when the source did not specify one.
      if (!net && activeSubtitle && subtitle.language?.trim().isNotEmpty == true)
        subtitle.language!.trim(),
    };
    final resume = _resume();
    final only = source?.source.isDownloadOnly == true;
    // Keep the scroll target mounted even below a long expanded description.
    List<Widget> sections(List<Widget> children) => only
        ? [Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children)]
        : children;
    final downloadOnly = _text('Khusus unduhan', 'Download only');
    final unreadable = only && !_loadingTracks &&
        (_trackError || (!_restoring && files?.downloads.isEmpty == true && files?.hasPages != true));
    final disk = external && source.source.canDownload
        ? ref.watch(unifiedOfflineProvider((work.id, source.source))) : null;
    final pending = _restoring && !_trackError;
    final detailsFailed = _text('Detail belum dapat diperbarui.', 'Could not refresh details.');
    Widget retry(VoidCallback action) => TextButton.icon(
      onPressed: action,
      icon: const Icon(Icons.refresh),
      label: Text(s.retry),
    );
    Widget progress(String label) => Semantics(
      container: true,
      liveRegion: true,
      label: label,
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 10),
          Expanded(child: Text(label, style: style.bodySmall)),
        ]),
      ),
    );
    List<Widget> resourceSection(List<Widget> children) => external
        ? [DetailBox(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children))]
        : children;
    Widget? detailStatus;
    if (external && (_loadingDetail || pending)) {
      detailStatus = progress(_text('Memuat deskripsi dan detail…', 'Loading description and details…'));
    } else if (external && _detailError) {
      detailStatus = Column(children: [
        Text(detailsFailed),
        retry(() {
          if (_loadingDetail) return;
          setState(() {
            _detailError = false;
            _loadingDetail = true;
          });
          unawaited(_loadDetail(_generation, source));
        }),
      ]);
    }
    final manual = bundle == null ? null : _manualSource(bundle);
    final auto = _text('Otomatis', 'Automatic');
    final download = _text('Unduh file', 'Download files');
    final refresh = _text('Refresh semua sumber', 'Refresh all sources');
    final details = [
      if (!external && work.rateAverage != null && work.rateAverage! > 0) '★ ${work.rateAverage}',
      if ((work.duration ?? 0) > 0) unifiedTime(Duration(seconds: work.duration!)),
      if ((work.price ?? -1) >= 0) '¥${work.price}',
      if ((work.dlCount ?? -1) >= 0) '${work.dlCount} ${_text("terjual", "sold")}',
      // The HTML catalogs assume R18; only trust these providers' detail rows.
      if (work.age?.trim().isNotEmpty == true &&
          source != null &&
          (_detail != null ||
              (source.source != UnifiedSourceKind.hentaiAsmr &&
                  source.source != UnifiedSourceKind.japaneseAsmr &&
                  source.source != UnifiedSourceKind.asmr18 &&
                  !only)))
        only ? 'Rating ${work.age!.trim()}' : work.age!.trim(),
      if (only || _readerDownloadsOnly) downloadOnly,
    ];
    final sourceText = [
      '${_text("Sumber", "Source")}: ${only ? source!.source.label : manual?.label ?? auto}',
      if (only) downloadOnly,
      if (source != null && manual == null && !only) source.source.label,
      if (source != null && !only &&
          (transcript != null || (!net && (activeSubtitle || work.hasSubtitle == true)) ||
              files?.hasSubtitle == true))
        [s.subtitleBadge, ...net ? languages.map(_subtitleLanguage).toSet() : languages].join(' · '),
    ].join(' · ');
    final pickSource = external && bundle != null
        ? () => _pickSource(bundle, only ? source.source : manual, files)
        : null;
    final sourceTools = [
      IconButton(onPressed: _refresh, tooltip: refresh, icon: const Icon(Icons.refresh)),
      if (source != null)
        IconButton(
          onPressed: () => _openSource(source),
          tooltip: '${_text("Buka", "Open")} ${source.source.label}',
          icon: const Icon(Icons.open_in_new),
        ),
    ];
    final sourceLabel = Text(sourceText, style: style.labelLarge);
    final sourceRow = pickSource == null
        ? Row(children: [Expanded(child: sourceLabel), ...sourceTools])
        : Material(
            color: Theme.of(context).colorScheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(12),
            clipBehavior: Clip.antiAlias,
            child: LayoutBuilder(builder: (context, constraints) {
              final picker = Semantics(
                button: true,
                label: _text('Pilih sumber', 'Choose source'),
                child: InkWell(
                  key: const ValueKey('detail-source-picker'),
                  onTap: pickSource,
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 48),
                    padding: const EdgeInsetsDirectional.fromSTEB(10, 6, 2, 6),
                    child: Row(children: [
                      Expanded(child: sourceLabel),
                      const Icon(Icons.expand_more, size: 20),
                    ]),
                  ),
                ),
              );
              if (constraints.maxWidth < 130 + MediaQuery.textScalerOf(context).scale(112)) {
                return Column(children: [picker, Wrap(children: sourceTools)]);
              }
              return Row(children: [Expanded(child: picker), ...sourceTools]);
            }),
          );
    final offlineCount = only ? _tracks.length : !external || _offline.isEmpty ? 0 :
        _tracks.where((track) => _offline.containsKey(files?.taskHash(track.hash))).length;
    final markLabel = status == null ? s.markWork : '${s.markButton} · ${_markLabel(status)}';
    final markIcon = Icon(
      ReviewProgressDialog.getProgressIcon(status?.name),
      color: status == null ? null : Theme.of(context).colorScheme.primary,
    );
    final mark = loading ? null : () => _mark(work, status);
    final continueButton = resume == null || files == null ? null : FilledButton.icon(
      onPressed: () => _play(files, resume.index, resume: resume.position),
      icon: const Icon(Icons.play_arrow),
      label: Text(
        '${_text("Lanjutkan mendengarkan", "Continue listening")}\n'
        '${_tracks[resume.index].title} · ${unifiedTime(resume.position)}',
      ),
    );
    Widget libraryActions(Widget? primary) => UnifiedWorkLibraryActions(
      work: work,
      primary: primary,
      markButton: Tooltip(
        message: markLabel,
        child: TextButton.icon(
          onPressed: mark,
          icon: markIcon,
          style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4),
            textStyle: style.labelMedium, iconSize: 18),
          label: Text(s.markButton),
        ),
      ),
    );
    Widget actions() {
      if ((only || _readerDownloadsOnly) && files != null) {
        return StreamBuilder<List<DownloadTask>>(
          stream: files.queue.tasksStream,
          builder: (context, _) {
            final canChoose = files.canChoose;
            if (!canChoose && !files.hasPages) return libraryActions(continueButton);
            final generation = _generation;
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              libraryActions(FilledButton.icon(
                onPressed: canChoose ? () => files.choose(context, () => _active(generation)) : _showResources,
                icon: Icon(canChoose ? Icons.file_download_outlined : Icons.folder_open_outlined),
                label: Text(canChoose ? _text('Unduh', 'Download') : _text('Pilih tautan unduhan', 'Choose download link')),
              )),
              if (continueButton != null) continueButton,
            ]);
          },
        );
      }
      if (continueButton != null || files == null || _tracks.isEmpty) return libraryActions(continueButton);
      return libraryActions(FilledButton.icon(
        onPressed: () => _play(files, 0, all: true),
        icon: const Icon(Icons.headphones),
        label: Text(_text('Dengarkan', 'Listen')),
      ));
    }
    final resources = files == null
        ? Text(resourceHeading(context, only), style: style.titleMedium)
        : UnifiedResourceFiles(
            key: ObjectKey(resolved),
            files: files,
            progress: _progress,
            onPlay: (index) => _play(files, index),
            onPlayAll: () => _play(files, 0, all: true),
            retryDownload: only ? _retryFile : null,
          );
    // Only already resolved recommendations for a verified native mirror
    // apply here. External tag and actor IDs are not Kikoeru IDs.
    final filter = ref.watch(catalogFilterProvider);
    final related =
        bundle?.hasSource(UnifiedSourceKind.asmrOne) == true &&
            bundle?.canonicalKey == 'id:RJ${work.id}' &&
            work.id > 0 &&
            ref.watch(workDetailDisplayProvider).showRecommendations
        ? ref
              .watch(recommendationProvider(work.id))
              .recommendations
              .where(filter.accepts)
              .where((item) => item.id != work.id && item.title.trim().isNotEmpty)
        : const <Work>[];
    return GlobalAudioPlayerWrapper(
      child: Scaffold(
        appBar: AppBar(
          leading: const BackButton(),
          title: Tooltip(
            message: label,
            child: Text(label, style: const TextStyle(fontSize: 18)),
          ),
          actions: [
            if (only || files?.downloads.isNotEmpty == true)
              StreamBuilder<List<DownloadTask>>(
                stream: files?.queue.tasksStream,
                builder: (context, _) {
                  if (files == null || !files.canChoose) {
                    return only
                        ? IconButton(
                            tooltip: _text('Lihat file unduhan', 'View download files'),
                            icon: const Icon(Icons.folder_open_outlined),
                            onPressed: _showResources,
                          )
                        : const SizedBox.shrink();
                  }
                  return IconButton(
                    tooltip: download,
                    icon: const Icon(Icons.download_outlined),
                    onPressed: () {
                      final generation = _generation;
                      files.choose(context, () => _active(generation));
                    },
                  );
                },
              ),
            if (external) const DetailAppearanceMenu()
            else IconButton(tooltip: markLabel, icon: markIcon, onPressed: mark),
          ],
        ),
        body: RefreshIndicator(
          onRefresh: _refresh,
          child: ListView(
            key: ValueKey(widget.work.id),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 120),
            children: sections([
              if (external) ...[
                ExtensionDetailHeader(
                  style: ref.watch(detailStyleProvider),
                  cover: (fit) => _artwork(work, fit, auth),
                  title: externalTitle,
                  credits: _credits(work),
                  rating: (work.rateAverage ?? 0) > 0 ? work.rateAverage : null,
                  source: sourceRow,
                  actions: actions(),
                  tracks: _tracks.isEmpty ? null :
                      '${_tracks.length} ${_text("trek", _tracks.length == 1 ? "track" : "tracks")}',
                  summary: [
                    if (details.isNotEmpty) details.join('  ·  '),
                    if (offlineCount > 0) 'Offline $offlineCount/${_tracks.length}',
                    if (work.release?.trim().isNotEmpty == true)
                      '${_text("Tanggal rilis", "Release Date")}: ${work.release!.trim()}',
                  ],
                ),
              ] else ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: AspectRatio(aspectRatio: 16 / 9, child: ColoredBox(
                    color: Theme.of(context).colorScheme.surfaceContainerLow,
                    child: _artwork(work, BoxFit.contain, auth),
                  )),
                ),
                const SizedBox(height: 12),
                Text(
                  title.isEmpty ? work.title : title,
                  style: style.titleMedium?.copyWith(fontSize: 16, fontWeight: FontWeight.bold),
                ),
                if (details.isNotEmpty)
                  Padding(padding: const EdgeInsets.only(top: 6), child: Text(details.join('  ·  '))),
              ],
              if (!external && _loadingDetail) const LinearProgressIndicator(),
              if (!external) sourceRow,
              if (only)
                Text(
                  _text(
                    'Tidak bisa diputar langsung dari EroVoice.',
                    'Direct playback is unavailable from EroVoice.',
                  ),
                ),
              if (!external && bundle != null && (bundle.sources.length > 1 || _preferredSource != null))
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    if (bundle.canPlay)
                      ChoiceChip(
                        label: Text(auto),
                        selected: _preferredSource == null && !only,
                        onSelected: (_) => _select(null),
                      ),
                    for (final item in bundle.sources)
                      if (item.source.isDownloadOnly ||
                          ref
                              .read(unifiedSourceServiceProvider)
                              .availableForPlayback(bundle, item.source))
                        ChoiceChip(
                          label: Text(item.source.label),
                          selected: only ? item == source : manual == item.source,
                          onSelected: (_) => _select(item.source),
                        ),
                  ],
                ),
              if (_preferredSource != null && manual == null)
                Text(
                  _text(
                    'Pilihan Anda: ${_preferredSource!.label}. Tidak tersedia di sini. Pilihan tetap tersimpan.',
                    'Your choice: ${_preferredSource!.label}. Unavailable here. Your preference is saved.',
                  ),
                ),
              if (!external && continueButton != null) ...[
                const SizedBox(height: 8),
                continueButton,
              ],
              if (!external) const SizedBox(height: 12),
              if (source != null) ..._metadata(work, showCredits: !external, status: detailStatus),
              if (!external && _detailError) Text(detailsFailed),
              if (!external) const SizedBox(height: 12),
              if (only) SizedBox(key: _resources),
              ...resourceSection([
              resources,
              if (only)
                EroVoicePicker(
                  key: ValueKey(widget.work.id),
                  work: widget.work,
                  queue: ref.read(unifiedDownloadsProvider),
                ),
              if (_loadingTracks || pending)
                external ? progress(_text('Memuat file…', 'Loading files…'))
                    : const Center(child: CircularProgressIndicator()),
              if (disk?.isLoading == true)
                progress(_text('Memeriksa file lokal…', 'Checking local files…'))
              else if (disk?.hasError == true) ...[
                Text(_text('Status file lokal tidak tersedia.', 'Local file status unavailable.')),
                retry(_checkDisk),
              ],
              if (_trackError || unreadable)
                Text(
                  _localOnly
                      ? _text(
                          'Belum diunduh atau file lokal tidak tersedia. Sambungkan jaringan lalu coba lagi.',
                          'Not downloaded or local file unavailable. Reconnect and retry.',
                        )
                      : _restoring || bundle == null
                      ? _text('Sumber belum dapat dimuat.', 'Could not load the source.')
                      : _fileFailure != null
                      ? _fileFailure!
                      : !only && resolved != null && _tracks.isNotEmpty
                      ? _text(
                          'File belum dapat diperbarui. Menampilkan daftar sebelumnya.',
                          'Could not refresh files. Showing the previous list.',
                        )
                      : only
                      ? _text(
                          'File unduhan belum dapat dibaca otomatis.',
                          'Download files could not be read.',
                        )
                      : manual == null
                      ? _text(
                          'Tidak ada audio yang dapat diputar dari sumber yang dicoba.',
                          'No playable audio was found on the available sources.',
                        )
                      : _text(
                          'Tidak ada audio yang dapat diputar dari ${manual.label}. Coba lagi atau pilih sumber lain.',
                          'No playable audio from ${manual.label}. Retry or choose another source.',
                        ),
                ),
              if (_reader case final offer? when _trackError) ...[
                Text(_text(
                  'Jina adalah pembaca publik pihak ketiga. Hanya alamat detail publik karya ini yang dikirim ke Jina.',
                  'Jina is a third-party public reader. Only the public address of this work’s detail page is sent to Jina.',
                )),
                OutlinedButton(
                  onPressed: () => _readPublicDetail(offer),
                  child: Text(_text('Coba pembaca publik (Jina)', 'Try public reader (Jina)')),
                ),
              ],
              if (_trackError || (!external && _detailError) || unreadable)
                retry(() => _refresh(retryFiles: external)),
              ]),
              if (pickSource != null && (_trackError || _detailError || unreadable) && bundle!.sources.length > 1)
                Wrap(alignment: WrapAlignment.center, children: [
                  TextButton(onPressed: pickSource,
                    child: Text(_text('Pilih sumber lain', 'Choose another source'))),
                  if (manual != null || only)
                    TextButton(onPressed: () => _select(null), child: Text(auto)),
                ]),
              if (source != null) ...[
                if (unreadable)
                  TextButton.icon(
                    onPressed: () => _openSource(source),
                    icon: const Icon(Icons.open_in_new),
                    label: Text(_text('Buka EroVoice', 'Open EroVoice')),
                  ),
                if (!external) ...[
                  const SizedBox(height: 12),
                  UnifiedWorkLibraryActions(work: work),
                ],
              ],
              if (related.isNotEmpty) ...[
                Text(_text('Karya terkait', 'Related Works'), style: style.titleMedium),
                for (final item in related)
                  ListTile(
                    title: Text(item.title),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(builder: (_) => WorkDetailScreen(work: item)),
                    ),
                  ),
              ],
            ]),
          ),
        ),
      ),
    );
  }

  ({int index, Duration position})? _resume() {
    TrackPlaybackProgress? latest;
    var index = -1;
    for (final entry in _tracks.indexed) {
      final progress = _progress[_store.identityFor(entry.$2)];
      if (progress == null ||
          progress.position <= Duration.zero ||
          (latest != null && !progress.updatedAt.isAfter(latest.updatedAt))) {
        continue;
      }
      latest = progress;
      index = entry.$1;
    }
    if (latest == null || latest.completed) return null;
    final end = _tracks[index].segmentDuration ?? latest.duration;
    if (end != null && latest.position >= end) return null;
    return (index: index, position: latest.position);
  }

  Widget _artwork(Work work, BoxFit fit, AuthState auth) {
    final source = _source;
    const missing = Icon(Icons.graphic_eq, size: 64);
    const broken = Icon(Icons.broken_image_outlined);
    if (source == null) return missing;
    String? image(Work item) =>
        item.images?.where((s) => AudioFileUrlResolver.httpUri(s) != null).firstOrNull;
    if (source.source == UnifiedSourceKind.asmrOne) {
      final url = image(work) ?? (AudioFileUrlResolver.serverUri(auth.host) != null
          ? work.getCoverImageUrl(auth.host!, token: auth.token) : null);
      if (url == null) return missing;
      return CachedNetworkImage(
        key: ValueKey(url), imageUrl: url, httpHeaders: sourceImageHeadersFor(url),
        fit: fit, errorWidget: (_, __, ___) => broken,
      );
    }
    final thumb = image(_detail == null ? work : _catalog(source));
    final url = image(work) ?? thumb;
    if (url == null) return missing;
    Widget art(String link, {Widget? preview}) => CachedNetworkImage(
      key: ValueKey(link),
      imageUrl: link,
      httpHeaders: sourceImageHeadersFor(link),
      fit: fit,
      fadeInDuration: Duration.zero,
      placeholder: preview == null ? null : (_, __) => preview,
      errorWidget: (_, __, ___) => preview ?? broken,
    );
    return art(url, preview: thumb != null && thumb != url ? art(thumb) : null);
  }

  String _subtitleLanguage(String value) => switch (value.toLowerCase()) {
    'ja' || '日本語' || 'japanese' => _text('Jepang', 'Japanese'),
    'id' || 'indonesian' => _text('Indonesia', 'Indonesian'),
    'en' || 'english' => _text('Inggris', 'English'),
    _ => value,
  };

  String _credits(Work work) {
    final circle = work.name?.trim() ?? '';
    final voices = work.vas?.map((v) => v.name.trim()).where((name) => name.isNotEmpty).toSet();
    return [
      if (circle.isNotEmpty) 'Circle: $circle',
      if (voices != null && voices.isNotEmpty)
        '${_text("Pengisi suara", "Voice Actors")}: ${voices.join(", ")}',
    ].join('  |  ');
  }

  List<Widget> _metadata(Work work, {required bool showCredits, Widget? status}) {
    final circle = work.name?.trim() ?? '';
    final voices = (work.vas ?? <Va>[])
        .map((v) => v.name.trim())
        .where((name) => name.isNotEmpty)
        .toSet();
    final tags = (work.tags ?? <Tag>[])
        .map((t) => t.name.trim())
        .where((name) => name.isNotEmpty)
        .map(
          (name) => _source?.source == UnifiedSourceKind.japaneseAsmr
              ? JapaneseAsmrPageParser.tagLabel(name, Localizations.localeOf(context).languageCode)
              : name,
        )
        .toSet();
    final description = work.description?.trim() ?? '';
    final release = work.release?.trim() ?? '';
    final hasDescription = description.isNotEmpty &&
        !{work.title.trim(), circle, release, ...voices, ...tags}.contains(description);
    if (!showCredits) {
      return [
        if (hasDescription)
          DetailDescription(description, key: ValueKey((_source, description)),
              status: _detailError ? status : null)
        else if (status != null)
          DetailBox(child: status),
        if (tags.isNotEmpty) DetailTags(tags, key: ValueKey((_source, 'tags'))),
      ];
    }
    return [
      if (circle.isNotEmpty || voices.isNotEmpty) Text(_credits(work)),
      if (tags.isNotEmpty)
        ExpansionTile(
          key: ValueKey((_source, 'tags')),
          tilePadding: EdgeInsets.zero,
          title: Text('${_text("Tag", "Tags")} (${tags.length})'),
          childrenPadding: const EdgeInsets.only(bottom: 12),
          expandedAlignment: Alignment.centerLeft,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final tag in tags)
                  DecoratedBox(
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Padding(padding: const EdgeInsets.all(8), child: Text(tag)),
                  ),
              ],
            ),
          ],
        ),
      if (release.isNotEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Text('${_text("Tanggal rilis", "Release Date")}: $release'),
        ),
      if (hasDescription)
        ExpansionTile(
          key: ValueKey((_source, 'description')),
          tilePadding: EdgeInsets.zero,
          title: Text(_text('Deskripsi', 'Description')),
          expandedAlignment: Alignment.centerLeft,
          children: [SelectableText(description)],
        ),
    ];
  }
}
