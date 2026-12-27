import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../models/history_record.dart';
import '../models/audio_track.dart';
import '../models/work.dart';
import '../models/download_task.dart';
import '../models/audio_tap_playlist_mode.dart';
import '../providers/auth_provider.dart';
import '../providers/audio_provider.dart';
import '../providers/history_provider.dart';
import '../services/audio_player_service.dart';
import '../services/download_service.dart';
import '../services/download_chapters.dart';
import '../services/ero_voice_file.dart';
import '../utils/local_file_url.dart';
import '../utils/source_request_headers.dart';
import 'unified_resource_files.dart';
import '../services/cache_service.dart';
import '../services/log_service.dart';
import '../services/audio_file_url_resolver.dart';
import '../services/audio_track_queue_builder.dart';
import '../screens/work_detail_screen.dart';
import '../screens/unified_work_detail_screen.dart';
import '../services/storage_service.dart';
import '../sources/unified_source_models.dart';
import '../sources/unified_source_preferences.dart';
import '../sources/unified_source_provider.dart';
import '../sources/unified_source_registry.dart';
import '../utils/string_utils.dart';
import '../utils/work_cover_prefetch.dart';
import '../providers/lyric_provider.dart';
import '../providers/work_card_display_provider.dart';
import '../utils/age_rating.dart';
import '../../l10n/app_localizations.dart';
import 'privacy_blur_cover.dart';
import 'age_rating_chip.dart';
import 'confirmation_dialog.dart';

final _log = LogService.instance;

class HistoryWorkCard extends ConsumerWidget {
  final HistoryRecord record;
  final VoidCallback? onTap;
  final String? resumeLabel;

