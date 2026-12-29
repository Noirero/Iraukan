import 'dart:async';

import 'package:dio/dio.dart';

import '../models/audio_track.dart';
import '../models/work.dart';
import '../services/audio_file_url_resolver.dart';
import '../utils/source_request_headers.dart';
import 'source_adapter.dart';
import 'asmr18_source_adapter.dart';
import 'catalog_filter.dart';
import 'catalog_pager.dart';
import 'hentai_asmr_source_adapter.dart';
import 'source_html_parser.dart';
import 'unified_source_models.dart';
import 'unified_source_preferences.dart';
import 'unified_source_registry.dart';

class UnifiedSourceService {
  final List<UnifiedSourceAdapter> adapters;
  final UnifiedSourceRegistry registry;

  const UnifiedSourceService({
    required this.adapters,
    required this.registry,
  });

  Future<UnifiedSearchPage> search({
    required String keyword,
    required int page,
    required int pageSize,
    Set<UnifiedSourceKind>? enabledSources,
    CatalogFilter filter = CatalogFilter.all,
    Asmr18CatalogCategory asmr18Category = Asmr18CatalogCategory.all,
    bool useHentaiReader = false,
    bool Function()? shouldRegisterResults,
  }) async {
    final enabled = (enabledSources ?? UnifiedSourceKind.values).where(filter.allows).toSet();
    final code = SourceHtmlParser.rjQuery(keyword);
    final query = code ?? keyword.trim();
    final exact = SourceHtmlParser.canonicalMatchKey(code);
    final selected =
        adapters.where((adapter) => enabled.contains(adapter.kind)).toList();
    final health = <UnifiedSourceKind, UnifiedSourceHealth>{};
    final responses = <UnifiedSourceKind, SourceSearchPage>{};
    final singleArchive = enabled.length == 1 && keyword.trim().isEmpty;
    var catalogDenied = false;

    await Future.wait(
      selected.map((adapter) async {
        try {
          final SourceSearchPage result;
          if (singleArchive && useHentaiReader && adapter is HentaiAsmrSourceAdapter) {
            result = await adapter.browse(page: page, pageSize: pageSize, feed: 'reader');
          } else if (adapter is Asmr18SourceAdapter) {
            result = await adapter.searchWithCategory(
              keyword: query,
              page: page,
              pageSize: pageSize,
              category: asmr18Category,
              combined: enabled.length > 1,
              filter: filter,
            );
          } else if (adapter is PagedCatalog && query.isEmpty) {
            result = await (adapter as PagedCatalog).browse(
              page: page,
              pageSize: pageSize,
              feed: singleArchive ? 'single' : 'combined:${asmr18Category.id}',
              filter: filter,
            );
          } else {
            result = await adapter.search(keyword: query, page: page, pageSize: pageSize);
          }
          responses[adapter.kind] = result;
          health[adapter.kind] = result.isSnapshot || result.isPartial
              ? UnifiedSourceHealth.degraded
              : UnifiedSourceHealth.healthy;
        } catch (error) {
          catalogDenied = singleArchive && error is DioException && error.response?.statusCode == 403;
          health[adapter.kind] = UnifiedSourceHealth.broken;
        }
      }),
    );

    for (final source in UnifiedSourceKind.values) {
      health.putIfAbsent(source, () => UnifiedSourceHealth.unknown);
    }

    final pages = selected.map((a) => responses[a.kind]).whereType<SourceSearchPage>();
    final grouped = <String, List<SourceWorkCandidate>>{};
    final adultKeys = <String>{};
    for (final adapter in selected) {
      for (final candidate in responses[adapter.kind]?.items ?? const <SourceWorkCandidate>[]) {
        if (candidate.ref.source != adapter.kind) continue;
        final key = _canonicalKey(candidate);
        if (exact != null && key != 'id:$exact') continue;
        // A hidden mirror can veto SFW, but must never set the work's rank.
        if (filter == CatalogFilter.sfw && CatalogFilter.nsfw.accepts(candidate.work)) {
          adultKeys.add(key);
        }
        if (!filter.accepts(candidate.work)) continue;
        grouped.putIfAbsent(key, () => <SourceWorkCandidate>[]).add(candidate);
      }
    }

    final bundles = [
      for (final entry in grouped.entries)
        if (!adultKeys.contains(entry.key)) _mergeGroup(entry.key, entry.value),
    ];

    // Map insertion order is the provider's browse rank, including ties and
    // re-uploads. Only search and federated results have a separate ranking.
    if (filter == CatalogFilter.all && (query.isNotEmpty || selected.length > 1)) {
      bundles.sort((a, b) {
        if (a.sources.length != b.sources.length) {
          return b.sources.length.compareTo(a.sources.length);
        }
        final aRelease = a.work.release ?? '';
        final bRelease = b.work.release ?? '';
        return bRelease.compareTo(aRelease);
      });
    }
    // The registry also supplies the source badges and detail links.
    if (shouldRegisterResults?.call() ?? true) registry.registerAll(bundles);

    final hasMore = pages.any((item) => item.hasMore);
    final totalCount = selected.length == 1 && pages.length == 1
        ? pages.single.totalCount
        : (page - 1) * pageSize +
            bundles.length +
            (hasMore ? pageSize : 0);
    return UnifiedSearchPage(
      works: bundles.map((bundle) => bundle.work).toList(growable: false),
      totalCount: totalCount,
      hasMore: hasMore,
      health: health,
      catalogDenied: catalogDenied,
    );
  }

