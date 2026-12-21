import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_twitter_api/twitter_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quax/catcher/exceptions.dart';
import 'package:quax/client/client.dart';
import 'package:quax/user.dart';
import 'package:quax/video_feed/video_feed_item.dart';
import 'package:quax/video_feed/video_feed_model.dart';

Media videoMedia({
  String? poster = 'https://pbs.twimg.com/poster.jpg',
  bool playable = true,
}) {
  final media = Media()
    ..type = 'video'
    ..mediaUrlHttps = poster;
  media.videoInfo = VideoInfo()
    ..aspectRatio = [16, 9]
    ..durationMillis = 12000
    ..variants = playable
        ? [
            Variant()
              ..url = 'https://video.twimg.com/clip.mp4'
              ..contentType = 'video/mp4'
              ..bitrate = 1000,
          ]
        : [];
  return media;
}

Media photoMedia() => Media()
  ..type = 'photo'
  ..mediaUrlHttps = 'https://pbs.twimg.com/photo.jpg';

Media gifMedia() => Media()
  ..type = 'animated_gif'
  ..mediaUrlHttps = 'https://pbs.twimg.com/gif.jpg';

TweetWithCard tweet({required String id, required List<Media> media}) {
  return TweetWithCard()
    ..idStr = id
    ..fullText = 'caption for $id'
    ..user = (UserWithExtra()
      ..idStr = 'user-$id'
      ..name = 'Name $id'
      ..screenName = 'handle'
      ..profileImageUrlHttps = 'https://pbs.twimg.com/profile.jpg')
    ..extendedEntities = (Entities()..media = media);
}

TweetChain chain(TweetWithCard value) =>
    TweetChain(id: value.idStr!, tweets: [value], isPinned: false);

TweetStatus page(List<TweetWithCard> tweets, {String? cursor}) => TweetStatus(
  chains: tweets.map(chain).toList(),
  cursorBottom: cursor,
  cursorTop: null,
);

