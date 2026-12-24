part of 'downloads_model.dart';

/// The next transfer the worker should run: the first waiting entry, i.e.
/// the topmost one in the queue screen.
DownloadQueueItem? _nextQueued(List<DownloadQueueItem> state) {
  for (final item in state) {
    if (item.status == DownloadStatus.queued) return item;
  }
  return null;
}

/// Moves an entry to another position (drag & drop); waiting entries then run
/// in their new order.
/// [oldIndex] and [newIndex] are the coordinates ReorderableListView's
/// `onReorderItem` hands over: the target index is already counted after the
/// source row has been taken out, so there is no "shift down" adjustment.
List<DownloadQueueItem> _moveItem(
    List<DownloadQueueItem> state, int oldIndex, int newIndex) {
  if (oldIndex < 0 || oldIndex >= state.length) return state;

  final updated = List.of(state);
  final item = updated.removeAt(oldIndex);
  updated.insert(newIndex.clamp(0, updated.length), item);
  return updated;
}

/// Bounds the finished history so the ledger stays small and startup fast:
/// at most [_maxFinishedHistory] done rows, newest first.
List<DownloadQueueItem> _pruneFinished(List<DownloadQueueItem> state) {
  var finished = state
      .where((item) => item.status == DownloadStatus.done)
      .length;
  if (finished <= _maxFinishedHistory) return state;

  return state.where((item) {
    if (item.status != DownloadStatus.done ||
        finished <= _maxFinishedHistory) {
      return true;
    }
    finished--;
    return false;
  }).toList();
}

bool _contains(List<DownloadQueueItem> state, String fileName) =>
    state.any((item) => item.fileName == fileName);

/// The live entry for [fileName], or null when it is not in the queue.
DownloadQueueItem? _itemFor(List<DownloadQueueItem> state, String fileName) {
  final index = _indexOf(state, fileName);
  return index < 0 ? null : state[index];
}

/// The live entry for a media [url], or null. X serves each rendition from
/// its own URL but often keeps the same basename across them, and the same
/// clip can be requested under a different display name, so a duplicate
/// check cannot rely on the file name alone.
DownloadQueueItem? _itemForUrl(List<DownloadQueueItem> state, String url) {
  if (url.isEmpty) return null;
  for (final item in state) {
    if (item.url == url) return item;
  }
  return null;
}

/// What a request for [url] saved as [fileName] would duplicate:
/// - active: a transfer with the same URL or file name waits, runs or is paused,
/// - failed: the same URL failed and can resume from its partial bytes,
/// - finished: the same URL is already saved.
///
/// A matching name with a different URL is not a duplicate: the old row is
/// history (or a stale failure) and the new request replaces it.
DownloadDuplicate _duplicateOf({
  required List<DownloadQueueItem> state,
  required String fileName,
  required String url,
}) {
  final existing = _itemForUrl(state, url) ?? _itemFor(state, fileName);
  if (existing == null) return DownloadDuplicate.none;
  final sameUrl = existing.url == url;
  return switch (existing.status) {
    DownloadStatus.queued ||
    DownloadStatus.running ||
    DownloadStatus.paused => DownloadDuplicate.active,
    DownloadStatus.error => sameUrl
        ? DownloadDuplicate.failed
        : DownloadDuplicate.none,
    DownloadStatus.done => sameUrl
        ? DownloadDuplicate.finished
        : DownloadDuplicate.none,
  };
}

/// True while the entry waits, runs or is held — re-requesting a download
/// for such a file must not start a second transfer.
bool _isActive(List<DownloadQueueItem> state, String fileName) {
  final item = _itemFor(state, fileName);
  return item != null &&
      (item.status == DownloadStatus.queued ||
          item.status == DownloadStatus.running ||
          item.status == DownloadStatus.paused);
}

int _indexOf(List<DownloadQueueItem> state, String fileName,
        {String? attemptId}) =>
    state.indexWhere(
      (item) =>
          item.fileName == fileName &&
          (attemptId == null || item.attemptId == attemptId),
    );

DownloadQueueItem? _itemForAttempt(
    List<DownloadQueueItem> state, String attemptId) {
  final index = state.indexWhere((item) => item.attemptId == attemptId);
  return index < 0 ? null : state[index];
}

bool _isAttemptCurrent(List<DownloadQueueItem> state, String fileName,
        String attemptId) =>
    _indexOf(state, fileName, attemptId: attemptId) >= 0;

void _attachCancel(List<DownloadQueueItem> state, String fileName,
    void Function() abort, {String? attemptId}) {
  final index = _indexOf(state, fileName, attemptId: attemptId);
  if (index < 0) return;
  _cancelHooks[state[index].attemptId] = abort;
}