  /// Restores persisted mirrors for a work and remembers the richest bundle
  /// when the user actually opens/plays it.
  Future<UnifiedWorkBundle?> hydrateWork(Work work, {UnifiedSourceKind? origin}) async {
    final cached = await UnifiedSourcePreferences.loadBundle(work);
    // A saved mirror must not replace a permalink from the current catalog.
    if (cached != null) registry.register(cached, restoring: true);

    final reconstructed =
        registry.bundleForWork(work) ?? registry.ensureFromWork(work, origin: origin);
    if (reconstructed != null) {
      await UnifiedSourcePreferences.saveBundle(reconstructed);
    }
    return reconstructed;
  }

  Future<Work> resolveDetail(
    Work work, {
    bool alreadyHydrated = false,
    UnifiedSourceKind? preferredSource,
    bool allowFallback = true,
  }) async {
    final bundle = (alreadyHydrated ? registry.bundleForWork(work) : null) ?? await hydrateWork(
      work,
      origin: allowFallback ? null : preferredSource,
    );
    if (bundle == null) return work;

    Object? lastError;
    final preferredMetadata =
        preferredSource?.canLoadMetadata == true ? preferredSource : null;
    for (final ref in _orderedRefs(bundle.sources, preferredMetadata)) {
      if (!allowFallback && ref.source != preferredSource) continue;
      if (!ref.source.canLoadMetadata) continue;
      final adapter = _adapterFor(ref.source);
      if (adapter == null) continue;
      try {
        final detail = await adapter.loadDetail(ref);
        if (_looksLikeProviderInterstitial(detail)) {
          lastError = StateError(
            '${ref.source.label} returned a provider interstitial instead of work metadata',
          );
          continue;
        }
        final fallbackCover = allowFallback ? bundle.coverUrl : ref.coverUrl;
        final cover = detail.images?.isNotEmpty == true
            ? detail.images
            : fallbackCover == null ? work.images : [fallbackCover];
        return detail.copyWith(
          id: work.id,
          title: detail.title.isEmpty ? work.title : detail.title,
          name: detail.name ?? work.name,
          duration: detail.duration ?? work.duration,
          images: cover,
          sourceId: work.sourceId ?? ref.canonicalId,
          sourceUrl: ref.detailUrl,
        );
      } catch (error) {
        lastError = error;
      }
    }

    // A catalog result is still useful even when a provider's detail page is
    // blocked by an interstitial. Download-only providers such as EroVoice
    // must not turn the whole detail screen into a fatal error.
    if (!allowFallback) return work;
    if (bundle.sources.isNotEmpty) {
      return _catalogFallbackDetail(work, bundle);
    }
    throw StateError('No source could load work detail: $lastError');
  }

