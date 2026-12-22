import 'package:quax/client/client.dart';

/// What one live probe read, and how many items the parser produced. A 200
/// with zero items is a moved response shape, not a healthy endpoint.
class EndpointProbeResult {
  const EndpointProbeResult(this.summary, this.itemCount);

  final String summary;
  final int itemCount;
}

class EndpointProbeCase {
  const EndpointProbeCase(
    this.run, {
    this.guestCapable = false,
    this.requireNonEmpty = true,
  });

  final Future<EndpointProbeResult> Function() run;

  /// Operations X answers without a session, so the guest probe covers them.
  final bool guestCapable;

  /// Some reads are legitimately empty (a fresh bookmarks or likes timeline);
  /// only the ones that must carry items assert on the count.
  final bool requireNonEmpty;
}

/// One probe per registered operation, built from the same client methods the
/// screens use. [screenName], [userId] and [tweetId] identify what to read:
/// the live test passes fixtures, the in-app diagnostic passes the active
/// account. Missing ids drop the operations that cannot be addressed, so the
/// diagnostic still runs the rest instead of hiding every result behind one
/// error.
Map<String, EndpointProbeCase> endpointProbeCases({
  required String screenName,
  String? userId,
  String? tweetId,
}) {
  final cases = <String, EndpointProbeCase>{
    'SearchTimeline': EndpointProbeCase(() async {
      final result = await Twitter.searchTweets(
        'quax',
        product: 'Latest',
        limit: 5,
      );
      return EndpointProbeResult(
        '${result.chains.length} chain(s)',
        result.chains.length,
      );
    }),
    'HomeTimeline': EndpointProbeCase(() async {
      final result = await Twitter.getTimelineTweets(
        'ForYou',
        'profile',
        count: 5,
        getTweetsCounter: () => 0,
        incrementTweetsCounter: () {},
      );
      return EndpointProbeResult(
        '${result.chains.length} chain(s)',
        result.chains.length,
      );
    }),
    'HomeLatestTimeline': EndpointProbeCase(() async {
      final result = await Twitter.getHomeLatestTimeline(
        count: 5,
        getTweetsCounter: () => 0,
        incrementTweetsCounter: () {},
      );
      return EndpointProbeResult(
        '${result.chains.length} chain(s)',
        result.chains.length,
      );
    }),
    'UserByScreenName': EndpointProbeCase(() async {
      final profile = await Twitter.getProfileByScreenName(screenName);
      return EndpointProbeResult('@${profile.user.screenName}', 1);
    }, guestCapable: true),
    'Bookmarks': EndpointProbeCase(() async {
      final result = await Twitter.getBookmarks(
        count: 5,
        getTweetsCounter: () => 0,
        incrementTweetsCounter: () {},
      );
      return EndpointProbeResult(
        '${result.chains.length} chain(s)',
        result.chains.length,
      );
    }, requireNonEmpty: false),
  };

  final id = userId;
  if (id != null) {
    final uid = id;
    cases.addAll({
      'UserByRestId': EndpointProbeCase(() async {
        final profile = await Twitter.getProfileById(uid);
        return EndpointProbeResult('@${profile.user.screenName}', 1);
      }),
      'Following': EndpointProbeCase(() async {
        final result = await Twitter.friendsList(uid, 5);
        return EndpointProbeResult(
          '${result.users?.length ?? 0} user(s)',
          result.users?.length ?? 0,
        );
      }),
      'Followers': EndpointProbeCase(() async {
        final result = await Twitter.followersList(uid, 5);
        return EndpointProbeResult(
          '${result.users?.length ?? 0} user(s)',
          result.users?.length ?? 0,
        );
      }),
      'Likes': EndpointProbeCase(() async {
        final result = await Twitter.getLikes(
          uid,
          count: 5,
          getTweetsCounter: () => 0,
          incrementTweetsCounter: () {},
        );
        return EndpointProbeResult(
          '${result.chains.length} chain(s)',
          result.chains.length,
        );
      }, requireNonEmpty: false),
      'UserVideoTimeline': EndpointProbeCase(() async {
        final result = await Twitter.getTweets(
          uid,
          'media',
          const [],
          count: 5,
          getTweetsCounter: () => 0,
          incrementTweetsCounter: () {},
        );
        return EndpointProbeResult(
          '${result.chains.length} chain(s)',
          result.chains.length,
        );
      }),
      'UserMedia': EndpointProbeCase(() async {
        final result = await Twitter.getTweets(
          uid,
          'photos',
          const [],
          count: 5,
          getTweetsCounter: () => 0,
          incrementTweetsCounter: () {},
        );
        return EndpointProbeResult(
          '${result.chains.length} chain(s)',
          result.chains.length,
        );
      }),
      'UserRepliesTimeline': EndpointProbeCase(() async {
        final result = await Twitter.getTweets(
          uid,
          'profile',
          const [],
          count: 5,
          getTweetsCounter: () => 0,
          incrementTweetsCounter: () {},
        );
        return EndpointProbeResult(
          '${result.chains.length} chain(s)',
          result.chains.length,
        );
      }),
      'UserOriginalsTimeline': EndpointProbeCase(() async {
        final result = await Twitter.getTweets(
          uid,
          'profile',
          const [],
          count: 5,
          includeReplies: false,
          getTweetsCounter: () => 0,
          incrementTweetsCounter: () {},
        );
        return EndpointProbeResult(
          '${result.chains.length} chain(s)',
          result.chains.length,
        );
      }),
    });
  }

  final tid = tweetId;
  if (tid != null) {
    cases['TweetDetail'] = EndpointProbeCase(() async {
      final result = await Twitter.getTweet(tid);
      return EndpointProbeResult(
        '${result.chains.length} chain(s)',
        result.chains.length,
      );
    });
  }
  return cases;
}
