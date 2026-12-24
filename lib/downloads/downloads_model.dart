import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_triple/flutter_triple.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:quax/downloads/download_notifications.dart';
import 'package:quax/downloads/download_paths.dart';
import 'package:quax/utils/atomic_file.dart';
import 'package:quax/utils/iterables.dart';
import 'package:uuid/uuid.dart';

part 'downloads_queue_item.dart';
part 'downloads_model_ledger.dart';
part 'downloads_model_queue.dart';
part 'downloads_model_transfer.dart';

/// The process-wide downloads store: live queue plus persisted history. Fed by
/// the streamed download runtime, saved to a JSON ledger in the app's support
/// directory so reopening the app keeps the queue and the failures.
class DownloadsModel extends Store<List<DownloadQueueItem>> {
  static final DownloadsModel _instance = DownloadsModel._();

  factory DownloadsModel() => _instance;

  DownloadsModel._() : super([]);

  /// Test seam: the production ledger lives in the app support directory,
  /// which path_provider cannot resolve in the unit-test binary.
  @visibleForTesting
  static Directory? debugDirectoryOverride;

  bool get serviceUnavailable => _serviceUnavailable;

  void markServiceUnavailable() => _serviceUnavailable = true;

  void addDoneListener(String key, void Function() listener) =>
      _doneListeners[key] = listener;

  void removeDoneListener(String key) => _doneListeners.remove(key);