  bool availableForPlayback(UnifiedWorkBundle bundle, UnifiedSourceKind source) =>
      source.canPlay && bundle.hasSource(source) && _adapterFor(source) != null;

  Future<ResolvedSourceTracks> resolveTracks(
    Work work, {
    bool alreadyHydrated = false,
    UnifiedSourceKind? preferredSource,
    bool allowFallback = true,
    String host = '',
    String token = '',
    HentaiDetailDenied? reader,
    UnifiedSourceKind? reportFailureFor,
    bool Function()? isCurrent,
  }) async {
    if (reader != null && (allowFallback || preferredSource != UnifiedSourceKind.hentaiAsmr)) {
      throw const FormatException('Reader requires a pinned HentaiASMR detail');
    }
    final bundle = (alreadyHydrated ? registry.bundleForWork(work) : null) ?? await hydrateWork(
      work,
      origin: allowFallback ? null : preferredSource,
    );
    if (bundle == null) {
      throw StateError(
        'Unified source metadata is missing for ${work.displayId}',
      );
    }

    final availableSourceKinds =
        bundle.sources.map((ref) => ref.source).toList(growable: false);
    final playable = bundle.playableSources;
    if (playable.isEmpty) {
      throw SourcePlaybackUnavailableException(
        sources: availableSourceKinds,
        unsupportedOnly: true,
      );
    }

    // History pins its exact origin even when missing. A global preference
    // only falls back when it cannot be selected for this work.
    final pinned = !allowFallback ||
        (preferredSource != null && availableForPlayback(bundle, preferredSource));
    Object? lastError;
    Object? selectedError;
    var attempted = 0;
    ResolvedSourceTracks? resources;
    for (final ref in _orderedRefs(playable, null)) {
      // The previous adapter can finish after the screen has stopped waiting.
      if (isCurrent != null && !isCurrent()) break;
      if (pinned && ref.source != preferredSource) continue;
      attempted++;
      final adapter = _adapterFor(ref.source);
      if (adapter == null) {
        lastError = StateError(
          'No adapter is registered for ${ref.source.label}',
        );
        continue;
      }
      try {
        // Both lists come from one HTML page. A second GET can be denied
        // even after the provider has already supplied the playable files.
        if (reader != null && (reader.source != ref || !reader.matches(registry.bundleForWork(work)))) {
          throw const FormatException('Reader target changed');
        }
        final page = reader != null
            ? await reader.readPage()
            : adapter is HentaiAsmrSourceAdapter ? await adapter.loadPage(ref) : null;
        final detail = page?.work;
        // Explicit download anchors must bypass the MP3 playback heuristic.
        if (reader != null && page != null && page.work.children?.firstOrNull?.type == 'download') {
          return ResolvedSourceTracks(
            source: ref,
            detail: page.work.copyWith(id: work.id),
            files: page.files,
            usedFallback: false,
          );
        }
        final files = page?.files ?? await adapter.loadTracks(ref);
        final usedFallback = attempted > 1 ||
            (preferredSource != null && ref.source != preferredSource);
        final indices = Map<Map, int>.identity();
        final tracks = buildAudioTracks(
          work: work,
          resolved: ResolvedSourceTracks(source: ref, files: files, usedFallback: usedFallback),
          host: host,
          token: token,
          trackIndices: indices,
        );
        if (tracks.isEmpty) {
          // A combined page can have valid metadata even without playable audio.
          if ((files.isNotEmpty && (resources?.files.isEmpty ?? true)) ||
              (resources == null && detail != null && (pinned || ref.source == reportFailureFor))) {
            resources = ResolvedSourceTracks(
              source: ref, detail: detail?.copyWith(id: work.id), files: files, usedFallback: usedFallback,
            );
          }
          lastError = StateError(
            '${ref.source.label} returned no playable tracks',
          );
          continue;
        }
        return ResolvedSourceTracks(
          source: ref,
          detail: detail?.copyWith(id: work.id),
          files: files,
          usedFallback: usedFallback,
          tracks: tracks,
          trackIndices: indices,
        );
      } catch (error) {
        lastError = error;
        // A later mirror failure must not erase the visible source's 403.
        if (ref.source == reportFailureFor) selectedError = error;
      }
    }
    throw SourcePlaybackUnavailableException(
      sources: availableSourceKinds,
      unsupportedOnly: false,
      lastError: reportFailureFor == null ? lastError : selectedError,
      resources: resources,
    );
  }

