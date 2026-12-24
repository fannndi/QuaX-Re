import 'package:pref/pref.dart';
import 'package:quax/client/client.dart';
import 'package:quax/constants.dart';
import 'package:quax/tweet/paginated_tweet_list.dart';

/// The preference keys that change how the Home timelines are filtered.
const List<String> homeFeedFilterPrefKeys = [
  optionHomeVideoOnly,
  optionHomeHideShortVideos,
  optionHomeHideShortVideosMinutes,
];

/// How many raw pages one Home load may scan when every entry is filtered out.
const int maxFilteredHomePages = 5;

/// What the Home feeds keep: only native videos, and/or no short videos.
class HomeFeedFilter {
  const HomeFeedFilter({
    required this.videoOnly,
    required this.hideShortVideos,
    required this.shortVideoThreshold,
  });

  factory HomeFeedFilter.fromPrefs(BasePrefService prefs) {
    final storedMinutes =
        prefs.get<int>(optionHomeHideShortVideosMinutes) ??
        defaultHomeShortVideoMinutes;
    return HomeFeedFilter(
      videoOnly: prefs.get<bool>(optionHomeVideoOnly) ?? false,
      hideShortVideos: prefs.get<bool>(optionHomeHideShortVideos) ?? false,
      shortVideoThreshold: Duration(
        minutes: _clampMinutes(storedMinutes),
      ),
    );
  }

  final bool videoOnly;
  final bool hideShortVideos;
  final Duration shortVideoThreshold;

  bool get isActive => videoOnly || hideShortVideos;

  bool acceptsChain(TweetChain chain) {
    if (!isActive) return true;
    if (chain.tweets.isEmpty) return false;
    return acceptsTweet(chain.tweets.first);
  }

  bool acceptsTweet(TweetWithCard tweet) {
    if (!isActive) return true;
    final actual = tweet.retweetedStatusWithCard ?? tweet;
    if (actual.isTombstone ?? false) return false;

    final videoDurations = _nativeVideoDurations(actual);
    if (videoDurations.isEmpty) return !videoOnly;
    if (hideShortVideos &&
        _allKnownShorterThan(videoDurations, shortVideoThreshold)) {
      return false;
    }
    return true;
  }

  static int _clampMinutes(int minutes) {
    if (minutes < minHomeShortVideoMinutes) return minHomeShortVideoMinutes;
    if (minutes > maxHomeShortVideoMinutes) return maxHomeShortVideoMinutes;
    return minutes;
  }

  /// Native videos only: `animated_gif` is deliberately not a video here.
  static List<int?> _nativeVideoDurations(TweetWithCard tweet) {
    final media = tweet.extendedEntities?.media;
    if (media == null) return const [];
    return [
      for (final item in media)
        if (item.type == 'video') item.videoInfo?.durationMillis,
    ];
  }

  static bool _allKnownShorterThan(
    List<int?> durations,
    Duration threshold,
  ) {
    final limit = threshold.inMilliseconds;
    for (final duration in durations) {
      // Unknown duration: cannot prove the clip is short, so keep it.
      if (duration == null || duration <= 0) return false;
      if (duration >= limit) return false;
    }
    return true;
  }
}

/// Applies [filter] to one Home page, scanning a few extra pages while every
/// filtered entry was dropped so an active filter does not empty the timeline.
Future<TweetPageResult> fetchFilteredHomePage({
  required HomeFeedFilter filter,
  required String? cursor,
  required Future<TweetPageResult> Function(String? cursor) fetchPage,
  bool skipEmptyPages = true,
}) async {
  if (!filter.isActive) return fetchPage(cursor);

  final accepted = <TweetChain>[];
  var pageCursor = cursor;
  String? nextCursor;
  final pageLimit = skipEmptyPages ? maxFilteredHomePages : 1;

  for (var page = 0; page < pageLimit; page++) {
    final result = await fetchPage(pageCursor);
    accepted.addAll(result.chains.where(filter.acceptsChain));
    nextCursor = result.nextCursor;
    if (accepted.isNotEmpty) break;
    if (result.chains.isEmpty) break;
    if (nextCursor == null || nextCursor.isEmpty || nextCursor == pageCursor) {
      break;
    }
    pageCursor = nextCursor;
  }

  return (chains: accepted, nextCursor: nextCursor);
}