  /// Loads the persisted history once per process. Entries that were waiting
  /// or running mean the app died mid-download (or was force-closed): they come
  /// back as paused with their partial bytes, ready for Resume-all.
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final file = await _ledgerFile();
      if (!await file.exists()) return;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! List) return;
      final items = <DownloadQueueItem>[];
      var needsSave = false;
      for (final raw in decoded) {
        try {
          if (raw is! Map<String, dynamic>) continue;
          final rawAttemptId = raw['attemptId'];
          final generated = rawAttemptId is! String || rawAttemptId.isEmpty;
          final rawSavedPath = raw['savedPath'];
          final migratedSavedLocation =
              rawSavedPath is String &&
              (rawSavedPath.startsWith('content://') ||
                  rawSavedPath.startsWith('/document/')) &&
              raw['savedUri'] == null;
          final item = DownloadQueueItem.fromJson(raw);
          if (item.fileName.isEmpty ||
              item.url.isEmpty ||
              items.any((existing) => existing.attemptId == item.attemptId)) {
            continue;
          }
          needsSave |= generated || migratedSavedLocation;
          final waitingForWifi =
              item.heldForWifi &&
              item.status != DownloadStatus.done &&
              item.status != DownloadStatus.error;
          needsSave |= waitingForWifi && item.status != DownloadStatus.queued;
          items.add(
            waitingForWifi
                ? item.copyWith(status: DownloadStatus.queued, speedMbPerSec: 0)
                : item.status == DownloadStatus.running ||
                      item.status == DownloadStatus.queued
                ? item.copyWith(status: DownloadStatus.paused, speedMbPerSec: 0)
                : item,
          );
        } catch (_) {
          // One damaged row must not discard the rest of a valid queue.
        }
      }
      final pruned = _pruneFinished(items);
      update(pruned, force: true);
      if (needsSave) await saveLedger(pruned, force: true);
    } catch (e) {
      debugPrint('DownloadsModel load failed: $e');
    }
  }

  /// Waits for a forced save, including a write that was already in flight.
  Future<void> flush() async {
    while (true) {
      await saveLedger(state, force: true);
      final inFlight = _writeInFlight;
      if (inFlight == null) return;
      await inFlight;
    }
  }

  @visibleForTesting
  Future<void> saveNow() => flush();

  void register(String fileName, String url, bool isVideo) {
    _serviceUnavailable = false;
    _cancelledNames.remove(fileName);
    final existing = List.of(state);
    existing.removeWhere((item) => item.fileName == fileName);
    // Appended: the list reads top-to-bottom exactly as transfers run, so
    // dragging an entry changes its execution order.
    final item = DownloadQueueItem(
      fileName: fileName,
      url: url,
      isVideo: isVideo,
      receivedBytes: 0,
      totalBytes: null,
      status: DownloadStatus.queued,
    );
    existing.add(item);
    final pruned = _pruneFinished(existing);
    update(pruned, force: true);
    saveLedger(pruned, force: true);
  }

  /// The next transfer the worker should run: the first waiting entry, i.e.
  /// the topmost one in the queue screen.
  DownloadQueueItem? get nextQueued => _nextQueued(state);

  /// Moves an entry to another position (drag & drop); waiting entries then run
  /// in their new order.
  /// Moves the row at [oldIndex] to [newIndex], both in the coordinates
  /// ReorderableListView's `onReorderItem` hands over: the target index is
  /// already counted after the source row has been taken out, so there is no
  /// "shift down" adjustment to make here.
  void moveItem(int oldIndex, int newIndex) {
    final updated = _moveItem(state, oldIndex, newIndex);
    if (identical(updated, state)) return;
    update(updated, force: true);
    saveLedger(updated, force: true);
  }

  bool contains(String fileName) => _contains(state, fileName);

  /// The live entry for [fileName], or null when it is not in the queue.
  DownloadQueueItem? itemFor(String fileName) => _itemFor(state, fileName);

  /// The live entry for a media [url], or null. X serves each rendition from
  /// its own URL but often keeps the same basename across them, and the same
  /// clip can be requested under a different display name, so a duplicate
  /// check cannot rely on the file name alone.
  DownloadQueueItem? itemForUrl(String url) => _itemForUrl(state, url);

  /// What a request for [url] saved as [fileName] would duplicate:
  /// - active: a transfer with the same URL or file name waits, runs or is paused,
  /// - failed: the same URL failed and can resume from its partial bytes,
  /// - finished: the same URL is already saved.
  ///
  /// A matching name with a different URL is not a duplicate: the old row is
  /// history (or a stale failure) and the new request replaces it.
  DownloadDuplicate duplicateOf({required String fileName, required String url}) =>
      _duplicateOf(state: state, fileName: fileName, url: url);

  /// True while the entry waits, runs or is held — re-requesting a download
  /// for such a file must not start a second transfer.
  bool isActive(String fileName) => _isActive(state, fileName);

  /// Test hook: drops the in-memory queue (the on-disk ledger is untouched).
  @visibleForTesting
  void resetForTests() {
    clearTransientMaps();
    update([], force: true);
  }

  DownloadQueueItem? itemForAttempt(String attemptId) =>
      _itemForAttempt(state, attemptId);

  bool isAttemptCurrent(String fileName, String attemptId) =>
      _isAttemptCurrent(state, fileName, attemptId);

  void attachCancel(
    String fileName,
    void Function() abort, {
    String? attemptId,
  }) =>
      _attachCancel(state, fileName, abort, attemptId: attemptId);

  void progress(
    String fileName,
    int receivedBytes,
    int? totalBytes,
    double speedBytesPerSec, {
    String? attemptId,
  }) {
    final index = _indexOf(state, fileName, attemptId: attemptId);
    if (index < 0) return;
    final id = state[index].attemptId;
    if (_cancelled.contains(id) || _paused.contains(id)) return;

    final updated = _progress(state, fileName, receivedBytes, totalBytes,
        speedBytesPerSec, attemptId: attemptId);
    if (identical(updated, state)) return;
    update(updated, force: true);
    DownloadsModel._pumpNotification(updated[index]);
    saveLedger(updated);
  }

  /// Records the bytes actually flushed to disk after the sink closed. Unlike
  /// [progress], it must run for a paused transfer: pause is exactly when the
  /// ledger and the file have to agree for the next Range request.
  void recordBytes(
    String fileName,
    int receivedBytes,
    int? totalBytes, {
    String? attemptId,
  }) {
    final index = _indexOf(state, fileName, attemptId: attemptId);
    if (index < 0 || _cancelled.contains(state[index].attemptId)) return;

    final updated = _recordBytes(state, fileName, receivedBytes, totalBytes,
        attemptId: attemptId);
    if (identical(updated, state)) return;
    update(updated, force: true);
    saveLedger(updated, force: true);
  }

  /// Remembers what the remote object is, so a resume can send `If-Range`.
  /// Written from the response headers of a full transfer.
  void setValidator(
    String fileName, {
    String? etag,
    String? lastModified,
    String? attemptId,
  }) {
    if ((etag == null || etag.isEmpty) &&
        (lastModified == null || lastModified.isEmpty)) {
      return;
    }
    final index = _indexOf(state, fileName, attemptId: attemptId);
    if (index < 0) return;

    final updated = _setValidator(state, fileName,
        etag: etag, lastModified: lastModified, attemptId: attemptId);
    if (identical(updated, state)) return;
    update(updated);
    saveLedger(updated);
  }

  /// Seed for a resumed download: the bytes already on disk in the temp file.
  int resumeOffsetFor(String fileName, {String? attemptId}) =>
      _resumeOffsetFor(state, fileName, attemptId: attemptId);

  bool isCancelled(String fileName, {String? attemptId}) => attemptId != null
      ? _cancelled.contains(attemptId)
      : _cancelledNames.containsKey(fileName);

  bool isPaused(String fileName, {String? attemptId}) {
    final id = attemptId ?? itemFor(fileName)?.attemptId;
    return id != null && _paused.contains(id);
  }

  /// The worker has finished with this attempt. Flags belonging to a replaced
  /// attempt are deliberately left alone until that worker reports in.
  void clearTransient(String fileName, {String? attemptId}) {
    final id = attemptId ?? itemFor(fileName)?.attemptId;
    if (id == null) return;
    _cancelled.remove(id);
    _paused.remove(id);
    _cancelHooks.remove(id);
    if (_cancelledNames[fileName] == id) _cancelledNames.remove(fileName);
  }

  /// Runs the one queue worker and exposes a quiescence barrier to storage
  /// moves. A second kick waits for the active worker instead of starting a
  /// competing drain loop.
  Future<void> runWorker(Future<void> Function() task) async {
    final active = _worker;
    if (active != null) {
      await active;
      return;
    }
    final done = Completer<void>();
    _worker = done.future;
    try {
      await task();
    } finally {
      await saveNow();
      if (identical(_worker, done.future)) _worker = null;
      done.complete();
    }
  }

  Future<void> waitForWorkerIdle() async {
    while (true) {
      final active = _worker;
      if (active == null) break;
      await active;
    }
    await saveNow();
  }

  /// Holds the whole queue: the running transfer is paused in place and the
  /// waiting ones move to paused too, so Resume-all can bring every entry back
  /// in order (each resuming from its partial bytes).
  Future<void> pauseAll() async {
    final active = state
        .where(
          (item) =>
              item.status == DownloadStatus.running ||
              item.status == DownloadStatus.queued,
        )
        .toList();
    for (final item in active) {
      pause(item.fileName, attemptId: item.attemptId);
    }
    await waitForWorkerIdle();
  }

  /// Holds a running download: the transfer aborts, but the entry and its
  /// partial bytes stay, so [requeue]-ing it later resumes with a Range request.
  ///
  /// [heldForWifi] marks an automatic pause by the network policy: the entry
  /// then comes back by itself when Wi-Fi returns (or after a restart). A
  /// manual pause clears the mark, so it stays paused until the user asks.
  Future<void> pause(
    String fileName, {
    String? attemptId,
    bool heldForWifi = false,
  }) {
    final index = _indexOf(state, fileName, attemptId: attemptId);
    if (index < 0) return Future<void>.value();
    final id = state[index].attemptId;

    _paused.add(id);
    _cancelHooks.remove(id)?.call();

    final updated = [
      for (final item in state)
        item.attemptId == id
            ? item.copyWith(
                status: DownloadStatus.paused,
                speedMbPerSec: 0,
                heldForWifi: heldForWifi,
              )
            : item,
    ];
    update(updated, force: true);
    DownloadsModel._pumpNotification(updated[index]);
    return saveLedger(updated, force: true);
  }

  /// Hands the next turn to a waiting entry: it becomes the one running
  /// download (its partial bytes are kept for a resume). False when the entry
  /// was removed while it waited, so the worker can stop before writing.
  Future<bool> startRunning(String fileName, {String? attemptId}) async {
    final index = _indexOf(state, fileName, attemptId: attemptId);
    if (index < 0) return false;
    final id = state[index].attemptId;
    if (state[index].status == DownloadStatus.paused) return false;
    _cancelled.remove(id);
    _paused.remove(id);

    final updated = [
      for (final item in state)
        item.attemptId == id
            ? item.copyWith(
                status: DownloadStatus.running,
                speedMbPerSec: 0,
                clearError: true,
                heldForWifi: false,
              )
            : item,
    ];
    update(updated, force: true);
    try {
      await DownloadsModel._pumpStart(updated[index]);
    } catch (_) {
      _serviceUnavailable = true;
      await pause(fileName, attemptId: id);
      await DownloadNotifications.clear();
      await saveNow();
      return false;
    }
    saveLedger(updated, force: true);
    return true;
  }

  /// Puts a failed or paused entry back at the waiting line (a retry/resume
  /// goes through the same one-at-a-time queue).
  void requeue(String fileName, {String? attemptId}) {
    final index = _indexOf(state, fileName, attemptId: attemptId);
    if (index < 0) return;
    _serviceUnavailable = false;
    final id = state[index].attemptId;
    _cancelled.remove(id);
    _paused.remove(id);

    final updated = [
      for (final item in state)
        item.attemptId == id
            ? item.copyWith(
                status: DownloadStatus.queued,
                speedMbPerSec: 0,
                clearError: true,
                heldForWifi: false,
              )
            : item,
    ];
    update(updated, force: true);
    saveLedger(updated, force: true);
  }

  /// Brings back every entry parked because the network was metered (the
  /// Wi-Fi-only setting). They rejoin the waiting line; the worker gate decides
  /// when a transfer may actually start.
  Future<void> releaseWifiHold() async {
    if (!state.any((item) => item.heldForWifi)) return;
    final updated = [
      for (final item in state)
        item.heldForWifi
            ? item.copyWith(
                status: DownloadStatus.queued,
                speedMbPerSec: 0,
                heldForWifi: false,
              )
            : item,
    ];
    update(updated, force: true);
    await saveLedger(updated, force: true);
  }

  /// Rewrites the paths of finished entries after the library moved. The
  /// stored path is what the done card opens; leaving it on the old root made
  /// every finished row point at a file that is no longer there.
  Future<void> relocateSavedPaths(
    String oldRoot,
    String newRoot, {
    Map<String, String> relocatedPaths = const {},
  }) async {
    if (oldRoot.isEmpty || newRoot.isEmpty || p.equals(oldRoot, newRoot)) {
      return;
    }

    var changed = false;
    final normalizedRelocations = {
      for (final entry in relocatedPaths.entries)
        p.normalize(entry.key): p.normalize(entry.value),
    };
    final hasRelocationMap = normalizedRelocations.isNotEmpty;
    final updated = <DownloadQueueItem>[];
    for (final item in state) {
      final saved = item.savedPath;
      if (saved != null && p.isWithin(oldRoot, saved)) {
        final normalizedSaved = p.normalize(saved);
        final moved =
            normalizedRelocations[normalizedSaved] ??
            (hasRelocationMap
                ? null
                : p.join(newRoot, p.relative(saved, from: oldRoot)));
        if (moved != null && File(moved).existsSync()) {
          updated.add(item.copyWith(savedPath: moved));
          changed = true;
          continue;
        }
      }
      updated.add(item);
    }
    if (!changed) return;
    update(updated);
    await saveLedger(updated, force: true);
  }

  void markDone(
    String fileName, {
    String? savedPath,
    String? savedUri,
    String? attemptId,
  }) {
    final index = _indexOf(state, fileName, attemptId: attemptId);
    if (index < 0) return;
    final id = state[index].attemptId;
    _cancelHooks.remove(id);
    _paused.remove(id);

    final updated = [
      for (final item in state)
        item.attemptId == id
            ? item.copyWith(
                status: DownloadStatus.done,
                clearError: true,
                savedPath: savedPath,
                savedUri: savedUri,
                heldForWifi: false,
              )
            : item,
    ];
    update(updated, force: true);
    DownloadsModel._pumpFinalize(updated[index]);
    for (final listener in List.of(_doneListeners.values)) {
      try {
        listener();
      } catch (_) {}
    }
    saveLedger(updated, force: true);
  }

  /// A download failed: keep the entry (and its partial bytes) so the queue
  /// screen can retry it, possibly resuming.
  void fail(String fileName, {String? error, String? attemptId}) {
    final index = _indexOf(state, fileName, attemptId: attemptId);
    if (index < 0) return;
    final id = state[index].attemptId;
    _cancelHooks.remove(id);
    _paused.remove(id);

    final updated = [
      for (final item in state)
        item.attemptId == id
            ? item.copyWith(status: DownloadStatus.error, error: error)
            : item,
    ];
    update(updated, force: true);
    DownloadsModel._pumpNotification(updated[index]);
    saveLedger(updated, force: true);
  }

  /// User-initiated abort from the queue screen: the entry and its partial
  /// bytes go away entirely.
  void cancel(String fileName, {String? attemptId}) {
    final index = _indexOf(state, fileName, attemptId: attemptId);
    if (index < 0) return;
    final id = state[index].attemptId;
    _cancelled.add(id);
    _cancelledNames[fileName] = id;
    _paused.remove(id);
    _cancelHooks.remove(id)?.call();
    unawaited(deletePartial(fileName, attemptId: id));
    final updated = state.where((item) => item.attemptId != id).toList();
    update(updated, force: true);
    DownloadsModel._clearIfIdle(updated);
    saveLedger(updated, force: true);
  }

  void remove(String fileName, {String? attemptId}) {
    final item = attemptId == null
        ? itemFor(fileName)
        : itemForAttempt(attemptId);
    if (item == null || item.fileName != fileName) return;
    // A running transfer must be aborted before its partial file is unlinked;
    // otherwise the worker keeps writing to an unlinked path.
    if (item.status == DownloadStatus.running) {
      cancel(fileName, attemptId: item.attemptId);
      return;
    }
    unawaited(deletePartial(fileName, attemptId: item.attemptId));
    final updated = state
        .where((entry) => entry.attemptId != item.attemptId)
        .toList();
    update(updated, force: true);
    DownloadsModel._clearIfIdle(updated);
    saveLedger(updated, force: true);
  }

  void clearFinished() {
    final updated = state
        .where((item) => item.status != DownloadStatus.done)
        .toList();
    update(updated, force: true);
    saveLedger(updated, force: true);
  }

  /// The worker has drained the queue: with nothing running or waiting the
  /// foreground service has no reason to stay up. Called from the worker's own
  /// finally, so the service survives every retry pause.
  Future<void> notifyWorkerIdle() async {
    await saveNow();
    if (state.any((item) => item.status == DownloadStatus.running)) return;
    await DownloadNotifications.clear();
  }

  static void _pumpNotification(DownloadQueueItem item) =>
      DownloadNotifications.update(item);

  static Future<void> _pumpStart(DownloadQueueItem item) =>
      DownloadNotifications.start(item);

  static void _pumpFinalize(DownloadQueueItem item) =>
      DownloadNotifications.finalize(item);

  static void _clearIfIdle(List<DownloadQueueItem> items) {
    final busy = items.any(
      (item) =>
          item.status == DownloadStatus.running ||
          item.status == DownloadStatus.queued,
    );
    if (!busy) DownloadNotifications.clear();
  }
}