  /// Resolves raw downloadable files independently from playback. This is used
  /// by download-only providers (currently EroVoice) without ever adding them
  /// to the audio fallback chain.
  Future<ResolvedSourceDownloads> resolveDownloads(
    Work work, {
    bool alreadyHydrated = false,
    UnifiedSourceKind? preferredSource,
    bool allowFallback = true,
  }) async {
    final bundle = (alreadyHydrated ? registry.bundleForWork(work) : null) ?? await hydrateWork(work);
    if (bundle == null) {
      throw StateError(
        'Unified source metadata is missing for ${work.displayId}',
      );
    }

    final downloadable = bundle.downloadSources;
    if (downloadable.isEmpty) {
      throw StateError('This work has no downloadable source');
    }

    final downloadPreferred = preferredSource?.canDownload == true
        ? preferredSource
        : null;
    Object? lastError;
    for (final ref in _orderedRefs(downloadable, downloadPreferred)) {
      if (!allowFallback && ref.source != preferredSource) continue;
      final adapter = _adapterFor(ref.source);
      if (adapter == null) continue;
      try {
        final files = await adapter.loadTracks(ref);
        if (files.isEmpty) {
          lastError = StateError(
            '${ref.source.label} returned no downloadable files',
          );
          continue;
        }
        return ResolvedSourceDownloads(source: ref, files: files);
      } catch (error) {
        lastError = error;
      }
    }
    throw StateError(
      'No downloadable files are currently available: $lastError',
    );
  }

  List<AudioTrack> buildAudioTracks({
    required Work work,
    required ResolvedSourceTracks resolved,
    required String host,
    required String token,
    Map<Map, int>? trackIndices,
  }) {
    if (!resolved.source.source.canPlay) return const [];

    final flattened = <Map>[];

    void visit(List<dynamic> files) {
      for (final raw in files) {
        if (raw is! Map) continue;
        final file = raw;
        final children = file['children'];
        if (children is List) visit(children);
        final type = file['type']?.toString().toLowerCase();
        if (type == 'folder' || type == 'image' || type == 'text' || type == 'subtitle') continue;
        final title =
            file['title']?.toString() ?? file['name']?.toString() ?? '';
        final lower = title.toLowerCase();
        final looksAudio = type == 'audio' ||
            lower.endsWith('.mp3') ||
            lower.endsWith('.m4a') ||
            lower.endsWith('.aac') ||
            lower.endsWith('.ogg') ||
            lower.endsWith('.opus') ||
            lower.endsWith('.wav') ||
            lower.endsWith('.flac') ||
            lower.endsWith('.wma') ||
            lower.endsWith('.m4b');
        if (looksAudio) flattened.add(file);
      }
    }

    visit(resolved.files);
    final normalizedHost = AudioFileUrlResolver.serverUri(host)?.toString() ?? '';
    final ref = resolved.source;
    final native = ref.source == UnifiedSourceKind.asmrOne;
    final same = work.sourceUrl == ref.detailUrl;
    // A mirror without artwork must not inherit a signed account cover.
    final artwork = native
        ? registry.bundleFor(work.id)?.coverUrl ??
            (normalizedHost.isEmpty
                ? null
                : work.getCoverImageUrl(normalizedHost, token: token))
        : ref.coverUrl ?? (same ? work.images?.firstOrNull : null);

    final tracks = <AudioTrack>[];
    for (final entry in flattened.asMap().entries) {
      final file = entry.value;
      final hash = file['hash']?.toString();
      var url = file['mediaStreamUrl']?.toString() ??
          file['mediaDownloadUrl']?.toString() ??
          file['url']?.toString();
      if ((url == null || url.trim().isEmpty) &&
          hash != null &&
          hash.isNotEmpty &&
          normalizedHost.isNotEmpty &&
          resolved.source.source == UnifiedSourceKind.asmrOne) {
        url = '/api/media/stream/$hash';
      }
      if (url == null || url.isEmpty) continue;
      url = _resolveTrackUrl(
        url,
        source: resolved.source.source,
        normalizedHost: normalizedHost,
        token: token,
      );
      if (url == null) continue;

      final startOffset = _trackOffset(
        file['startOffset'] ?? file['segmentStart'],
      );
      final endOffset = _trackOffset(
        file['endOffset'] ?? file['segmentEnd'],
      );
      final durationValue = file['duration'];
      var duration = durationValue is num
          ? Duration(milliseconds: (durationValue.toDouble() * 1000).round())
          : null;
      if (duration == null &&
          startOffset != null &&
          endOffset != null &&
          endOffset >= startOffset) {
        duration = endOffset - startOffset;
      }
      final title = file['title']?.toString() ??
          file['name']?.toString() ??
          SourceHtmlParser.basenameFromUrl(url, entry.key);
      final headers = _trackHeaders(file['headers']);
      final rawSourceTrackId = file['sourceTrackId'] ?? file['trackId'] ?? file['id'];
      final sourceTrackId = rawSourceTrackId?.toString().trim();
      final identity = sourceTrackId != null && sourceTrackId.isNotEmpty
          ? '${resolved.source.source.id}:${resolved.source.localId}:$sourceTrackId'
          : hash ??
              '${resolved.source.source.id}:${resolved.source.localId}:${entry.key}';
      trackIndices?[file] = tracks.length;
      tracks.add(
        AudioTrack(
          id: identity,
          title: title,
          url: url,
          artist: native || same ? work.name : ref.circle,
          album: native || same ? work.title : ref.title ?? work.sourceId,
          artworkUrl: artwork,
          duration: duration,
          workId: work.id,
          hash: hash ?? identity,
          sourcePath: resolved.source.detailUrl,
          sourceKey: resolved.source.source.id,
          sourceWorkId: resolved.source.localId,
          sourceTrackId:
              sourceTrackId == null || sourceTrackId.isEmpty
                  ? (hash ?? identity)
                  : sourceTrackId,
          startOffset: startOffset,
          endOffset: endOffset,
          playbackHeaders: native ? headers : publicPlaybackHeaders(ref.source, url, headers),
        ),
      );
    }
    return tracks;
  }

