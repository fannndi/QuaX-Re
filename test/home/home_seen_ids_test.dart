import 'package:flutter_test/flutter_test.dart';
import 'package:quax/client/client.dart';
import 'package:quax/home/home_seen_ids.dart';

TweetWithCard tweet(String? id) => TweetWithCard()..idStr = id;

void main() {
  test('Should collect tweet ids in feed order, skipping blanks and duplicates', () {
    final ids = seenTweetIdsFor([
      TweetChain(id: 'c1', tweets: [tweet('1'), tweet(null), tweet('2')], isPinned: false),
      TweetChain(id: 'c2', tweets: [tweet('2'), tweet(''), tweet('3')], isPinned: false),
    ]);

    expect(
      ids,
      ['1', '2', '3'],
      reason:
          'The refresh must report every post on screen once, without empty ids',
    );
  });

  test('Should stop at the seen-id limit', () {
    final ids = seenTweetIdsFor([
      TweetChain(
        id: 'c1',
        tweets: [for (var i = 0; i < 10; i++) tweet('$i')],
        isPinned: false,
      ),
    ], limit: 4);

    expect(
      ids,
      ['0', '1', '2', '3'],
      reason: 'The seen-tweet payload stays bounded like x.com\'s own refresh',
    );
  });

  test('Should return no seen ids when the feed has not loaded yet', () {
    expect(
      seenTweetIdsFor(null),
      isEmpty,
      reason: 'A first load has no on-screen posts to exclude',
    );
  });
}
