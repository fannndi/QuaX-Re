import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pref/pref.dart';
import 'package:quax/client/client.dart';
import 'package:quax/generated/l10n.dart';
import 'package:quax/home/home_feed_filter.dart';
import 'package:quax/home/home_seen_ids.dart';
import 'package:quax/tweet/paginated_tweet_list.dart';
import 'package:quax/tweet/tweet_context_scope.dart';
import 'package:quax/tweet/tweet_load_counter.dart';
import 'package:quax/user.dart';
import 'package:quax/utils/image_prefetch.dart';

/// The For You feed has no author to filter by, but [PaginatedTweetList] takes
/// a username it uses for per-account state. A constant, not a fake
/// [UserWithExtra] built once per process.
const _username = 'ForYou';

class ForYouTweets extends StatefulWidget {
  final TweetFeedController feed;

  /// The login this feed belongs to; the scroll memory is kept per account so
  /// switching back restores the right place.
  final String? accountId;

  const ForYouTweets(this.feed, {super.key, this.accountId});

  @override
  State<ForYouTweets> createState() => _ForYouTweetsState();
}

class _ForYouTweetsState extends State<ForYouTweets>
    with AutomaticKeepAliveClientMixin<ForYouTweets> {
  static const int pageSize = 20;
  final _loadCounter = TweetLoadCounter();
  @override
  bool get wantKeepAlive => true;

  Future<TweetStatus> _fetchTweets(String? cursor) async {
    // A refresh tells X what is already on screen, so the ranked feed answers
    // with different posts instead of the same launch slice.
    final seen = cursor == null ? seenTweetIdsFor(widget.feed.items) : null;

    final result = await Twitter.getTimelineTweets(
      _username,
      'profile',
      cursor: cursor,
      count: pageSize,
      includeReplies: false,
      seenTweetIds: seen,
      getTweetsCounter: _loadCounter.get,
      incrementTweetsCounter: _loadCounter.increment,
      resetTweetsCounter: _loadCounter.reset,
    );
    if (kDebugMode) {
      // One greppable line per fetch: a rotated endpoint answers 404 (logged
      // by the client) and a stale ranked slice answers an unchanged page.
      debugPrint(
        'QuaX foryou entries=${result.chains.length} seen=${seen?.length ?? 0} cursor=${result.cursorBottom ?? '-'}',
      );
    }
    return result;
  }

  Future<TweetPageResult> _loadTweets(String? cursor) async {
    final filter = HomeFeedFilter.fromPrefs(
      PrefService.of(context, listen: false),
    );
    final result = await fetchFilteredHomePage(
      filter: filter,
      cursor: cursor,
      // A refresh must not pull old posts from further pages; a first load
      // may scan extra pages so an active filter does not show an empty feed.
      skipEmptyPages: cursor != null || !widget.feed.hasItems,
      fetchPage: (pageCursor) async {
        final page = await _fetchTweets(pageCursor);
        return (chains: page.chains, nextCursor: page.cursorBottom);
      },
    );
    if (mounted) {
      // Warm the pictures just below the viewport.
      unawaited(prefetchChainImages(context, result.chains));
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return TweetContextScope(
      child: PaginatedTweetList(
        feed: widget.feed,
        feedId: 'foryou',
        loadPage: _loadTweets,
        username: _username,
        onRefresh: () async {},
        scrollKey: 'home.foryou.${widget.accountId ?? 'none'}',
        firstPageErrorPrefix: L10n.of(context).unable_to_load_the_tweets,
        newPageErrorPrefix: L10n.of(context)
            .unable_to_load_the_next_page_of_tweets,
        emptyMessage: L10n.of(context).unable_to_load_the_tweets_for_the_feed,
      ),
    );
  }
}
