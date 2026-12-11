import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:modulo/logging/log.dart';
import 'package:modulo/offline/download_transport.dart';
import 'package:modulo/offline/offline_store.dart';
import 'package:modulo/server/models.dart';
import 'package:modulo/server/server_api.dart';

/// Downloads through the operating system's own background work, so that
/// an album keeps downloading with the app in the background or closed, and
/// a notification shows how far it has got. Used on Android.
///
/// Every track queued is handed to the system as soon as it is known, not
/// one at a time, because whatever the app still holds when it is closed
/// would wait for it to be opened again. The system may run a few at once.
/// Files arrive in a folder of the downloader's, and are moved into the
/// [OfflineStore] once complete: straight away while the app runs, and the
/// next time it starts otherwise.
class BackgroundTransport implements DownloadTransport {
  BackgroundTransport({required this._api, required this._store});

  final ServerApi Function() _api;
  final OfflineStore Function() _store;

  static const _group = 'modulo-audio';
  static const _folder = 'modulo_downloads';

  final _downloader = FileDownloader();
  Future<void>? _started;

  /// Jobs being waited for, by task ID.
  final _waiting = <String, Completer<TaskStatusUpdate>>{};
  final _progress = <String, void Function(double?)>{};

  /// Task IDs known to be in the system's hands since the app started, so
  /// that [prepare] only looks into jobs it has not seen yet, or that the
  /// system has given up on since.
  final _handed = <String>{};

  static String _id(DownloadJob job) => '${job.trackId}@${job.renditionId}';

  Future<void> _start() => _started ??= () async {
    _downloader.updates.listen(_heard);
    _downloader.configureNotificationForGroup(
      _group,
      running: const TaskNotification('Downloading music', '{displayName}'),
      error: const TaskNotification('Download failed', '{displayName}'),
      progressBar: true,
    );
    await _downloader.trackTasksInGroup(_group);
    await _downloader.resumeFromBackground();
    // Tasks the system dropped along with a killed app are queued again.
    await _downloader.rescheduleKilledTasks();
    // Asked for, not waited on: downloads go ahead whatever the answer, and
    // whenever it comes. Without it they just show no notification.
    unawaited(
      _downloader.permissions.request(PermissionType.notifications).then((
        permission,
      ) {
        if (permission != PermissionStatus.granted) {
          log(
            'Downloads will run without a notification: $permission',
            name: 'modulo.downloads',
          );
        }
      }),
    );
  }();

  void _heard(TaskUpdate update) {
    final id = update.task.taskId;
    switch (update) {
      case TaskProgressUpdate(:final progress) when progress >= 0:
        _progress[id]?.call(progress);
      case TaskStatusUpdate(:final status) when status.isFinalState:
        // Handed over again by the next [prepare], if it is still waited
        // for.
        if (_deadEnd(status)) _handed.remove(id);
        _waiting.remove(id)?.complete(update);
      default:
        break;
    }
  }

  DownloadTask _task(DownloadJob job) {
    final api = _api();
    return DownloadTask(
      taskId: _id(job),
      url: api.streamUrl(job.trackId, rendition: job.renditionId).toString(),
      headers: api.authHeaders,
      filename: '${Uri.encodeComponent(_id(job))}.${job.extension}',
      directory: _folder,
      baseDirectory: BaseDirectory.applicationSupport,
      group: _group,
      updates: Updates.statusAndProgress,
      retries: 5,
      allowPause: true,
      metaData: jsonEncode(job.toJson()),
    );
  }

  /// Whether the system still has [job] in hand, or has it finished.
  Future<TaskRecord?> _record(DownloadJob job) =>
      _downloader.database.recordForId(_id(job));

  /// Called before each track, with all those after it: only the jobs not
  /// handed over yet are looked into, all at once, so a long queue is not
  /// gone through again for every track.
  @override
  Future<void> prepare(List<DownloadJob> upcoming) async {
    await _start();
    final fresh = [
      for (final job in upcoming)
        if (!_handed.contains(_id(job))) job,
    ];
    if (fresh.isEmpty) return;
    final records = {
      for (final record in await _downloader.database.allRecords(group: _group))
        record.taskId: record,
    };
    final ready = <DownloadJob>[];
    final tasks = <DownloadTask>[];
    for (final job in fresh) {
      final record = records[_id(job)];
      if (record == null || _deadEnd(record.status)) {
        tasks.add(_task(job));
      } else {
        ready.add(job);
      }
    }
    _handed.addAll(ready.map(_id));
    if (tasks.isEmpty) return;
    final enqueued = await _downloader.enqueueAll(tasks);
    for (final (index, task) in tasks.indexed) {
      // One the system turned away is tried again next time.
      if (enqueued.elementAtOrNull(index) ?? false) _handed.add(task.taskId);
    }
  }

