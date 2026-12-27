part of 'download_service.dart';

class HlsMedia {
  HlsMedia(this.work, this.ref, this.tracks, this.subtitle);
  final Work work;
  final UnifiedSourceRef ref;
  final List<AudioTrack> tracks;
  final Uri? subtitle;
  AudioTrack get audio => tracks.first;
  String get revision => hlsDigest(audio.url);
  String get hash =>
      '${ref.source.id}:${work.id}:hls:${hlsDigest(jsonEncode([ref.localId, audio.sourceTrackId]))}';

  static Iterable<HlsMedia> from(Work work, ResolvedSourceTracks resolved) sync* {
    final ref = resolved.source;
    if (!ref.source.canDownload || !ref.source.canPlay || ref.source == UnifiedSourceKind.asmrOne) return;
    final seen = <String>{};
    for (final t in resolved.tracks) {
      final url = Uri.tryParse(t.url);
      if (url == null ||
          !url.path.toLowerCase().endsWith('.m3u8') ||
          !seen.add(t.url) ||
          t.sourceKey != ref.source.id ||
          t.sourceWorkId != ref.localId ||
          t.sourceTrackId == null ||
          t.hash == null) {
        continue;
      }
      final tracks = resolved.tracks.where((a) => a.url == t.url).toList();
      if (tracks.any((a) => a.hash != t.hash || a.sourceTrackId == null)) continue;
      final sub = resolved.files.whereType<Map>().where((f) => f['type'] == 'subtitle').firstOrNull;
      final link = sub?['mediaDownloadUrl'] ?? sub?['mediaStreamUrl'] ?? sub?['url'];
      yield HlsMedia(work, ref, tracks, link is String ? Uri.tryParse(link) : null);
    }
  }

  HlsSession session(CancelToken token, {int speed = 0}) =>
      HlsSession(ref.source, Uri.parse(audio.url), audio.playbackHeaders, token, bytesPerSecond: speed);

  Future<List<HlsPlaylist>> probe(CancelToken token) async {
    final client = session(token);
    try {
      return await client.load(probe: true).timeout(const Duration(seconds: 30));
    } finally {
      client.close();
    }
  }

  DownloadTask task(HlsPlaylist media, bool vpn) {
    final page = Uri.parse(ref.detailUrl);
    final id = RegExp(r'^[\w.-]{1,128}$');
    if (!id.hasMatch(ref.localId) ||
        tracks.any((t) => !id.hasMatch(t.sourceTrackId!)) ||
        page.scheme != 'https' ||
        page.userInfo.isNotEmpty ||
        page.hasPort ||
        UnifiedSourceRegistry.sourceForUrl(ref.detailUrl) != ref.source) {
      throw HlsFailure.origin;
    }
    final code = ref.canonicalId ?? work.sourceId;
    final canonical = code != null && RegExp(r'^(RJ|BJ|VJ)\d+$', caseSensitive: false).hasMatch(code)
        ? code
        : null;
    final title = work.title;
    final name = DownloadFilePathService.safePathSegment(
      '${canonical ?? work.id} - ${String.fromCharCodes(title.runes.take(44)).replaceAll(RegExp(r'[%?#]'), '_')} - ${hash.substring(hash.length - 8)}.m4a',
    );
    final file = '${ref.source.label}/$name';
    final metadata = Work(
      id: work.id,
      title: title,
      name: work.name,
      vas: work.vas,
      tags: work.tags,
      description: work.description,
      sourceId: canonical,
      sourceUrl: '${page.origin}${page.path}',
      age: work.age,
      duration: (media.duration / 1000).round(),
      release: work.release,
      rateAverage: work.rateAverage,
    ).toJson()..removeWhere((_, v) => v == null);
    return DownloadTask(
      id: DownloadTask.createId(workId: work.id, hash: hash, fileName: file),
      workId: work.id,
      workTitle: title,
      fileName: file,
      downloadUrl: '',
      hash: hash,
      totalBytes: media.estimate(0, 0),
      createdAt: DateTime.now(),
      workMetadata: metadata,
      hls: {
        'metadata': metadata,
        'rate': media.rate,
        'signature': media.signature,
        'vpn': vpn,
        'duration': media.duration,
        'count': media.parts.length,
        'done': 0,
      },
      chapters: {
        'source': ref.source.id,
        'work': ref.localId,
        'media': hash,
        'rows': [
          for (final t in tracks)
            {
              'id': t.sourceTrackId,
              'title': t.title,
              'start': t.segmentStart.inMilliseconds,
              if (t.segmentEnd != null) 'end': t.segmentEnd!.inMilliseconds,
            },
        ],
      },
    );
  }
}

/// One HLS worker shares the existing queue and its pause/delete barriers.
/// Direct files retain their independent concurrency policy.
class HlsQueue {
  HlsQueue._(this.queue);
  final DownloadService queue;
  final _offers = <String, HlsMedia>{};
  final _adding = <String>{};
  final _verified = <String, (DateTime, DateTime, String)>{};
  UnifiedSourceService Function()? _sources;
  bool Function()? _vpn;
  String? _running;
  Timer? _timer;
  StreamSubscription<ConnectivityResult>? _network;
  bool wifiOnly = false, night = false, _wifi = false;
  int speed = 0;
  bool get _scheduled => !night || DateTime.now().hour < 6;
  bool get ready => _sources != null && _running == null && _scheduled && (!wifiOnly || _wifi);
  Future<bool> canProbe() async => !wifiOnly || await downloadTools.invokeMethod<bool>('hlsWifi') == true;
  static const _channel = MethodChannel('hiraukan/hls');

