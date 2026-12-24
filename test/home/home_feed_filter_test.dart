import 'package:dart_twitter_api/twitter_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pref/pref.dart';
import 'package:quax/client/client.dart';
import 'package:quax/constants.dart';
import 'package:quax/home/home_feed_filter.dart';

Media videoMedia({int? durationMillis = 180000}) {
  final media = Media()..type = 'video';
  media.videoInfo = VideoInfo()..durationMillis = durationMillis;
  return media;
}

Media gifMedia() => Media()..type = 'animated_gif';

Media photoMedia() => Media()..type = 'photo';

TweetWithCard tweet(String id, List<Media> media) => TweetWithCard()
  ..idStr = id
  ..extendedEntities = (Entities()..media = media);

TweetChain chain(TweetWithCard value) =>
    TweetChain(id: value.idStr!, tweets: [value], isPinned: false);

HomeFeedFilter filterFrom(Map<String, dynamic> cache) =>
    HomeFeedFilter.fromPrefs(PrefServiceCache(cache: cache));

void main() {
  test('Should keep every post when both Home filters are off', () {
    final filter = filterFrom(const {});

    expect(
      filter.isActive,
      isFalse,
      reason: 'Default prefs must not hide anything on Home',
    );
    expect(
      filter.acceptsChain(chain(tweet('text', const []))),
      isTrue,
      reason: 'Unfiltered Home keeps text posts',
    );
  });

  test('Should keep only native videos when Video only is on', () {
    final filter = filterFrom(const {optionHomeVideoOnly: true});

    expect(
      filter.acceptsChain(chain(tweet('video', [videoMedia()]))),
      isTrue,
      reason: 'Native videos belong in a Video only Home timeline',
    );
    expect(
      filter.acceptsChain(chain(tweet('text', const []))),
      isFalse,
      reason: 'Text-only posts must disappear from Video only',
    );
    expect(
      filter.acceptsChain(chain(tweet('photo', [photoMedia()]))),
      isFalse,
      reason: 'Photo posts must disappear from Video only',
    );
    expect(
      filter.acceptsChain(chain(tweet('gif', [gifMedia()]))),
      isFalse,
      reason: 'GIFs are skipped by the Video only filter',
    );
  });

  test('Should use retweeted media but not quoted media', () {
    final filter = filterFrom(const {optionHomeVideoOnly: true});
    final retweet = TweetWithCard()
      ..idStr = 'retweet'
      ..retweetedStatusWithCard = tweet('original', [videoMedia()]);
    final quote = TweetWithCard()
      ..idStr = 'quote'
      ..quotedStatusWithCard = tweet('quoted', [videoMedia()]);

    expect(
      filter.acceptsChain(chain(retweet)),
      isTrue,
      reason: 'A reposted video is still a video on the timeline',
    );
    expect(
      filter.acceptsChain(chain(quote)),
      isFalse,
      reason: 'A quoted video does not make the quoting post a video post',
    );
  });

  test('Should hide only short known-duration native videos', () {
    final filter = filterFrom(const {optionHomeHideShortVideos: true});

    expect(
      filter.acceptsChain(
        chain(tweet('short', [videoMedia(durationMillis: 119999)])),
      ),
      isFalse,
      reason: 'A video shorter than 2 minutes is hidden by default',
    );
    expect(
      filter.acceptsChain(
        chain(tweet('exact', [videoMedia(durationMillis: 120000)])),
      ),
      isTrue,
      reason: 'Exactly 2 minutes is not under 2 minutes',
    );
    expect(
      filter.acceptsChain(
        chain(tweet('unknown', [videoMedia(durationMillis: null)])),
      ),
      isTrue,
      reason: 'An unknown duration cannot be proven short',
    );
    expect(
      filter.acceptsChain(chain(tweet('text', const []))),
      isTrue,
      reason: 'Hide short videos leaves posts without video alone',
    );
    expect(
      filter.acceptsChain(chain(tweet('gif', [gifMedia()]))),
      isTrue,
      reason: 'GIFs are skipped and stay visible when only hiding short videos',
    );
  });

  test('Should combine Video only with hide short videos', () {
    final filter = filterFrom(const {
      optionHomeVideoOnly: true,
      optionHomeHideShortVideos: true,
    });

    expect(
      filter.acceptsChain(
        chain(tweet('short', [videoMedia(durationMillis: 60000)])),
      ),
      isFalse,
      reason: 'The two filters intersect: short videos are hidden too',
    );
    expect(
      filter.acceptsChain(
        chain(tweet('long', [videoMedia(durationMillis: 300000)])),
      ),
      isTrue,
      reason: 'A long native video passes both filters',
    );
    expect(
      filter.acceptsChain(chain(tweet('text', const []))),
      isFalse,
      reason: 'Video only still removes non-video posts',
    );
  });

  test('Should read preferences with a 2 minute default and clamping', () {
    final defaults = filterFrom(const {optionHomeHideShortVideos: true});
    expect(
      defaults.shortVideoThreshold,
      const Duration(minutes: 2),
      reason: 'The short-video threshold defaults to 2 minutes',
    );

    final custom = filterFrom(const {
      optionHomeHideShortVideos: true,
      optionHomeHideShortVideosMinutes: 5,
    });
    expect(
      custom.shortVideoThreshold,
      const Duration(minutes: 5),
      reason: 'The settings slider must change the threshold',
    );
    expect(
      custom.acceptsChain(
        chain(tweet('four', [videoMedia(durationMillis: 240000)])),
      ),
      isFalse,
      reason: 'Under 5 minutes is hidden once the threshold is 5',
    );

    final clamped = filterFrom(const {
      optionHomeHideShortVideosMinutes: 1000,
    });
    expect(
      clamped.shortVideoThreshold,
      Duration(minutes: maxHomeShortVideoMinutes),
      reason: 'Out-of-range stored values are clamped to the slider maximum',
    );
  });

  test('Should scan further pages when a page was fully filtered out', () async {
    final filter = filterFrom(const {optionHomeVideoOnly: true});
    final cursors = <String?>[];
    final pages = {
      null: (
        chains: [chain(tweet('text', const []))],
        nextCursor: 'c1',
      ),
      'c1': (
        chains: [chain(tweet('video', [videoMedia()]))],
        nextCursor: 'c2',
      ),
    };

    final result = await fetchFilteredHomePage(
      filter: filter,
      cursor: null,
      fetchPage: (cursor) async {
        cursors.add(cursor);
        return pages[cursor]!;
      },
    );

    expect(
      cursors,
      [null, 'c1'],
      reason: 'An all-filtered page must continue to the next cursor',
    );
    expect(
      result.chains.map((item) => item.id),
      ['video'],
      reason: 'The first matching video page is returned',
    );
    expect(
      result.nextCursor,
      'c2',
      reason: 'Pagination continues from the cursor of the page that matched',
    );
  });

  test('Should stop scanning at the first page with a matching post', () async {
    final filter = filterFrom(const {optionHomeVideoOnly: true});
    var calls = 0;

    await fetchFilteredHomePage(
      filter: filter,
      cursor: null,
      fetchPage: (cursor) async {
        calls++;
        return (
          chains: [
            chain(tweet('text', const [])),
            chain(tweet('video', [videoMedia()])),
          ],
          nextCursor: 'c1',
        );
      },
    );

    expect(
      calls,
      1,
      reason: 'No extra request is made once a page has an accepted post',
    );
  });

  test('Should limit a refresh to one raw page', () async {
    final filter = filterFrom(const {optionHomeVideoOnly: true});
    var calls = 0;

    final result = await fetchFilteredHomePage(
      filter: filter,
      cursor: null,
      skipEmptyPages: false,
      fetchPage: (cursor) async {
        calls++;
        return (chains: [chain(tweet('text', const []))], nextCursor: 'c1');
      },
    );

    expect(
      calls,
      1,
      reason: 'A refresh must not pull old posts from further pages',
    );
    expect(
      result.chains,
      isEmpty,
      reason: 'The single refresh page had no matching video posts',
    );
  });
}