  Map<String, String> _trackHeaders(Object? raw) {
    if (raw is! Map) return const {};
    final result = <String, String>{};
    for (final entry in raw.entries) {
      final key = entry.key?.toString().trim() ?? '';
      final value = entry.value?.toString() ?? '';
      if (key.isNotEmpty && value.isNotEmpty) {
        result[key] = value;
      }
    }
    return result;
  }

  Duration? _trackOffset(Object? raw) {
    if (raw == null) return null;
    if (raw is Duration) return raw;
    if (raw is num) {
      return Duration(milliseconds: (raw.toDouble() * 1000).round());
    }

    final value = raw.toString().trim();
    if (value.isEmpty) return null;
    final numeric = double.tryParse(value);
    if (numeric != null) {
      return Duration(milliseconds: (numeric * 1000).round());
    }

    final parts = value.split(':');
    if (parts.length < 2 || parts.length > 3) return null;
    final seconds = double.tryParse(parts.last);
    final minutes = int.tryParse(parts[parts.length - 2]);
    final hours = parts.length == 3 ? int.tryParse(parts.first) : 0;
    if (seconds == null || minutes == null || hours == null) return null;
    final totalMilliseconds =
        (((hours * 60 + minutes) * 60 + seconds) * 1000).round();
    return Duration(milliseconds: totalMilliseconds);
  }

  String? _resolveTrackUrl(
    String rawUrl, {
    required UnifiedSourceKind source,
    required String normalizedHost,
    required String token,
  }) {
    final url = rawUrl.trim();
    if (source == UnifiedSourceKind.asmrOne) {
      return AudioFileUrlResolver.mediaUrl(url, normalizedHost, token);
    }
    final uri = AudioFileUrlResolver.httpUri(url);
    if (uri == null || uri.origin == AudioFileUrlResolver.serverUri(normalizedHost)?.origin) {
      return null;
    }
    return url;
  }

