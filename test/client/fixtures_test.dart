import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quax/generated/l10n.dart';
import 'package:quax/constants.dart';
import 'package:quax/client/client.dart';
import 'package:quax/profile/profile_model.dart';

/// One recorded X response, with the scenario that produced it.
class Fixture {
  Fixture(this.path, Map<String, dynamic> json)
    : scenario = json['scenario'] as String? ?? path,
      sourceUrl = json['sourceUrl'] as String? ?? '',
      queryId = json['queryId'] as String? ?? '',
      variables = json['variables'] as Map<String, dynamic>? ?? const {},
      body = json['body'] as Map<String, dynamic>? ?? const {};

  final String path;
  final String scenario;
  final String sourceUrl;
  final String queryId;
  final Map<String, dynamic> variables;
  final Map<String, dynamic> body;

  @override
  String toString() => scenario;
}

List<Fixture> fixturesOf(String operation) {
  final directory = Directory('test/fixtures/$operation');
  if (!directory.existsSync()) {
    return const [];
  }
  final files =
      directory
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.json'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  return files
      .map(
        (file) => Fixture(
          file.path,
          jsonDecode(file.readAsStringSync()) as Map<String, dynamic>,
        ),
      )
      .toList();
}

TweetStatus profileTimeline(Fixture fixture) => createUnconversationedChains(
  fixture.body,
  'tweet',
  const [],
  true,
);

/// Every tweet in a timeline, threads flattened.
List<TweetWithCard> allTweets(TweetStatus status) =>
    status.chains.expand((chain) => chain.tweets).toList();

/// The check that matters most across every fixture: X stopped sending a
/// `legacy` block on users, and the code used to skip the author silently when
/// it was missing. A tweet without an author renders blank, without an error.
void expectEveryTweetHasAnAuthor(List<TweetWithCard> tweets, Fixture fixture) {
  final orphans = tweets
      .where((tweet) => tweet.isTombstone != true)
      .where((tweet) => tweet.user?.screenName == null)
      .map((tweet) => tweet.idStr ?? '?')
      .toList();
  expect(
    orphans,
    isEmpty,
    reason:
        'Every tweet should carry its author. ${orphans.length} of ${tweets.length} '
        'have none, so they would render with no name and no avatar. '
        'Fixture: ${fixture.path}',
  );
}

