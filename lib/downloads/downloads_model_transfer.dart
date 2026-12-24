part of 'downloads_model.dart';

/// Returns the new queue state (the same list instance when nothing changes,
/// so callers can detect a no-op by reference equality).
List<DownloadQueueItem> _progress(List<DownloadQueueItem> state,
    String fileName, int receivedBytes, int? totalBytes,
    double speedBytesPerSec, {String? attemptId}) {
  final index = _indexOf(state, fileName, attemptId: attemptId);
  if (index < 0) return state;
  final id = state[index].attemptId;
  if (_cancelled.contains(id) || _paused.contains(id)) return state;

  return [
    for (final item in state)
      item.attemptId == id
          ? item.copyWith(
              receivedBytes: receivedBytes,
              totalBytes: totalBytes,
              speedMbPerSec: speedBytesPerSec / 1048576,
            )
          : item,
  ];
}

/// Records bytes flushed to disk after the sink closed. Must run for a paused
/// transfer so the ledger and file agree before the next Range request.
List<DownloadQueueItem> _recordBytes(List<DownloadQueueItem> state,
    String fileName, int receivedBytes, int? totalBytes,
    {String? attemptId}) {
  final index = _indexOf(state, fileName, attemptId: attemptId);
  if (index < 0 || _cancelled.contains(state[index].attemptId)) return state;
  final id = state[index].attemptId;

  return [
    for (final item in state)
      item.attemptId == id
          ? item.copyWith(
              receivedBytes: receivedBytes,
              totalBytes: totalBytes,
            )
          : item,
  ];
}

/// Remembers what the remote object is, so a resume can send `If-Range`.
List<DownloadQueueItem> _setValidator(List<DownloadQueueItem> state,
    String fileName, {
    String? etag, String? lastModified, String? attemptId}) {
  if ((etag == null || etag.isEmpty) &&
      (lastModified == null || lastModified.isEmpty)) {
    return state;
  }
  final index = _indexOf(state, fileName, attemptId: attemptId);
  if (index < 0) return state;
  final id = state[index].attemptId;

  return [
    for (final item in state)
      item.attemptId == id
          ? item.copyWith(
              etag: etag == null || etag.isEmpty ? null : etag,
              lastModified:
                  lastModified == null || lastModified.isEmpty
                      ? null
                      : lastModified,
            )
          : item,
  ];
}

/// Bytes already on disk for a running entry — the resume seed for a Range
/// request.
int _resumeOffsetFor(List<DownloadQueueItem> state, String fileName,
        {String? attemptId}) =>
    state.firstWhereOrNull((item) {
          return item.fileName == fileName &&
              (attemptId == null || item.attemptId == attemptId) &&
              item.status == DownloadStatus.running;
        }) !=
        null
        ? state.firstWhere((item) {
            return item.fileName == fileName &&
                (attemptId == null || item.attemptId == attemptId) &&
                item.status == DownloadStatus.running;
          }).receivedBytes
        : 0;
