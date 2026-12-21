import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quax/client/client.dart';
import 'package:quax/home/_feed.dart';
import 'package:quax/tweet/paginated_tweet_list.dart';

TweetChain chain(String id) => TweetChain(id: id, tweets: const [], isPinned: false);

TweetPageResult page(List<String> ids, String? cursor) =>
    (chains: ids.map(chain).toList(), nextCursor: cursor);

void main() {
  group('HomeFeeds.resetForAccountSwitch()', () {
    test('Should drop both feeds instead of keeping the previous login\'s posts', () {
      final feeds = HomeFeeds();
      addTearDown(feeds.dispose);

      feeds.forYou.applyFirstPage(page(['1', '2'], 'c1'));
      feeds.following.applyFirstPage(page(['1', '2'], 'c1'));

      feeds.resetForAccountSwitch();

      expect(feeds.forYou.items, isNull,
          reason: 'The ranked For You feed belongs to the previous account and must not '
              'survive the switch');
      expect(feeds.following.items, isNull,
          reason: 'The Following timeline is account-scoped too, so leaving it under the new '
              'login would show the old account\'s posts');
    });

    test('Should not merge a page from the previous account into the Following feed', () {
      final feeds = HomeFeeds();
      addTearDown(feeds.dispose);

      feeds.following.applyFirstPage(page(['old1', 'old2'], 'c1'));
      feeds.resetForAccountSwitch();
      feeds.following.applyFirstPage(page(['new1'], null));

      expect(feeds.following.items?.map((c) => c.id), ['new1'],
          reason: 'The chronological feed merges refreshes; without the reset the previous '
              'account\'s posts would sit below the new account\'s first page');
    });

    test('Should ignore a first page that was in flight when the account switched', () async {
      final feeds = HomeFeeds();
      addTearDown(feeds.dispose);

      final gate = Completer<TweetPageResult>();
      feeds.following.loader = (_) => gate.future;
      final stale = feeds.following.softRefresh();

      feeds.resetForAccountSwitch();
      gate.complete(page(['old1'], null));
      await stale;

      expect(feeds.following.items, isNull,
          reason: 'A response requested for the previous account must not land in the new '
              'account\'s feed once the switch has cancelled it');
    });
  });
}
