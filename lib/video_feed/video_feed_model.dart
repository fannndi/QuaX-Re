import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:quax/catcher/exceptions.dart';
import 'package:quax/client/client.dart';
import 'package:quax/video_feed/video_feed_item.dart';

/// The only read endpoint that returns a video-only stream in one request.
/// `Latest` keeps the cursor chain open; `Top` runs out of pages quickly.
const videoFeedQuery = 'filter:videos';

typedef VideoFeedPageLoader = Future<TweetStatus> Function(String? cursor);
typedef VideoFeedSourceLoader = Future<TweetStatus> Function(String? cursor);

/// The search endpoint is the best source, but it is also the first endpoint
/// to rotate or rate-limit. The home timeline is already working when the
/// reader is scrolling, so the feed falls back to its videos instead of
/// showing an empty screen.
///
/// Once the fallback is chosen, the whole remaining cursor chain stays on the
/// home timeline: search and home cursors are not interchangeable.
class VideoFeedLoader {
  final VideoFeedSourceLoader _search;
  final VideoFeedSourceLoader _home;
  bool _usingHome = false;

  /// A 404/401 on SearchTimeline is not going to heal between two swipes.
  /// Remember it for the process lifetime so every reel open does not pay the
  /// same failed request (and flag the accounts again); a restart retries it.
  static bool _searchUnavailable = false;

  @visibleForTesting
  static void resetForTests() => _searchUnavailable = false;

  VideoFeedLoader({VideoFeedSourceLoader? search, VideoFeedSourceLoader? home})
    : _search = search ?? _searchLive,
      _home = home ?? _homeLive;

  static Future<TweetStatus> _searchLive(String? cursor) {
    return Twitter.searchTweets(
      videoFeedQuery,
      cursor: cursor,
      product: 'Latest',
    );
  }

  static Future<TweetStatus> _homeLive(String? cursor) {
    return Twitter.getTimelineTweets(
      '',
      'home',
      count: 20,
      cursor: cursor,
      getTweetsCounter: () => 0,
      incrementTweetsCounter: () {},
    );
  }

  /// A rotated query id or a rejected login will not heal between two swipes.
  /// Network failures and rate limits do, so only those hard endpoint verdicts
  /// are remembered; anything else retries the search on the next open.
  static bool _isEndpointUnavailable(Object error) =>
      error is HttpException &&
          (error.statusCode == 404 || error.statusCode == 401) ||
      error is NoWorkingAccountException;

  Future<TweetStatus> load(String? cursor) async {
    if (_usingHome || _searchUnavailable) return _home(cursor);

    TweetStatus result;
    try {
      result = await _search(cursor);
    } catch (error) {
      // Do not strand the reader on a broken SearchTimeline; a home page may
      // still carry videos. Its cursor chain starts over when switching.
      if (_isEndpointUnavailable(error)) _searchUnavailable = true;
      _usingHome = true;
      return _home(null);
    }

    // A first page with no playable video is as unusable as an error for this
    // feed. The search operator normally guarantees videos, but X has answered
    // it with mixed media; the home timeline is still a better source.
    final hasPlayableVideo = result.chains.any(
      (chain) =>
          chain.tweets.any((tweet) => VideoFeedItem.fromTweet(tweet) != null),
    );
    if (cursor == null && !hasPlayableVideo) {
      _usingHome = true;
      return _home(null);
    }
    return result;
  }
}

/// The next cursor for a video page, or null at the end.
///
/// The rule is shared with the tweet feeds: stop on an empty page, a missing or
/// blank cursor, or a cursor that did not advance. The raw page decides this,
/// not the extracted videos, so a page of photos does not end the feed.
String? nextVideoFeedCursor(
  List<TweetChain> chains,
  String? next,
  String? cursor,
) {
  if (chains.isEmpty ||
      next == null ||
      next.isEmpty ||
      next == '0' ||
      next == cursor) {
    return null;
  }
  return next;
}

/// Screen-scoped pager for the vertical video feed.
///
/// This is deliberately not a [Store]: it is ephemeral paging state owned by
/// one route, the same shape as `SearchTweetsPagination`. A generation guard
/// keeps a page that was in flight across a refresh or an account switch from
/// landing in the new list.
class VideoFeedController {
  final VideoFeedItem? seed;
  final VideoFeedPageLoader _loader;
  final List<VideoFeedItem> _items = [];
  final Set<String> _seen = {};

  String? _cursor;
  bool _loading = false;
  bool _hasMore = true;
  Object? _error;
  StackTrace? _stackTrace;
  int _generation = 0;
  bool _disposed = false;

  VideoFeedController({this.seed, VideoFeedPageLoader? loader})
    : _loader = loader ?? VideoFeedLoader().load {
    final seed = this.seed;
    if (seed != null) {
      _items.add(seed);
      _seen.add(seed.key);
    }
  }

  List<VideoFeedItem> get items => UnmodifiableListView(_items);
  bool get loading => _loading;
  bool get hasMore => _hasMore;
  bool get isEmpty => _items.isEmpty;
  Object? get error => _error;
  StackTrace? get stackTrace => _stackTrace;

  /// Fetches pages until at least one playable video arrives, the cursor ends,
  /// or three empty pages have been walked. Three bounds the rate-limit cost of
  /// an unusually media-poor search page.
  Future<void> loadMore() async {
    if (_disposed || _loading || !_hasMore) return;

    final generation = _generation;
    _loading = true;
    _error = null;
    _stackTrace = null;

    try {
      var pages = 0;
      while (!_disposed && generation == _generation && _hasMore && pages < 3) {
        final cursor = _cursor;
        final result = await _loader(cursor);
        if (_disposed || generation != _generation) return;

        pages++;
        final pageItems = <VideoFeedItem>[];
        for (final chain in result.chains) {
          for (final tweet in chain.tweets) {
            final item = VideoFeedItem.fromTweet(tweet);
            if (item == null) continue;
            if (_seen.add(item.key)) pageItems.add(item);
          }
        }

        final next = nextVideoFeedCursor(
          result.chains,
          result.cursorBottom,
          cursor,
        );
        _cursor = next;
        _hasMore = next != null;
        _items.addAll(pageItems);

        if (pageItems.isNotEmpty || !_hasMore) break;
      }
    } catch (error, stackTrace) {
      if (_disposed || generation != _generation) return;
      _error = error;
      _stackTrace = stackTrace;
    } finally {
      if (!_disposed && generation == _generation) _loading = false;
    }
  }

  /// Drops the cursor chain and keeps the seed video at the top. The caller
  /// starts the replacement chain with [loadMore].
  void refresh() {
    _generation++;
    _loading = false;
    _error = null;
    _stackTrace = null;
    _cursor = null;
    _hasMore = true;
    _items.clear();
    _seen.clear();

    final seed = this.seed;
    if (seed != null) {
      _items.add(seed);
      _seen.add(seed.key);
    }
  }

  void dispose() {
    _disposed = true;
    _generation++;
  }
}