  const HistoryWorkCard({
    super.key,
    required this.record,
    this.onTap,
    this.resumeLabel,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final authState = ref.watch(authProvider);
    final host = authState.host ?? '';
    final token = authState.token ?? '';
    final track = record.lastTrack;
    final pathSource = UnifiedSourceRegistry.sourceForUrl(track?.sourcePath);
    final source =
        UnifiedSourceKind.values.where((kind) => kind.id == track?.sourceKey).firstOrNull ??
        pathSource ??
        UnifiedSourceRegistry.sourceForUrl(record.work.sourceUrl);
    final isUnifiedExternal =
        record.work.id < 0 || (source != null && source != UnifiedSourceKind.asmrOne);
    final hasSourcePath = isUnifiedExternal && pathSource != null && pathSource == source;
    final work = hasSourcePath ? record.work.copyWith(sourceUrl: track!.sourcePath) : record.work;
    final showAgeRating = ref.watch(workCardDisplayProvider).showAgeRating;
    final needsFile = track != null && track.url.isEmpty;
    final missing = needsFile && (track.workId != work.id || playableSavedTrack(ref, track) == null);
    final canResume =
        track != null &&
        !missing &&
        (source != UnifiedSourceKind.eroVoice ||
            (record.lastPositionMs > 0 &&
                track.workId == work.id &&
                EroVoiceFile.audio.contains(
                  EroVoiceFile.extension(
                    ref
                            .watch(unifiedOfflineProvider((work.id, UnifiedSourceKind.eroVoice)))
                            .valueOrNull?[track.hash] ??
                        '',
                  ),
                )));
    if (resumeLabel != null) {
      if (!canResume || record.lastPositionMs <= 0) return const SizedBox.shrink();
      return TextButton(
        onPressed: () => isUnifiedExternal || needsFile
            ? _resumeUnifiedPlayback(context, ref, work, source)
            : _resumePlayback(context, ref),
        child: Text(resumeLabel!),
      );
    }
    final unifiedBundle = isUnifiedExternal
        ? UnifiedSourceRegistry.instance.ensureFromWork(
            work,
            origin: source,
            sourceWorkId: hasSourcePath ? track?.sourceWorkId : null,
          )
        : null;

    final httpHeaders = isUnifiedExternal
        ? null
        : StorageService.serverCookieHeaders;
    final initialCoverImageProvider = isUnifiedExternal || host.isEmpty
        ? null
        : createWorkCoverImageProvider(
            work: work,
            host: host,
            token: token,
          );
    final directCover = isUnifiedExternal
        ? (unifiedBundle?.coverUrl ??
            (work.images?.isNotEmpty == true ? work.images!.first : null))
        : null;

    return Card(
      clipBehavior: Clip.antiAlias,
      elevation: 2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
      ),
      child: InkWell(
        onTap: () {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) => isUnifiedExternal
                  ? UnifiedWorkDetailScreen(work: work, historySource: source)
                  : WorkDetailScreen(
                      work: work,
                      initialCoverImageProvider: initialCoverImageProvider,
                    ),
            ),
          );
        },
        onLongPress: () {
          showCommonConfirmationDialog(
            context: context,
            title: S.of(context).deleteRecord,
            content: Text(S.of(context).deletePlayRecordConfirm(work.title)),
            confirmLabel: S.of(context).delete,
            variant: ConfirmationDialogVariant.danger,
          ).then((confirmed) {
            if (confirmed) {
              ref.read(historyProvider.notifier).remove(work.id);
            }
          });
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Hero(
                    tag: 'work_cover_${work.id}',
                    child: Material(
                      color: Colors.transparent,
                      child: PrivacyBlurCover(
                        child: _HistoryCover(
                          work: work,
                          host: host,
                          token: token,
                          directCover: directCover,
                          httpHeaders: httpHeaders,
                          isUnifiedExternal: isUnifiedExternal,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: Container(
                      height: 60,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.transparent,
                            Colors.black.withValues(alpha: 0.7),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (showAgeRating && AgeRatingFormatter.hasValue(work.age))
                    Positioned(
                      top: 8,
                      right: 8,
                      child: AgeRatingChip(age: work.age, compact: true),
                    ),
                  if (missing)
                    Positioned(
                      left: 8,
                      bottom: 8,
                      right: 8,
                      child: Material(
                        color: Theme.of(context).colorScheme.surfaceContainerHighest,
                        child: Text(
                          Localizations.localeOf(context).languageCode == 'id' ? 'Belum diunduh' : 'Not downloaded',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.labelMedium,
                        ),
                      ),
                    ),
                  if (canResume)
                    Positioned(
                      right: 8,
                      bottom: 8,
                      child: Material(
                        color: Theme.of(context).colorScheme.primary,
                        shape: const CircleBorder(),
                        elevation: 4,
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: () => isUnifiedExternal || needsFile
                              ? _resumeUnifiedPlayback(context, ref, work, source)
                              : _resumePlayback(context, ref),
                          child: Padding(
                            padding: const EdgeInsets.all(10.0),
                            child: Icon(
                              Icons.play_arrow,
                              size: 24,
                              color: Theme.of(context).colorScheme.onPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    work.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 4),
                  if (record.lastTrack != null)
                    Builder(
                      builder: (context) {
                        final lastTrack = record.lastTrack!;
                        final int? trackDurationMs =
                            lastTrack.duration?.inMilliseconds;
                        final double progressValue =
                            trackDurationMs != null && trackDurationMs > 0
                                ? (record.lastPositionMs / trackDurationMs)
                                    .clamp(0.0, 1.0)
                                : 0.0;

                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              lastTrack.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: Theme.of(context).colorScheme.secondary,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  '${formatDuration(Duration(milliseconds: record.lastPositionMs))} / ${formatDuration(lastTrack.duration ?? Duration.zero)}',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.w500,
                                    color:
                                        Theme.of(context).colorScheme.primary,
                                  ),
                                ),
                                if (record.playlistTotal > 0)
                                  Text(
                                    '${record.playlistIndex + 1} / ${record.playlistTotal}',
                                    style: TextStyle(
                                      fontSize: 10,
                                      color:
                                          Theme.of(context).colorScheme.outline,
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            LinearProgressIndicator(
                              value: progressValue,
                              backgroundColor: Theme.of(context)
                                  .colorScheme
                                  .surfaceContainerHighest,
                              color: Theme.of(context).colorScheme.primary,
                              minHeight: 3,
                              borderRadius: BorderRadius.circular(1.5),
                            ),
                          ],
                        );
                      },
                    )
                  else
                    Text(
                      S.of(context).notPlayedYet,
                      style: TextStyle(
                        fontSize: 11,
                        color: Theme.of(context).colorScheme.outline,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _resumePlayback(BuildContext context, WidgetRef ref) async {
    final work = record.work;
    final l10n = S.of(context);
    final authState = ref.read(authProvider);
    final host = authState.host ?? '';
    final token = authState.token ?? '';

    final apiService = ref.read(kikoeruApiServiceProvider);
    List<dynamic> allFiles = [];
    try {
      allFiles = await apiService.getWorkTracks(work.id);
      ref.read(fileListControllerProvider.notifier).updateFiles(
            allFiles,
            workId: work.id,
          );
    } catch (e) {
      _log.captureOutput('Failed to update file list: ${e.runtimeType}');

      try {
        final tasks = await DownloadService.instance.getWorkTasks(work.id);
        if (tasks.isNotEmpty) {
          final downloadedFiles = tasks
              .where((t) => t.status == DownloadStatus.completed)
              .map((t) => {
                    'title': t.fileName,
                    'name': t.fileName,
                    'hash': t.hash,
                    'type': 'file',
                  })
              .toList();

          if (downloadedFiles.isNotEmpty) {
            allFiles = downloadedFiles;
            ref.read(fileListControllerProvider.notifier).updateFiles(
                  allFiles,
                  workId: work.id,
                );
          }
        }
      } catch (e2) {
        _log.captureOutput('Failed to load downloaded files: ${e2.runtimeType}');
      }
    }

    if (allFiles.isEmpty) {
      if (record.lastTrack != null) {
        try {
          await AudioPlayerService.instance.updateQueue([record.lastTrack!]);
          await AudioPlayerService.instance
              .seek(Duration(milliseconds: record.lastPositionMs));
          await AudioPlayerService.instance.play();
          ref.read(miniPlayerVisibilityProvider.notifier).show();
          ref.read(historyProvider.notifier).addOrUpdate(work);
        } catch (e) {
          _log.captureOutput('Failed to resume playback: ${e.runtimeType}');
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(l10n.playbackFailed(e.toString()))),
            );
          }
        }
      }
      return;
    }

    List<dynamic> getSiblingAudioFiles(List<dynamic> files) {
      bool isTargetFile(dynamic file) {
        if (file['type'] == 'folder') return false;
        final fileHash = file['hash'];
        final fileName = file['title'] ?? file['name'];

        if (record.lastTrack!.hash != null &&
            fileHash == record.lastTrack!.hash) {
          return true;
        }
        return fileName == record.lastTrack!.title;
      }

      List<dynamic> extractAudioFiles(List<dynamic> list) {
        return list.where((file) {
          if (file['type'] == 'folder') return false;
          final name = file['title'] ?? file['name'] ?? '';
          final ext = name.split('.').last.toLowerCase();
          return ['mp3', 'wav', 'flac', 'm4a', 'aac', 'ogg'].contains(ext);
        }).toList();
      }

      for (final file in files) {
        if (file['type'] == 'folder') {
          if (file['children'] != null) {
            final children = file['children'] as List<dynamic>;
            if (children.any(isTargetFile)) {
              return extractAudioFiles(children);
            }
            final result = getSiblingAudioFiles(children);
            if (result.isNotEmpty) return result;
          }
        } else if (isTargetFile(file)) {
          return extractAudioFiles(files);
        }
      }

      return [];
    }

    List<dynamic> audioFiles = getSiblingAudioFiles(allFiles);

    if (audioFiles.isEmpty) {
      List<dynamic> flattenAudioFiles(List<dynamic> files) {
        final List<dynamic> result = [];
        for (final file in files) {
          if (file['type'] == 'folder') {
            if (file['children'] != null) {
              result.addAll(flattenAudioFiles(file['children']));
            }
          } else {
            final name = file['title'] ?? file['name'] ?? '';
            final ext = name.split('.').last.toLowerCase();
            if (['mp3', 'wav', 'flac', 'm4a', 'aac', 'ogg'].contains(ext)) {
              result.add(file);
            }
          }
        }
        return result;
      }

      audioFiles = flattenAudioFiles(allFiles);
    }

    final downloadService = DownloadService.instance;

    String? coverUrl;
    if (host.isNotEmpty) {
      String normalizedUrl = host;
      if (!host.startsWith('http://') && !host.startsWith('https://')) {
        normalizedUrl = 'https://$host';
      }
      coverUrl = token.isNotEmpty
          ? '$normalizedUrl/api/cover/${work.id}?token=$token'
          : '$normalizedUrl/api/cover/${work.id}';
    }

    final audioUrlResolver = AudioFileUrlResolver(
      resolveDownloadedPath: downloadService.getDownloadedFilePath,
      downloadRootPath: () async {
        final downloadDir = await downloadService.getDownloadDirectory();
        return downloadDir.path;
      },
      resolveCachedAudioPath: CacheService.getCachedAudioFile,
    );
    final vaNames = work.vas?.map((va) => va.name).toList() ?? [];
    final artistInfo = vaNames.isNotEmpty ? vaNames.join(', ') : null;
    final queue = await const AudioTrackQueueBuilder().build(
      audioFiles: audioFiles,
      selectedFile:
          record.lastTrack ?? (audioFiles.isNotEmpty ? audioFiles.first : null),
      resolveUrl: (file) => audioUrlResolver.resolveOnline(
        file: file,
        workId: work.id,
        host: host,
        token: token,
        downloadedFiles: const {},
        fileRelativePaths: const {},
      ),
      workId: work.id,
      albumTitle: work.title,
      unknownTitle: l10n.unknown,
      artist: artistInfo,
      artworkUrl: coverUrl,
    );

    var tracks = queue.tracks;
    var index = queue.startIndex;

    if (tracks.isEmpty && record.lastTrack != null) {
      tracks = [record.lastTrack!];
      index = 0;
    }

    if (tracks.isNotEmpty) {
      try {
        await AudioPlayerService.instance
            .updateQueue(tracks, startIndex: index);
        await AudioPlayerService.instance
            .seek(Duration(milliseconds: record.lastPositionMs));
        await AudioPlayerService.instance.play();
        ref.read(miniPlayerVisibilityProvider.notifier).show();
        ref.read(historyProvider.notifier).addOrUpdate(work);
      } catch (e) {
        _log.captureOutput('Failed to resume playback: ${e.runtimeType}');
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(l10n.playbackFailed(e.toString()))),
          );
        }
      }
    }
  }

  Future<void> _resumeUnifiedPlayback(
    BuildContext context,
    WidgetRef ref,
    Work work,
    UnifiedSourceKind? source,
  ) async {
    final lastTrack = record.lastTrack!;
    final authState = ref.read(authProvider);
    final host = authState.host ?? '';
    final token = authState.token ?? '';
    final l10n = S.of(context);

    // Do not resolve a network stream or fall back to a historical URL for
    // a download-only work. Verify the same task again at the time of use.
    if (source == UnifiedSourceKind.eroVoice || lastTrack.url.isEmpty) {
      try {
        final path = await ref
            .read(unifiedDownloadsProvider)
            .getDownloadedFilePath(work.id, lastTrack.hash);
        if (!context.mounted) return;
        if (path == null ||
            (source == UnifiedSourceKind.eroVoice && !EroVoiceFile.audio.contains(EroVoiceFile.extension(path)))) {
          ref.invalidate(unifiedOfflineProvider((work.id, source ?? UnifiedSourceKind.asmrOne)));
          return;
        }
        final controller = ref.read(audioPlayerControllerProvider.notifier);
        await controller.playTracks(
          [lastTrack.copyWith(url: LocalFileUrl.fromPath(path), playbackHeaders: const {})],
          work: work,
          playlistMode: AudioTapPlaylistMode.replaceQueue,
        );
        if (controller.currentTrack?.hash == lastTrack.hash) {
          await controller.seek(Duration(milliseconds: record.lastPositionMs));
        }
      } catch (_) {
        if (context.mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(l10n.playbackFailed(lastTrack.title))));
        }
      }
      return;
    }

    try {
      List<AudioTrack>? local;
      if (source?.canDownload == true && source != UnifiedSourceKind.asmrOne) {
        final disk = ref.read(unifiedDownloadsProvider);
        for (final task in disk.tasks) {
          if (task.workId != work.id || task.status != DownloadStatus.completed ||
              task.chapters?['source'] != source!.id || task.chapters?['work'] != lastTrack.sourceWorkId ||
              (!task.isHls && (!lastTrack.isSegmented ||
                  task.hash != lastTrack.hash && task.chapters?['media'] != lastTrack.hash))) {
            continue;
          }
          String? path;
          try {
            path = await disk.getDownloadedFilePath(task.workId, task.hash);
          } catch (_) {
            // Storage may be unmounted. Resolve this mirror normally.
          }
          if (!context.mounted) return;
          if (path == null) continue;
          final parts = localChapters(task, path, detailUrl: lastTrack.sourcePath);
          if (_resumeIndex(parts, lastTrack) != null) {
            local = parts;
            break;
          }
        }
      }
      final tracks = local ?? (await ref.read(unifiedSourceServiceProvider).resolveTracks(
        work,
        preferredSource:
            source ?? await UnifiedSourcePreferences.loadPreferredSource(),
        allowFallback: source == null,
        host: host,
        token: token,
      )).tracks;
      final index = _resumeIndex(tracks, lastTrack);
      if (index == null) {
        throw StateError('The saved track could not be identified');
      }

      if (!context.mounted) return;
      final controller = ref.read(audioPlayerControllerProvider.notifier);
      await controller.playTracks(
        tracks,
        startIndex: index,
        work: work,
        playlistMode: AudioTapPlaylistMode.replaceQueue,
      );
      await controller.seek(
        Duration(milliseconds: record.lastPositionMs),
      );
    } catch (error) {
      _log.captureOutput('Failed to resume unified playback: ${error.runtimeType}');

      // Last-known URL is still a useful final fallback if the provider parser
      // is temporarily unavailable but the previously resolved media remains
      // reachable.
      if (!context.mounted) return;
      try {
        final player = ref.read(audioPlayerServiceProvider);
        final uri = AudioFileUrlResolver.httpUri(lastTrack.url);
        if (uri != null && uri.origin == AudioFileUrlResolver.serverUri(host)?.origin) {
          throw StateError('External track points to the account server');
        }
        await player.updateQueue([
          lastTrack.copyWith(
            playbackHeaders: publicPlaybackHeaders(source, lastTrack.url, lastTrack.playbackHeaders),
          ),
        ]);
        await player.seek(Duration(milliseconds: record.lastPositionMs));
        await player.play();
        if (context.mounted) {
          ref.read(miniPlayerVisibilityProvider.notifier).show();
        }
        return;
      } catch (fallbackError) {
        _log.captureOutput(
          'Failed to resume unified last-known track: ${fallbackError.runtimeType}',
        );
      }

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.playbackFailed(error.toString()))),
        );
      }
    }
  }

  // A media hash can cover many chapters. Never use a matching title or hash
  // to override an explicit chapter identity or cross a source/work boundary.
  int? _resumeIndex(List<AudioTrack> tracks, AudioTrack saved) {
    var candidates = tracks.asMap().keys.where((i) {
      final track = tracks[i];
      return (saved.sourceKey?.isNotEmpty != true ||
              track.sourceKey == saved.sourceKey) &&
          (saved.sourceWorkId?.isNotEmpty != true ||
              track.sourceWorkId == saved.sourceWorkId);
    });
    // The Unified builder also stores the media hash as a missing track ID.
    if (saved.sourceTrackId?.isNotEmpty == true &&
        saved.sourceTrackId != saved.hash) {
      candidates = candidates.where(
        (i) => tracks[i].sourceTrackId == saved.sourceTrackId,
      );
      if (candidates.length <= 1) return candidates.singleOrNull;
    } else if (saved.id.isNotEmpty && saved.id != saved.hash) {
      final byId =
          candidates.where((i) => tracks[i].id == saved.id).singleOrNull;
      if (byId != null) return byId;
    }
    // For older records, narrow the media matches before using weaker hints.
    if (saved.hash?.isNotEmpty == true) {
      final byHash = candidates.where((i) => tracks[i].hash == saved.hash);
      if (byHash.length == 1 && saved.startOffset == null) return byHash.single;
      if (byHash.isNotEmpty) candidates = byHash;
    }
    if (saved.startOffset != null) {
      candidates = candidates.where(
        (i) => tracks[i].startOffset == saved.startOffset,
      );
      if (candidates.length <= 1) return candidates.singleOrNull;
    }
    if (saved.title.trim().isEmpty) return null;
    return candidates.where((i) => tracks[i].title == saved.title).singleOrNull;
  }
}

