part of 'downloads_model.dart';

/// queued: waiting for its turn (downloads run one at a time, so parallel
/// transfers never fight over the connection); paused: held by the user with
/// its partial bytes kept for a later resume.
enum DownloadStatus { queued, running, paused, done, error }

/// What a new download request would duplicate in the queue.
enum DownloadDuplicate { none, active, failed, finished }

/// One entry of the downloads queue / history. The item survives app
/// restarts through a small JSON ledger, so failed downloads can be retried
/// and finished ones stay listed.
class DownloadQueueItem {
  final String attemptId;
  final String fileName;
  final String url;
  final bool isVideo;
  final int receivedBytes;
  final int? totalBytes;
  final double speedMbPerSec;
  final DownloadStatus status;
  final String? error;
  // Where the file actually landed. Duplicate names get a timestamp suffix,
  // so the queue row cannot assume libraryPath/fileName still points at it.
  final String? savedPath;
  // A system save dialog can return a SAF content URI instead. It is kept
  // separate so no code ever passes `/document/...` to dart:io.
  final String? savedUri;
  // The object the partial bytes belong to. A resume sends the first of these
  // as If-Range, so a 206 can only continue the same file: without it a
  // re-encoded video at the same URL is spliced into the old one silently.
  final String? etag;
  final String? lastModified;
  // True while the entry waits because the network is metered and the
  // Wi-Fi-only setting is on. Persisted, so a restart keeps waiting instead of
  // coming back paused and needing a manual Resume-all.
  final bool heldForWifi;

  DownloadQueueItem({
    String? attemptId,
    required this.fileName,
    required this.url,
    required this.isVideo,
    required this.receivedBytes,
    this.totalBytes,
    this.speedMbPerSec = 0,
    this.status = DownloadStatus.running,
    this.error,
    this.savedPath,
    this.savedUri,
    this.etag,
    this.lastModified,
    this.heldForWifi = false,
  }) : attemptId = attemptId ?? const Uuid().v4();

  double get receivedMb => receivedBytes / 1048576;
  double? get totalMb => totalBytes == null ? null : totalBytes! / 1048576;

  /// What `If-Range` accepts: an entity tag first, the date only as a fallback.
  String? get validator => etag ?? lastModified;

  DownloadQueueItem copyWith({
    int? receivedBytes,
    int? totalBytes,
    double? speedMbPerSec,
    DownloadStatus? status,
    String? error,
    String? savedPath,
    String? savedUri,
    String? etag,
    String? lastModified,
    bool? heldForWifi,
    bool clearError = false,
  }) => DownloadQueueItem(
    attemptId: attemptId,
    fileName: fileName,
    url: url,
    isVideo: isVideo,
    receivedBytes: receivedBytes ?? this.receivedBytes,
    totalBytes: totalBytes ?? this.totalBytes,
    speedMbPerSec: speedMbPerSec ?? this.speedMbPerSec,
    status: status ?? this.status,
    error: clearError ? null : (error ?? this.error),
    savedPath: savedPath ?? this.savedPath,
    savedUri: savedUri ?? this.savedUri,
    etag: etag ?? this.etag,
    lastModified: lastModified ?? this.lastModified,
    heldForWifi: heldForWifi ?? this.heldForWifi,
  );

  Map<String, dynamic> toJson() => {
    'attemptId': attemptId,
    'fileName': fileName,
    'url': url,
    'isVideo': isVideo,
    'receivedBytes': receivedBytes,
    'totalBytes': totalBytes,
    'status': status.name,
    'error': error,
    'savedPath': savedPath,
    'savedUri': savedUri,
    'etag': etag,
    'lastModified': lastModified,
    'heldForWifi': heldForWifi,
  };

  factory DownloadQueueItem.fromJson(Map<String, dynamic> json) {
    final rawPath = json['savedPath'] as String?;
    final rawUri = json['savedUri'] as String?;
    final uriFromOldPath = rawPath?.startsWith('content://') == true
        ? rawPath
        : null;
    return DownloadQueueItem(
      attemptId: (json['attemptId'] as String?)?.isNotEmpty == true
          ? json['attemptId'] as String
          : null,
      fileName: json['fileName'] as String? ?? '',
      url: json['url'] as String? ?? '',
      isVideo: json['isVideo'] as bool? ?? false,
      receivedBytes: json['receivedBytes'] as int? ?? 0,
      totalBytes: json['totalBytes'] as int?,
      status: DownloadStatus.values.firstWhere(
        (s) => s.name == json['status'],
        orElse: () => DownloadStatus.error,
      ),
      error: json['error'] as String?,
      savedPath:
          rawPath != null &&
              !rawPath.startsWith('content://') &&
              !rawPath.startsWith('/document/')
          ? rawPath
          : null,
      savedUri: rawUri?.startsWith('content://') == true
          ? rawUri
          : uriFromOldPath,
      etag: json['etag'] as String?,
      lastModified: json['lastModified'] as String?,
      heldForWifi: json['heldForWifi'] as bool? ?? false,
    );
  }
}
