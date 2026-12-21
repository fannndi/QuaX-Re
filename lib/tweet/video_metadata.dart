import 'package:dart_twitter_api/twitter_api.dart';
import 'package:quax/tweet/video_quality.dart';
import 'package:quax/utils/iterables.dart';
class TweetVideoUrls {
  final String streamUrl;
  final String? downloadUrl;
  final List<TweetVideoQuality> qualities;

  TweetVideoUrls(this.streamUrl, this.downloadUrl, {this.qualities = const []});
}

class TweetVideoMetadata {
  final double aspectRatio;
  final String? imageUrl;
  final Future<TweetVideoUrls> Function() streamUrlsBuilder;
  final int? durationMillis;

  /// Every rendition URL X listed for this clip. A download may have saved any
  /// one of them, so the offline lookup checks them all instead of only the
  /// quality the player picked this time.
  final List<String> sourceUrls;

  TweetVideoMetadata(
    this.aspectRatio,
    this.imageUrl,
    this.streamUrlsBuilder, {
    this.durationMillis,
    this.sourceUrls = const [],
  });

  static Future<TweetVideoUrls> Function() streamUrlsBuilderFromVariants(
    List<Variant> variants, {
    int? durationMillis,
  }) {
    // Use the progressive MP4 variants (highest bitrate first), not X's HLS
    // master playlist (variants[0]): the MP4 list is what powers the in-player
    // quality picker. Fall back to variants[0] only when no MP4 exists (e.g.
    // live broadcasts), which the player handles over HLS natively.
    final qualities = mp4QualitiesFromVariants(
      variants,
      durationMillis: durationMillis,
    );

    final mp4Url = qualities.isNotEmpty ? qualities.first.url : null;
    final streamUrl =
        mp4Url ?? variants.firstWhereOrNull((e) => e.url != null)?.url ?? '';

    return () async => TweetVideoUrls(streamUrl, mp4Url, qualities: qualities);
  }

  /// The progressive MP4 renditions of a clip, best first. Shared by playback
  /// and download so both offer the same list.
  static List<TweetVideoQuality> mp4QualitiesFromVariants(
    List<Variant> variants, {
    int? durationMillis,
  }) {
    final mp4Variants = variants
        .where((e) => e.bitrate != null)
        .where((e) => e.url != null)
        .where((e) => e.contentType == 'video/mp4')
        .sorted((a, b) => -(a.bitrate!.compareTo(b.bitrate!)))
        .toList();
    final durationSeconds = durationMillis == null || durationMillis <= 0
        ? null
        : durationMillis / 1000;

    return [
      for (final variant in mp4Variants)
        TweetVideoQuality(
          variant.url!,
          _qualityLabel(variant.url!, variant.bitrate),
          bitrate: variant.bitrate,
          estimatedBytes: durationSeconds == null
              ? null
              : (variant.bitrate! * durationSeconds / 8).round(),
        ),
    ];
  }

  // Resolution tag from X's MP4 URL path (`.../1280x720/...`), else the bitrate.
  static String _qualityLabel(String url, int? bitrate) {
    var match = RegExp(r'/(\d+)x(\d+)/').firstMatch(url);
    if (match != null) {
      return '${match.group(2)}p';
    }
    if (bitrate != null) {
      return '${(bitrate / 1000000).toStringAsFixed(1)} Mbps';
    }
    return '—';
  }

  factory TweetVideoMetadata.fromMedia(Media media) {
    // Bounded like the grid's own _aspectRatioFor: X has sent [0, 0] for media
    // whose dimensions it dropped, and a present-but-empty list gives a
    // RangeError. This runs during build for every video tile, outside any
    // try/catch.
    var aspectRatio = 1.0;
    final ar = media.videoInfo?.aspectRatio;
    if (ar != null && ar.length >= 2 && ar[1] != 0) {
      aspectRatio = ar[0] / ar[1];
    }

    var variants = media.videoInfo?.variants ?? [];
    var imageUrl = media.mediaUrlHttps!;

    return TweetVideoMetadata(
      aspectRatio,
      imageUrl,
      streamUrlsBuilderFromVariants(
        variants,
        durationMillis: media.videoInfo?.durationMillis,
      ),
      durationMillis: media.videoInfo?.durationMillis,
      sourceUrls: [
        for (final variant in variants)
          if (variant.url != null) variant.url!,
      ],
    );
  }
}
/// X-style duration label for a video: `0:42`, `4:05`, `1:02:09`. Empty when
/// the duration is unknown, so callers can hide their chip.
String formatVideoDuration(int? millis) {
  if (millis == null || millis <= 0) {
    return '';
  }
  final totalSeconds = millis ~/ 1000;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:$seconds';
  }
  return '$minutes:$seconds';
}