class _HistoryCover extends StatelessWidget {
  final dynamic work;
  final String host;
  final String token;
  final String? directCover;
  final Map<String, String>? httpHeaders;
  final bool isUnifiedExternal;

  const _HistoryCover({
    required this.work,
    required this.host,
    required this.token,
    required this.directCover,
    required this.httpHeaders,
    required this.isUnifiedExternal,
  });

  @override
  Widget build(BuildContext context) {
    final url = isUnifiedExternal
        ? directCover
        : work.getCoverImageUrl(host, token: token).toString();
    if (url == null || url.trim().isEmpty) {
      return Container(
        color: Colors.grey[200],
        child: const Center(
          child: Icon(Icons.graphic_eq, color: Colors.grey, size: 42),
        ),
      );
    }

    return CachedNetworkImage(
      imageUrl: url,
      httpHeaders: httpHeaders,
      cacheKey: isUnifiedExternal ? 'unified_history_${work.id}_$url' : 'work_cover_${work.id}',
      fit: BoxFit.cover,
      placeholder: (context, value) => Container(
        color: Colors.grey[200],
        child: const Center(child: Icon(Icons.image, color: Colors.grey)),
      ),
      errorWidget: (context, value, error) => Container(
        color: Colors.grey[200],
        child: const Center(
          child: Icon(Icons.broken_image, color: Colors.grey),
        ),
      ),
    );
  }
}