  void bind(UnifiedSourceService Function() sources, bool Function() vpn) {
    _sources = sources;
    _vpn = vpn;
    wifiOnly = StorageService.getBool('hls_wifi') == true;
    night = StorageService.getBool('hls_night') == true;
    speed = StorageService.getInt('hls_speed') ?? 0;
    _channel.setMethodCallHandler((call) async {
      final id = _running;
      if (id == null ||
          call.arguments != id ||
          !queue._tasks.any((t) => t.id == id && t.status == DownloadStatus.downloading)) {
        return;
      }
      if (call.method == 'pause') await queue.pauseTask(id);
      if (call.method == 'cancel') await queue.deleteTask(id);
    });
    _network ??= Connectivity().onConnectivityChanged.listen((_) => refresh());
    _timer ??= Timer.periodic(const Duration(seconds: 15), (_) {
      if (queue._tasks.any(
        (t) => t.isHls && (t.status == DownloadStatus.pending || t.status == DownloadStatus.downloading),
      )) {
        unawaited(refresh());
      }
    });
    unawaited(refresh());
  }

  Future<void> settings(bool wifi, bool overnight, int limit) async {
    wifiOnly = wifi;
    night = overnight;
    speed = limit;
    await StorageService.setBool('hls_wifi', wifiOnly);
    await StorageService.setBool('hls_night', night);
    await StorageService.setInt('hls_speed', speed);
    await refresh();
  }

  int _revision = 0;
  Future<void> refresh() async {
    final revision = ++_revision;
    var wifi = false;
    if (wifiOnly) {
      try {
        wifi = await downloadTools.invokeMethod<bool>('hlsWifi') == true;
      } catch (_) {
        // Unknown transport is not Wi-Fi.
      }
    }
    if (revision != _revision || queue._isDisposing) return;
    _wifi = wifi;
    if (!_scheduled || wifiOnly && !_wifi) {
      final current = queue._tasks
          .where((t) => t.id == _running && t.status == DownloadStatus.downloading)
          .firstOrNull;
      if (current != null) {
        queue._updateTask(current.copyWith(status: DownloadStatus.pending), immediate: true);
        queue._cancelTokens[current.id]?.cancel();
      }
    } else {
      await queue._processQueue();
    }
  }

  void dispose() {
    _timer?.cancel();
    _network?.cancel();
    if (_sources != null) _channel.setMethodCallHandler(null);
    _offers.clear();
  }