void main() {
  // parseProfile words its errors through L10n, so the delegate has to be
  // loaded before any of them can be raised.
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await L10n.load(const Locale('en'));
  });

  group('fixture folders', () {
    test('Should only keep fixture folders for registered GraphQL operations', () {
      final folders = Directory('test/fixtures')
          .listSync()
          .whereType<Directory>()
          .map((dir) => dir.uri.pathSegments.where((s) => s.isNotEmpty).last)
          .toList()
        ..sort();

      // UserTweets is the old profile-timeline operation whose queryId now
      // 404s; its fixture stays as a parser-shape sample only.
      const legacyParserFixtures = {'UserTweets'};
      expect(folders, isNotEmpty,
          reason: 'The recorded-shape suite runs from these folders');
      expect(
        folders.where(
          (folder) => !graphQlEndpoints.containsKey(folder),
        ),
        everyElement(isIn(legacyParserFixtures)),
        reason: 'A fixture folder with no endpoint in graphQlEndpoints can never be '
            'probed or kept fresh when X rotates the queryId',
      );
    });
  });

  group('UserByScreenName', () {
    for (final fixture in fixturesOf('UserByScreenName')) {
      test(fixture.scenario, () {
        Profile? profile;
        TwitterError? error;
        try {
          profile = parseProfile(fixture.body, fixture.sourceUrl);
        } on TwitterError catch (thrown) {
          error = thrown;
        }

        if (profile == null) {
          // A profile that cannot be read must say why. Silence here shows as a
          // blank screen with no explanation.
          expect(
            error?.code,
            anyOf(50, 63, -1),
            reason:
                'An unreadable profile should raise a known error: 50 not found, '
                '63 suspended, -1 otherwise unavailable',
          );
          return;
        }

        final user = profile.user;
        expect(
          user.idStr,
          isNotEmpty,
          reason: 'The profile should keep its numeric id, which every later request needs',
        );
        expect(
          user.screenName,
          isNotEmpty,
          reason: 'The profile should keep its handle, which titles the screen',
        );
        expect(
          user.name,
          isNotNull,
          reason: 'The profile should keep its display name',
        );
        expect(
          user.createdAt,
          isNotNull,
          reason: 'The join date should parse from the X date format',
        );
        expect(
          user.profileImageUrlHttps,
          isNotNull,
          reason: 'The avatar URL should be read, now that it moved out of the legacy block',
        );
        expect(
          user.followersCount,
          isNotNull,
          reason: 'The follower count should be read from relationship_counts',
        );
        expect(
          user.statusesCount,
          isNotNull,
          reason: 'The tweet count should be read from tweet_counts',
        );
      });
    }
  });

  group('TweetDetail', () {
    for (final fixture in fixturesOf('TweetDetail')) {
      test(fixture.scenario, () {
        final tweets = allTweets(parseTweetDetail(fixture.body));
        expect(
          tweets,
          isNotEmpty,
          reason: 'Opening a tweet should yield at least the tweet itself',
        );
        expectEveryTweetHasAnAuthor(tweets, fixture);
      });
    }
  });

  group('UserTweets', () {
    for (final fixture in fixturesOf('UserTweets')) {
      test(fixture.scenario, () {
        final status = profileTimeline(fixture);
        final tweets = allTweets(status);
        expect(
          tweets,
          isNotEmpty,
          reason: 'A profile timeline with posts should yield tweets',
        );
        expect(
          status.cursorBottom,
          isNotNull,
          reason: 'A timeline should expose a bottom cursor, or the next page is unreachable',
        );
        expectEveryTweetHasAnAuthor(tweets, fixture);
      });
    }
  });

  group('SearchTimeline', () {
    for (final fixture in fixturesOf('SearchTimeline')) {
      test(fixture.scenario, () {
        if (fixture.variables['product'] == 'People') {
          final page = parseSearchUsers(fixture.body);
          expect(
            page.users,
            isNotEmpty,
            reason: 'A People fixture must be dispatched to the user parser, not the tweet parser',
          );
          expect(
            page.users.map((user) => user.screenName),
            everyElement(isNotEmpty),
            reason: 'Every parsed search user must keep the handle shown in the result',
          );
          expect(
            page.nextCursor,
            isNotNull,
            reason: 'A populated People page must expose the cursor needed for the next page',
          );
          return;
        }
        final tweets = allTweets(
          parseSearchTimeline(
            fixture.body,
            product: '${fixture.variables['product'] ?? 'Latest'}',
          ),
        );
        expect(
          tweets,
          isNotEmpty,
          reason: 'A tweet-search fixture with results must yield tweets',
        );
        expectEveryTweetHasAnAuthor(tweets, fixture);
      });
    }
  });

  group('HomeTimeline', () {
    for (final fixture in fixturesOf('HomeTimeline')) {
      test(fixture.scenario, () {
        // HomeLatestTimeline (the Following feed) answers with the same body
        // shape, so this also covers the parsing side of that timeline.
        final status = createTimelineChains(
          fixture.body,
          'tweet',
          const [],
          false,
        );
        final tweets = allTweets(status);
        expect(
          tweets,
          isNotEmpty,
          reason: 'A home timeline with posts should yield tweets',
        );
        expect(
          status.cursorBottom,
          isNotNull,
          reason: 'A timeline should expose a bottom cursor, or the next page is unreachable',
        );
        expectEveryTweetHasAnAuthor(tweets, fixture);
      });
    }
  });

  group('Bookmarks', () {
    for (final fixture in fixturesOf('Bookmarks')) {
      test(fixture.scenario, () {
        final status = parseBookmarkTimeline(fixture.body);
        final tweets = allTweets(status);
        expect(
          tweets,
          isNotEmpty,
          reason: 'A bookmarks page with posts should yield tweets',
        );
        expect(
          status.cursorBottom,
          isNotNull,
          reason: 'A bookmarks page should expose a bottom cursor, or the next page is unreachable',
        );
        expect(
          tweets.any((tweet) => tweet.bookmarked == true),
          isTrue,
          reason:
              'The bookmarks timeline carries the viewer bookmark flag; dropping '
              'it leaves every Saved badge hidden on this screen',
        );
        expectEveryTweetHasAnAuthor(tweets, fixture);
      });
    }
  });

  group('Likes', () {
    for (final fixture in fixturesOf('Likes')) {
      test(fixture.scenario, () {
        // The Likes timeline nests under data.user.result.timeline, the same
        // shape as a profile timeline, so the same parser reads it.
        final status = profileTimeline(fixture);
        final tweets = allTweets(status);
        expect(
          tweets,
          isNotEmpty,
          reason: 'A likes page with posts should yield tweets',
        );
        expect(
          status.cursorBottom,
          isNotNull,
          reason: 'A likes page should expose a bottom cursor, or the next page is unreachable',
        );
        expect(
          tweets.any((tweet) => tweet.favorited == true),
          isTrue,
          reason:
              'The likes timeline marks the viewer like; dropping the flag hides '
              'the online-liked badge on the account Likes tab',
        );
        expectEveryTweetHasAnAuthor(tweets, fixture);
      });
    }
  });

  for (final operation in ['Following', 'Followers']) {
    group(operation, () {
      for (final fixture in fixturesOf(operation)) {
        test(fixture.scenario, () {
          final page = parseFollows(fixture.body);
          expect(
            page.users,
            isNotNull,
            reason:
                'A follow list should come back as a list, even an empty one',
          );

          final anonymous = page.users!
              .where((user) => user.screenName == null)
              .length;
          expect(
            anonymous,
            0,
            reason:
                'Each account in the list should keep its handle. '
                'They used to be dropped whole when the legacy block went missing.',
          );
        });
      }
    });
  }
}
