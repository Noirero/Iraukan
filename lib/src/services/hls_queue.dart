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

  HlsSession session(CancelToken token, {int speed = 0, Future<bool> Function()? allowNetwork}) => HlsSession(
    ref.source,
    Uri.parse(audio.url),
    audio.playbackHeaders,
    token,
    bytesPerSecond: speed,
    allowNetwork: allowNetwork,
  );

  Future<List<HlsPlaylist>> probe(CancelToken token, Future<bool> Function() allowNetwork) async {
    _validateIdentity();
    final client = session(token, allowNetwork: allowNetwork);
    try {
      return await client.load(probe: true).timeout(const Duration(seconds: 30));
    } finally {
      client.close();
    }
  }

  void _validateIdentity() {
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
  }

  DownloadTask task(HlsPlaylist media, bool vpn) {
    _validateIdentity();
    final page = Uri.parse(ref.detailUrl);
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

String hlsProgressText(DownloadTask task, bool id) {
  final parts = '${task.hls!['done']}/${task.hls!['count']} ${id ? "potongan" : "segments"}';
  final text = '$parts · ${task.hlsPercent}%';
  if (task.status != DownloadStatus.downloading) return text;
  if (task.hlsPercent == 100) return '$text · ${id ? "Memeriksa audio" : "Checking audio"}';
  final rate = task.bytesPerSecond ?? 0;
  if (rate <= 0) return '$text · ${id ? "Menghitung kecepatan…" : "Calculating speed…"}';
  final speed = '${id ? "Kecepatan" : "Speed"}: ${formatBytes(rate)}/s';
  final left = (task.totalBytes ?? 0) - task.downloadedBytes;
  if (left <= 0) return '$text · $speed';
  final time = formatDuration(Duration(seconds: (left / rate).ceil()));
  return '$text · $speed · ${id ? "Perkiraan sisa waktu" : "Estimated time left"}: $time';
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
  String? _notification;
  Timer? _timer;
  StreamSubscription<ConnectivityResult>? _network;
  bool wifiOnly = false, night = false, _wifi = false;
  int speed = 0;
  HlsSpeed get mode {
    final value = StorageService.getString('hls_parallelism');
    return HlsSpeed.values.where((m) => m.name == value).firstOrNull ?? HlsSpeed.balanced;
  }

  bool get _scheduled => !night || DateTime.now().hour < 6;
  bool get ready => _sources != null && _running == null && _scheduled && (!wifiOnly || _wifi);
  Future<bool> canProbe() async {
    if (!wifiOnly) return true;
    try {
      return await downloadTools.invokeMethod<bool>('hlsWifi') == true;
    } catch (_) {
      return false;
    }
  }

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
          call.arguments != _notification ||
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

  Future<void> settings(bool wifi, bool overnight, int limit, HlsSpeed selection) async {
    wifiOnly = wifi;
    night = overnight;
    speed = limit;
    await StorageService.setString('hls_parallelism', selection.name);
    await StorageService.setBool('hls_wifi', wifiOnly);
    await StorageService.setBool('hls_night', night);
    await StorageService.setInt('hls_speed', speed);
    await refresh();
  }

  int _revision = 0;
  Future<void> refresh() async {
    final revision = ++_revision;
    final wifi = wifiOnly && await canProbe();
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
    final partial = File('${file.path}.hls.downloading');
    for (final temp in [
      partial,
      File('${file.path}.mux.downloading'),
      File('${file.path}.vtt.downloading'),
      for (var i = 0; i < 8; i++) hlsSlot(partial, i),
    ]) {
      if (await temp.exists()) await temp.delete();
    }
  }

  Future<void> cancel(DownloadTask snapshot) async {
    // A notification or widget can outlive its transfer by one frame.
    if (queue._tasks.any(
      (t) => t.id == snapshot.id && t.createdAt == snapshot.createdAt && t.status != DownloadStatus.completed,
    )) {
      await queue.deleteTask(snapshot.id);
    }
  }

  // A replacement owns only the exact damaged bytes checked by the user.
  // Keep them until the new file has passed both media checks.
  Future<void> publish(File mux, File file, DownloadTask task, void Function() check) async {
    if (!await file.exists()) {
      check();
      queue._publishNew(mux, file);
      return;
    }
    if (await FileSystemEntity.isLink(file.path) ||
        task.hls?['replace'] == null ||
        task.hls!['replace'] != (await sha256.bind(file.openRead()).first).toString()) {
      throw HlsFailure.storage;
    }
    check();
    mux.renameSync(file.path);
  }

  Future<void> add(HlsMedia offer, HlsPlaylist media) async {
    if (DownloadPathService.moving || queue._deferredStartup) throw HlsFailure.storage;
    if (_sources == null || VpnRoute.blocked) throw HlsFailure.route;
    var task = offer.task(media, _vpn!());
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
          final previous = await _destination(existing);
          task = task.copyWith(
            fileName: existing.fileName,
            hls: {
              ...task.hls!,
              if (await previous.exists()) 'replace': (await sha256.bind(previous.openRead()).first).toString(),
              'prior': existing.toJson(),
            },
          );
          if (task.hls!['replace'] != null && task.hls!['replace'] == existing.hls?['digest']) return;
        } else {
          _offers[task.id] = offer;
          await queue.resumeTask(existing.id);
          return;
        }
      }
      final file = await _destination(task);
      if ((await file.exists() && task.hls!['replace'] == null) ||
          queue._tasks.any((t) => t.workId == task.workId && t.id != task.id && t.fileName == task.fileName)) {
        throw HlsFailure.storage;
      }
      if ((await queue.availableBytes() ?? 0) < storageReserve + task.totalBytes! * 2) throw HlsFailure.space;
      if (Platform.isAndroid) await KikoFluNotificationService.instance.requestLocalPermission();
      if (VpnRoute.blocked || queue._isDisposing) throw HlsFailure.route;
      if (existing != null && !queue._tasks.remove(existing)) return;
      queue._tasks.add(task);
      try {
        await queue._saveTasks(requireSuccess: true);
      } catch (_) {
        queue._tasks.remove(task);
        if (existing != null) queue._tasks.add(existing);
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
        'id': _notification,
        'percent': task.hlsPercent,
        'progress': hlsProgressText(task, id),
        'indonesian': id,
      });
    } catch (_) {
      throw HlsFailure.background;
    }
  }

  Future<void> start(DownloadTask task) async {
    final selection = mode;
    final limit = speed;
    _running = task.id;
    _notification = DateTime.now().microsecondsSinceEpoch.toString();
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
      if (await file.exists() && await valid(file, task)) {
        final length = await file.length();
        check();
        queue._updateTask(
          task.copyWith(
            hls: {...task.hls!}
              ..remove('prior')
              ..remove('replace'),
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
        if (!await canProbe()) throw HlsFailure.wifi;
        check();
        offer ??= await _resolve(task);
        check();
        final client = offer.session(token, speed: limit, allowNetwork: canProbe);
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
            mode: selection,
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
                bytesPerSecond: p.rate,
                totalBytes: p.estimate,
                hls: {...task.hls!, 'done': p.done},
              );
              queue._updateTask(task);
              await queue._saveTasks(requireSuccess: true);
              check();
              final next = task.hlsPercent;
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
          if (!await canProbe()) throw HlsFailure.wifi;
          check();
          if (await _cover(file.parent.parent, offer, token)) metadata['localCoverPath'] = 'cover.jpg';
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
          await publish(mux, file, task, check);
          queue._updateTask(
            task.copyWith(
              hls: {...task.hls!}
                ..remove('prior')
                ..remove('replace'),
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
        if (error == HlsFailure.wifi) {
          _wifi = false;
          queue._updateTask(task.copyWith(status: DownloadStatus.pending), immediate: true);
          return;
        }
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
          await downloadTools.invokeMethod<void>('hlsStop', _notification);
        } catch (_) {}
      }
      _running = null;
      _notification = null;
      if (mux != null && await mux.exists()) await mux.delete();
    }
  }

  Future<bool> _cover(Directory root, HlsMedia offer, CancelToken token) async {
    final file = File('${root.path}/cover.jpg');
    if (await file.exists()) return !await FileSystemEntity.isLink(file.path);
    var url = offer.work.images?.firstOrNull ?? offer.ref.coverUrl;
    if (url == null && !token.isCancelled) {
      // Restored tasks intentionally have no cached image or media URL.
      try {
        VpnRoute.requireOpen();
        final adapter = _sources!().adapters.singleWhere((a) => a.kind == offer.ref.source);
        final detail = await adapter.loadDetail(offer.ref).timeout(extensionLoadTimeout);
        url = detail.images?.firstOrNull;
      } catch (_) {
        return false;
      }
    }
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