  Future<bool> valid(File file, DownloadTask task) async {
    final digest = task.hls?['digest'];
    if (digest is! String) return false;
    final stat = await file.stat();
    final key = (stat.modified, stat.changed, digest);
    if (_verified[file.path] == key) return true;
    if ((await sha256.bind(file.openRead()).first).toString() != digest) return false;
    _verified[file.path] = key;
    return true;
  }

  Future<File> _destination(DownloadTask task) async {
    final root = await queue._getWorkDownloadDirectory(task.workId);
    final path = DownloadFilePathService.localPathForRelativePath(rootPath: root, relativePath: task.fileName);
    final file = File(path);
    if (await FileSystemEntity.isLink(root) ||
        await FileSystemEntity.isLink(file.parent.path) ||
        await FileSystemEntity.isLink(path)) {
      throw HlsFailure.storage;
    }
    await file.parent.create(recursive: true);
    return file;
  }

  Future<void> clean(DownloadTask task) async {
    _offers.remove(task.id);
    final file = await _destination(task);
    for (final suffix in ['.hls.downloading', '.mux.downloading', '.vtt.downloading']) {
      final temp = File('${file.path}$suffix');
      if (await temp.exists()) await temp.delete();
    }
  }

  Future<void> add(HlsMedia offer, HlsPlaylist media) async {
    if (_sources == null || VpnRoute.blocked) throw HlsFailure.route;
    final task = offer.task(media, _vpn!());
    if (!_adding.add(task.id)) return;
    try {
      final existing = queue._tasks.where((t) => t.id == task.id).firstOrNull;
      if (existing != null) {
        if (existing.status == DownloadStatus.completed) {
          if (await queue.getDownloadedFilePath(task.workId, task.hash) != null) return;
          if (!queue._tasks.any((t) => identical(t, existing))) return;
          if (queue._tasks.any(
            (t) =>
                t.workId == existing.workId &&
                t.id != existing.id &&
                DownloadFilePathService.safeRelativePath(t.fileName) == existing.fileName,
          )) {
            throw HlsFailure.storage;
          }
          if ((await queue.availableBytes() ?? 0) < storageReserve + task.totalBytes! * 2) {
            throw HlsFailure.space;
          }
          // Only replace a broken file already owned by this exact job.
          await queue.deleteTask(existing.id);
        } else {
          _offers[task.id] = offer;
          await queue.resumeTask(existing.id);
          return;
        }
      }
      final file = await _destination(task);
      if (await file.exists() || queue._tasks.any((t) => t.workId == task.workId && t.fileName == task.fileName)) {
        throw HlsFailure.storage;
      }
      if ((await queue.availableBytes() ?? 0) < storageReserve + task.totalBytes! * 2) throw HlsFailure.space;
      if (Platform.isAndroid) await KikoFluNotificationService.instance.requestLocalPermission();
      if (VpnRoute.blocked || queue._isDisposing) throw HlsFailure.route;
      queue._tasks.add(task);
      try {
        await queue._saveTasks(requireSuccess: true);
      } catch (_) {
        queue._tasks.remove(task);
        throw HlsFailure.storage;
      }
      _offers[task.id] = offer;
      queue._emitTasks();
      await refresh();
    } finally {
      _adding.remove(task.id);
    }
  }

  Future<HlsMedia> _resolve(DownloadTask task) async {
    final service = _sources!();
    final work = Work.fromJson(jsonDecode(jsonEncode(task.workMetadata)));
    final kind = UnifiedSourceKind.values.singleWhere((s) => s.id == task.chapters!['source']);
    if (UnifiedSourceRegistry.sourceForUrl(work.sourceUrl) != kind ||
        !kind.canDownload ||
        !kind.canPlay ||
        kind == UnifiedSourceKind.asmrOne) {
      throw HlsFailure.origin;
    }
    final ref = UnifiedSourceRef(
      source: kind,
      localId: task.chapters!['work'],
      detailUrl: work.sourceUrl!,
      canonicalId: work.sourceId,
      title: work.title,
      durationSeconds: work.duration,
    );
    final adapter = service.adapters.where((a) => a.kind == kind).firstOrNull;
    if (adapter == null) throw HlsFailure.origin;
    final files = await adapter.loadTracks(ref).timeout(extensionLoadTimeout);
    final resolved = ResolvedSourceTracks(source: ref, files: files, usedFallback: false);
    final tracks = service.buildAudioTracks(work: work, resolved: resolved, host: '', token: '');
    final media = HlsMedia.from(
      work,
      ResolvedSourceTracks(source: ref, files: files, tracks: tracks, usedFallback: false),
    ).where((m) => m.hash == task.hash).singleOrNull;
    if (media == null) throw HlsFailure.changed;
    return media;
  }