  static bool _deadEnd(TaskStatus status) =>
      status.isFinalState && status != TaskStatus.complete;

  @override
  Future<Uri> fetch(
    DownloadJob job, {
    required void Function(double? progress) onProgress,
    required bool Function() isCanceled,
  }) async {
    await _start();
    final id = _id(job);
    final record = await _record(job);
    if (record?.status == TaskStatus.complete) {
      return _adopt(job, record!.task);
    }

    final done = _waiting[id] = Completer<TaskStatusUpdate>();
    _progress[id] = onProgress;
    try {
      if (record == null || _deadEnd(record.status)) {
        if (!await _downloader.enqueue(_task(job))) {
          throw const ServerException('The download could not be started.');
        }
        _handed.add(id);
      } else if (record.status == TaskStatus.paused) {
        await _downloader.resume(record.task as DownloadTask);
      }
      final update = await done.future;
      return switch (update.status) {
        TaskStatus.complete => await _adopt(job, update.task),
        TaskStatus.notFound => throw const RenditionGoneException(),
        TaskStatus.canceled => throw const DownloadCanceled(),
        _ => throw _failure(update.exception),
      };
    } finally {
      _waiting.remove(id);
      _progress.remove(id);
    }
  }

  /// What a download the system gave up on throws. A proxy's answer for a
  /// server it cannot reach means the server cannot be reached, as a lost
  /// connection does: the download waits for it, and is handed to the
  /// system again once it is back (see [fetch] and [prepare]). Anything
  /// else that is not the server refusing the track is tried again later
  /// by the app.
  static ServerException _failure(
    TaskException? exception,
  ) => switch (exception) {
    TaskConnectionException() => const ServerUnreachableException(
      'The connection was lost during the download.',
    ),
    TaskHttpException(:final httpResponseCode) => downloadRefusal(
      httpResponseCode,
    ),
    _ => ServerException(
      'The download failed: ${exception?.description ?? 'no reason given'}.',
    ),
  };

  Future<Uri> _adopt(DownloadJob job, Task task) async {
    final location = await _store().adoptAudio(
      job.trackId,
      await task.filePath(),
      extension: job.extension,
    );
    await _downloader.database.deleteRecordWithId(task.taskId);
    _handed.remove(task.taskId);
    return location;
  }

  @override
  Future<void> cancel(String trackId) async {
    await _start();
    final ids = [
      for (final record in await _downloader.database.allRecords(group: _group))
        if (record.taskId.startsWith('$trackId@')) record.taskId,
    ];
    _handed.removeWhere((id) => id.startsWith('$trackId@'));
    if (ids.isEmpty) return;
    await _downloader.cancelTasksWithIds(ids);
    await _downloader.database.deleteRecordsWithIds(ids);
  }

  @override
  Future<List<FinishedDownload>> collectFinished() async {
    await _start();
    final finished = <FinishedDownload>[];
    final records = await _downloader.database.allRecordsWithStatus(
      TaskStatus.complete,
      group: _group,
    );
    for (final record in records) {
      final metaData = record.task.metaData;
      try {
        final job = DownloadJob.fromJson(jsonDecode(metaData) as Json);
        if (!await File(await record.task.filePath()).exists()) {
          await _downloader.database.deleteRecordWithId(record.taskId);
          continue;
        }
        finished.add(
          FinishedDownload(job: job, location: await _adopt(job, record.task)),
        );
      } on Object catch (error) {
        log(
          'Could not take in a finished download',
          name: 'modulo.downloads',
          error: error,
        );
      }
    }
    return finished;
  }

  @override
  Future<void> reset() async {
    await _start();
    final records = await _downloader.database.allRecords(group: _group);
    final ids = [for (final record in records) record.taskId];
    _handed.clear();
    await _downloader.cancelTasksWithIds(ids);
    await _downloader.database.deleteRecordsWithIds(ids);
  }

  /// The system holds the downloads until the phone is on Wi-Fi, and runs
  /// them then, whether the app is open or not.
  @override
  bool get waitsForWiFi => true;

  /// Applies to every download handed to the system, those waiting and the
  /// one running too: a download running on mobile data is paused, and goes
  /// on from there once the phone is on Wi-Fi. One that loses Wi-Fi
  /// part-way is stopped by the system, and tried again on Wi-Fi, which
  /// takes one of its retries.
  ///
  /// Not waiting on [_start], so that a phone still signed out is not asked
  /// about notifications for it.
  @override
  Future<void> onlyOnWiFi(bool on) async {
    final wanted = on ? RequireWiFi.forAllTasks : RequireWiFi.asSetByTask;
    // The downloader remembers this across runs of the app, and a change
    // goes through every download it has, so it is only told of one.
    if (await _downloader.getRequireWiFiSetting() == wanted) return;
    await _downloader.requireWiFi(wanted);
  }
}