  Future<Map<UnifiedSourceKind, UnifiedSourceHealth>> checkHealth() async {
    final result = <UnifiedSourceKind, UnifiedSourceHealth>{};
    await Future.wait(adapters.map((adapter) async {
      try {
        result[adapter.kind] = await adapter.checkHealth();
      } catch (_) {
        result[adapter.kind] = UnifiedSourceHealth.broken;
      }
    }));
    return result;
  }

  UnifiedSourceAdapter? _adapterFor(UnifiedSourceKind source) {
    for (final adapter in adapters) {
      if (adapter.kind == source) return adapter;
    }
    return null;
  }

  Iterable<UnifiedSourceRef> _orderedRefs(
    List<UnifiedSourceRef> refs,
    UnifiedSourceKind? preferred,
  ) sync* {
    final copy = [...refs]
      ..sort((a, b) => a.source.priority.compareTo(b.source.priority));
    if (preferred != null) {
      for (final ref in copy) {
        if (ref.source == preferred) yield ref;
      }
    }
    for (final ref in copy) {
      if (ref.source != preferred) yield ref;
    }
  }

  Work _catalogFallbackDetail(Work work, UnifiedWorkBundle bundle) {
    final primary = bundle.sources.isEmpty ? null : bundle.sources.first;
    final images = bundle.coverUrl == null ? work.images : [bundle.coverUrl!];
    return work.copyWith(
      images: images,
      sourceId: work.sourceId ?? primary?.canonicalId,
      sourceUrl: primary?.detailUrl ?? work.sourceUrl,
    );
  }

  bool _looksLikeProviderInterstitial(Work detail) {
    final title = SourceHtmlParser.stripTags(detail.title)
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (title.isEmpty) return false;
    return title == 'sensitive content warning' ||
        title == 'content warning' ||
        title == 'blogger' ||
        title.contains('sensitive content warning') ||
        title.contains('this blog may contain sensitive content') ||
        title.contains('before you continue');
  }

  String _canonicalKey(SourceWorkCandidate candidate) {
    final canonical = SourceHtmlParser.canonicalMatchKey(
      candidate.ref.canonicalId ?? candidate.work.sourceId,
    );
    if (canonical != null) return 'id:$canonical';

    return 'source:${candidate.ref.source.id}:${candidate.ref.localId}';
  }

  int _stableWorkId(String canonicalKey) {
    if (canonicalKey.startsWith('id:')) {
      return SourceHtmlParser.stableUnifiedWorkId(canonicalKey.substring(3));
    }
    return SourceHtmlParser.stableNegativeId('unified:$canonicalKey');
  }

  UnifiedWorkBundle _mergeGroup(String key, List<SourceWorkCandidate> candidates) {
    final firstBySource = <UnifiedSourceKind, SourceWorkCandidate>{};
    for (final candidate in candidates) {
      firstBySource.putIfAbsent(candidate.ref.source, () => candidate);
    }
    final sorted = firstBySource.values.toList()
      ..sort((a, b) => a.ref.source.priority.compareTo(b.ref.source.priority));
    final primary = sorted.first;
    final refs = sorted.map((candidate) => candidate.ref).toList();

    String? canonical;
    for (final ref in refs) {
      final value = ref.canonicalId;
      if (value != null && value.isNotEmpty) {
        canonical = value;
        break;
      }
    }

    String? cover;
    for (final ref in refs) {
      final value = ref.coverUrl;
      if (value != null && value.isNotEmpty) {
        cover = value;
        break;
      }
    }

    int? duration;
    for (final ref in refs) {
      if (ref.durationSeconds != null) {
        duration = ref.durationSeconds;
        break;
      }
    }

    final primaryWork = primary.work;
    final work = primaryWork.copyWith(
      id: _stableWorkId(key),
      sourceId: canonical ?? primaryWork.sourceId,
      sourceUrl: primary.ref.detailUrl,
      images: primaryWork.images ?? (cover == null ? null : [cover]),
      duration: primaryWork.duration ?? duration,
    );
    return UnifiedWorkBundle(
      work: work,
      canonicalKey: key,
      sources: refs,
    );
  }
}