  Future<void> _notify(DownloadTask task) async {
    if (!Platform.isAndroid) return;
    final id = StorageService.getBool('locale_follow_system') == true
        ? Platform.localeName.startsWith('id')
        : (StorageService.getString('locale_language') ?? 'id') == 'id';
    try {
      await downloadTools.invokeMethod<void>('hlsProgress', {
        'id': task.id,
        'percent': (task.progress * 100).floor(),
        'indonesian': id,
      });
    } catch (_) {
      throw HlsFailure.background;
    }
  }

  Future<void> start(DownloadTask task) async {
    _running = task.id;
    final token = queue._cancelTokens[task.id] = CancelToken();
    final route = VpnRoute.generation;
    bool current() =>
        !token.isCancelled &&
        !queue._isDisposing &&
        queue._tasks.any((t) => t.id == task.id && t.status == DownloadStatus.downloading);
    void check() {
      if (!current() || route != VpnRoute.generation || VpnRoute.blocked || task.hls!['vpn'] == true && !_vpn!()) {
        throw HlsFailure.route;
      }
    }

    task = task.copyWith(status: DownloadStatus.downloading);
    queue._updateTask(task, immediate: true);
    File? mux;
    try {
      check();
      await _notify(task);
      final file = await _destination(task);
      final part = File('${file.path}.hls.downloading');
      mux = File('${file.path}.mux.downloading');
      if (await FileSystemEntity.isLink(part.path) || await FileSystemEntity.isLink(mux.path)) {
        throw HlsFailure.storage;
      }
      if (await mux.exists()) await mux.delete();
      // A kill between the atomic rename and the completed-state save
      // leaves a verified digest on the last durable checkpoint.
      if (await file.exists()) {
        if (!await valid(file, task)) throw HlsFailure.storage;
        final length = await file.length();
        check();
        queue._updateTask(
          task.copyWith(
            totalBytes: length,
            downloadedBytes: length,
            status: DownloadStatus.completed,
            completedAt: DateTime.now(),
          ),
          immediate: true,
        );
        await clean(task);
        return;
      }
      var offer = _offers.remove(task.id);
      var percent = -1;
      for (var attempt = 0; ; attempt++) {
        check();
        offer ??= await _resolve(task);
        check();
        final client = offer.session(token, speed: speed);
        try {
          final media = (await client.load(rate: task.hls!['rate'])).single;
          if (media.signature != task.hls!['signature']) {
            if (task.hls!['done'] != 0) throw HlsFailure.changed;
            task = task.copyWith(
              hls: {
                ...task.hls!,
                'count': media.parts.length,
                'signature': media.signature,
                'duration': media.duration,
              },
            );
          }
          await transferHls(
            session: client,
            media: media,
            partial: part,
            done: task.hls!['done'],
            bytes: task.downloadedBytes,
            signature: task.hls!['signature'],
            free: queue.availableBytes,
            checkpoint: (p) async {
              check();
              task = task.copyWith(
                downloadedBytes: p.bytes,
                totalBytes: p.estimate,
                hls: {...task.hls!, 'done': p.done},
              );
              queue._updateTask(task);
              await queue._saveTasks(requireSuccess: true);
              check();
              final next = (task.progress * 100).floor();
              if (next != percent) {
                percent = next;
                await _notify(task);
              }
            },
          );
          check();
          await packageHls(part, mux, media.duration, token);
          check();
          final digest = (await sha256.bind(mux.openRead()).first).toString();
          final size = await mux.length();
          final metadata = Map<String, dynamic>.from(task.workMetadata!);
          final sub = media.subtitles ?? offer.subtitle;
          if (sub != null) {
            final text = await client.subtitles(sub);
            final temp = File('${file.path}.vtt.downloading');
            if (await FileSystemEntity.isLink(temp.path)) throw HlsFailure.storage;
            await temp.writeAsString(text, flush: true);
            check();
            final sidecar = File(p.setExtension(file.path, '.vtt'));
            if (!await sidecar.exists()) queue._publishNew(temp, sidecar);
            metadata['has_subtitle'] = true;
          }
          final cover = offer.work.images?.firstOrNull ?? offer.ref.coverUrl;
          if (await _cover(file.parent.parent, cover, token)) metadata['localCoverPath'] = 'cover.jpg';
          check();
          final metaFile = queue._workMetadataFile(file.parent.parent);
          if (!await metaFile.exists()) {
            await metaFile.create(exclusive: true);
            await metaFile.writeAsString(jsonEncode(metadata), flush: true);
          }
          check();
          task = task.copyWith(
            workMetadata: metadata,
            hls: {...task.hls!, 'digest': digest, 'metadata': metadata},
          );
          queue._updateTask(task);
          await queue._saveTasks(requireSuccess: true);
          check();
          queue._publishNew(mux, file);
          queue._updateTask(
            task.copyWith(
              totalBytes: size,
              downloadedBytes: size,
              status: DownloadStatus.completed,
              completedAt: DateTime.now(),
            ),
            immediate: true,
          );
          await queue._saveTasks(requireSuccess: true);
          await clean(task);
          break;
        } on HlsFailure catch (error) {
          if (error != HlsFailure.expired || attempt >= 1) rethrow;
          offer = null;
        } finally {
          client.close();
        }
      }
    } catch (error) {
      if (current()) {
        final failure = error is HlsFailure
            ? error
            : error is FormatException
            ? HlsFailure.playlist
            : error is FileSystemException || error is PlatformException
            ? HlsFailure.storage
            : HlsFailure.network;
        if (const {
          HlsFailure.corrupt,
          HlsFailure.changed,
          HlsFailure.encryption,
          HlsFailure.playlist,
          HlsFailure.origin,
        }.contains(failure)) {
          await clean(task);
          task = task.copyWith(downloadedBytes: 0, hls: {...task.hls!, 'done': 0});
        }
        if (current()) {
          queue._updateTask(task.copyWith(status: DownloadStatus.failed, error: failure.name), immediate: true);
        }
      }
    } finally {
      queue._cancelTokens.remove(task.id);
      if (Platform.isAndroid) {
        try {
          await downloadTools.invokeMethod<void>('hlsStop', task.id);
        } catch (_) {}
      }
      _running = null;
      if (mux != null && await mux.exists()) await mux.delete();
    }
  }

  Future<bool> _cover(Directory root, String? url, CancelToken token) async {
    final file = File('${root.path}/cover.jpg');
    if (await file.exists()) return !await FileSystemEntity.isLink(file.path);
    if (url == null || sourceImageHeadersFor(url) == null) return false;
    final dio = Dio(
      BaseOptions(connectTimeout: const Duration(seconds: 8), receiveTimeout: const Duration(seconds: 8)),
    );
    try {
      VpnRoute.requireOpen();
      final res = await dio.get<List<int>>(
        url,
        cancelToken: token,
        options: Options(
          headers: sourceImageHeadersFor(url),
          responseType: ResponseType.bytes,
          followRedirects: false,
          validateStatus: (s) => s == 200,
        ),
        onReceiveProgress: (n, _) {
          if (n > 8 * 1024 * 1024) throw HlsFailure.storage;
        },
      );
      if (res.data == null || res.data!.isEmpty || !res.headers.value('content-type')!.startsWith('image/')) {
        return false;
      }
      await file.create(exclusive: true);
      await file.writeAsBytes(res.data!, flush: true);
      return true;
    } catch (_) {
      return false;
    } finally {
      dio.close(force: true);
    }
  }
}