void main() {
  setUp(VideoFeedLoader.resetForTests);

  test('Should pick the requested video and unwrap a retweet', () {
    final original = tweet(id: 'original', media: [photoMedia(), videoMedia()]);
    final wrapper = TweetWithCard()
      ..idStr = 'wrapper'
      ..user = (UserWithExtra()
        ..idStr = 'reposter'
        ..screenName = 'reposter')
      ..retweetedStatusWithCard = original;

    final item = VideoFeedItem.fromTweet(wrapper, preferredMediaIndex: 1);

    expect(
      item,
      isNotNull,
      reason: 'A retweeted post with a native video must be playable',
    );
    expect(
      item!.tweet.idStr,
      'original',
      reason: 'The author, caption and like target belong to the original post',
    );
    expect(
      item.mediaIndex,
      1,
      reason: 'The clip the reader tapped is the one that should open',
    );
    expect(
      item.handle,
      '@handle',
      reason: 'The reel shows the original author, not the reposter',
    );
  });

  test(
    'Should fall back to the first video when the requested page is a photo',
    () {
      final value = tweet(id: 'mixed', media: [photoMedia(), videoMedia()]);

      final item = VideoFeedItem.fromTweet(value);

      expect(
        item,
        isNotNull,
        reason: 'A post with a video later in its gallery is still playable',
      );
      expect(
        item!.mediaIndex,
        1,
        reason: 'A photo at the requested index must not hide the video',
      );
    },
  );

  test('Should ignore photos, GIFs and videos without a playable variant', () {
    expect(
      VideoFeedItem.fromTweet(tweet(id: 'photo', media: [photoMedia()])),
      isNull,
      reason: 'Photos do not belong in a video-only feed',
    );
    expect(
      VideoFeedItem.fromTweet(tweet(id: 'gif', media: [gifMedia()])),
      isNull,
      reason: 'Animated GIFs are not videos and have no player controls',
    );
    expect(
      VideoFeedItem.fromTweet(
        tweet(id: 'empty', media: [videoMedia(playable: false)]),
      ),
      isNull,
      reason: 'A video with no URL would make TweetVideoMetadata stream an empty source',
    );
    expect(
      VideoFeedItem.fromTweet(
        tweet(id: 'poster', media: [videoMedia(poster: null)]),
      ),
      isNull,
      reason: 'The player force-unwraps the poster URL, so a posterless result must be skipped',
    );
  });

  test('Should end pagination on empty, blank or unchanged cursors', () {
    final chains = [
      chain(tweet(id: '1', media: [videoMedia()])),
    ];

    expect(
      nextVideoFeedCursor(<TweetChain>[], 'c', null),
      isNull,
      reason: 'An empty page is the end even when the server sent a cursor',
    );
    expect(
      nextVideoFeedCursor(chains, null, null),
      isNull,
      reason: 'A missing bottom cursor ends the feed',
    );
    expect(
      nextVideoFeedCursor(chains, '', null),
      isNull,
      reason: 'A blank cursor must not be requested forever',
    );
    expect(
      nextVideoFeedCursor(chains, '0', null),
      isNull,
      reason: "X uses '0' as an end cursor in some timelines",
    );
    expect(
      nextVideoFeedCursor(chains, 'c', 'c'),
      isNull,
      reason: 'A cursor that did not advance would loop on the same page',
    );
    expect(
      nextVideoFeedCursor(chains, 'c2', 'c1'),
      'c2',
      reason: 'A genuinely new cursor continues the feed',
    );
  });

  test('Should page past media-poor pages and keep the seed once', () async {
    final seed = VideoFeedItem.fromTweet(
      tweet(id: 'seed', media: [videoMedia()]),
    )!;
    final first = page([
      tweet(id: 'photo-only', media: [photoMedia()]),
    ], cursor: 'c1');
    final second = page([
      tweet(id: 'seed', media: [videoMedia()]),
      tweet(id: 'new', media: [videoMedia()]),
    ]);

    final calls = <String?>[];
    final controller = VideoFeedController(
      seed: seed,
      loader: (cursor) async {
        calls.add(cursor);
        return cursor == null ? first : second;
      },
    );

    await controller.loadMore();

    expect(
      calls,
      [null, 'c1'],
      reason:
          'A page whose posts have no playable video must not stop the feed',
    );
    expect(
      controller.items.map((item) => item.key),
      ['seed', 'new'],
      reason: 'The seed stays first and the search copy of it is deduplicated',
    );
    expect(
      controller.hasMore,
      isFalse,
      reason: 'The page without a bottom cursor is the end',
    );
    expect(
      controller.loading,
      isFalse,
      reason: 'The tail page must not keep showing a spinner',
    );
  });

  test('Should discard a page that lands after a refresh', () async {
    final seed = VideoFeedItem.fromTweet(
      tweet(id: 'seed', media: [videoMedia()]),
    )!;
    final pending = Completer<TweetStatus>();
    final controller = VideoFeedController(
      seed: seed,
      loader: (_) => pending.future,
    );

    final request = controller.loadMore();
    controller.refresh();
    pending.complete(
      page([
        tweet(id: 'late', media: [videoMedia()]),
      ]),
    );
    await request;

    expect(
      controller.items.map((item) => item.key),
      ['seed'],
      reason: 'A response fetched for the previous chain must not enter the refreshed feed',
    );
    expect(
      controller.loading,
      isFalse,
      reason: 'A discarded response must not leave the pager stuck loading',
    );
  });

  test('Should fall back to home videos when search is unavailable', () async {
    final searchCalls = <String?>[];
    final homeCalls = <String?>[];
    final loader = VideoFeedLoader(
      search: (cursor) async {
        searchCalls.add(cursor);
        throw StateError('SearchTimeline 404');
      },
      home: (cursor) async {
        homeCalls.add(cursor);
        return cursor == null
            ? page([
                tweet(id: 'home-one', media: [videoMedia()]),
              ], cursor: 'h1')
            : page([
                tweet(id: 'home-two', media: [videoMedia()]),
              ]);
      },
    );
    final controller = VideoFeedController(loader: loader.load);

    await controller.loadMore();
    await controller.loadMore();

    expect(searchCalls, [
      null,
    ], reason: 'A broken search endpoint must not be retried for every page');
    expect(
      homeCalls,
      [null, 'h1'],
      reason: 'Once the feed falls back, the rest of the chain must stay on the home cursor',
    );
    expect(controller.items.map((item) => item.key), [
      'home-one',
      'home-two',
    ], reason: 'The fallback still has to produce a playable video feed');
  });

  test('Should retry search after a dropped connection', () async {
    final firstLoader = VideoFeedLoader(
      search: (_) async => throw const SocketException('offline'),
      home: (_) async =>
          page([tweet(id: 'home', media: [videoMedia()])]),
    );
    final first = VideoFeedController(loader: firstLoader.load);
    await first.loadMore();
    expect(
      first.items.map((item) => item.key),
      ['home'],
      reason: 'A network failure still falls back for the current reel open',
    );

    final searchCalls = <String?>[];
    final reopened = VideoFeedLoader(
      search: (cursor) async {
        searchCalls.add(cursor);
        return page([tweet(id: 'search', media: [videoMedia()])]);
      },
      home: (_) async => throw StateError('home must not be called'),
    );
    final second = VideoFeedController(loader: reopened.load);
    await second.loadMore();

    expect(
      searchCalls,
      [null],
      reason:
          'A dropped connection must not disable SearchTimeline for the rest of the process',
    );
    expect(
      second.items.map((item) => item.key),
      ['search'],
      reason: 'The retried search is the source once the connection is back',
    );
  });

  test('Should remember a rejected search endpoint across reel opens', () async {
    final rotated = VideoFeedLoader(
      search: (_) async => throw HttpException(http.Response('', 404)),
      home: (_) async =>
          page([tweet(id: 'home', media: [videoMedia()])]),
    );
    final first = VideoFeedController(loader: rotated.load);
    await first.loadMore();

    final retryCalls = <String?>[];
    final reopened = VideoFeedLoader(
      search: (cursor) async {
        retryCalls.add(cursor);
        return page([tweet(id: 'search', media: [videoMedia()])]);
      },
      home: (_) async =>
          page([tweet(id: 'home', media: [videoMedia()])]),
    );
    final second = VideoFeedController(loader: reopened.load);
    await second.loadMore();

    expect(
      retryCalls,
      isEmpty,
      reason:
          'A rotated SearchTimeline query id must not be paid for on every reel open',
    );
    expect(
      second.items.map((item) => item.key),
      ['home'],
      reason: 'A hard search rejection keeps the home source for the process',
    );
  });

  test('Should fall back when search answers with photos only', () async {
    final loader = VideoFeedLoader(
      search: (_) async => page([
        tweet(id: 'photo', media: [photoMedia()]),
      ]),
      home: (_) async => page([
        tweet(id: 'home', media: [videoMedia()]),
      ]),
    );
    final controller = VideoFeedController(loader: loader.load);

    await controller.loadMore();

    expect(
      controller.items.map((item) => item.key),
      ['home'],
      reason:
          'A search page with nothing playable must not end in an empty reel',
    );
  });

  test('Should read the recorded SearchTimeline video shape', () async {
    final raw = await File('test/fixtures/SearchTimeline/quax.json')
        .readAsString();
    final fixture = jsonDecode(raw) as Map<String, dynamic>;
    final result = parseSearchTimeline(
      fixture['body'] as Map<String, dynamic>,
      product: '${(fixture['variables'] as Map?)?['product'] ?? 'Latest'}',
    );
    final items = result.chains
        .expand((chain) => chain.tweets)
        .map(VideoFeedItem.fromTweet)
        .whereType<VideoFeedItem>()
        .toList();

    expect(
      items,
      isNotEmpty,
      reason:
          'The recorded search page contains a native video; if this drops, '
          'the parser or the extractor changed shape',
    );
    expect(
      items.first.tweetId,
      isNotEmpty,
      reason: 'A video page must carry the post id used by the player pool',
    );
    expect(
      items.first.media.videoInfo?.variants,
      isNotEmpty,
      reason: 'The player needs at least one variant URL',
    );
  });
}
