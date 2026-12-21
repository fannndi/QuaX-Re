import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:quax/downloads/saved_tweets.dart';
import 'package:quax/library/library_model.dart';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('saved_tweets_test');
  });

  tearDown(() {
    SavedTweetIndex.resetForTests();
    try {
      root.deleteSync(recursive: true);
    } catch (_) {
      // The test may already have removed it.
    }
  });

  group('SavedTweetIndex', () {
    test('Should round-trip a tweet through the ledger file', () async {
      final savedAt = DateTime.utc(2026, 12, 21, 10, 30);
      await SavedTweetIndex(root.path).register(
        'https://video.twimg.com/a.mp4',
        SavedTweetRef(tweetId: '123', username: 'fan', savedAt: savedAt),
      );

      SavedTweetIndex.resetForTests();
      final loaded = await SavedTweetIndex(root.path).load();

      final ref = loaded['https://video.twimg.com/a.mp4'];
      expect(ref?.tweetId, '123',
          reason: 'The Downloads tab groups by this id after the queue row is gone');
      expect(ref?.username, 'fan',
          reason: 'The card header shows who posted it without the tweet loaded');
      expect(ref?.savedAt, savedAt,
          reason: 'The timestamp survives as ISO-8601, not as a platform string');
      expect(
        File(p.join(root.path, SavedTweetIndex.fileName)).existsSync(),
        isTrue,
        reason: 'The ledger must live beside the media ledger in the library root',
      );
    });

    test('Should drop a damaged ledger instead of failing the tab', () async {
      File(p.join(root.path, SavedTweetIndex.fileName))
          .writeAsStringSync('{not json');

      expect(
        await SavedTweetIndex(root.path).load(),
        isEmpty,
        reason: 'A half-written ledger may only lose the grouping, never the '
            'media files or the screen',
      );
    });

    test('Should remove a URL when its media is deleted', () async {
      final index = SavedTweetIndex(root.path);
      final ref = SavedTweetRef(
        tweetId: '123',
        username: 'fan',
        savedAt: DateTime.utc(2026),
      );
      await index.register('https://video.twimg.com/a.mp4', ref);
      await index.register('https://video.twimg.com/b.mp4', ref);

      await index.removeUrls(['https://video.twimg.com/a.mp4']);
      SavedTweetIndex.resetForTests();

      final loaded = await SavedTweetIndex(root.path).load();
      expect(loaded.keys, ['https://video.twimg.com/b.mp4'],
          reason: 'Deleting one media of a tweet must keep its siblings grouped');
    });
  });

  group('groupSavedMedia()', () {
    LibraryEntry entry(String path, {int modifiedDay = 1}) => LibraryEntry(
      File(path),
      false,
      size: 100,
      modified: DateTime.utc(2026, 1, modifiedDay),
    );

    test('Should group media from the same tweet into one card', () {
      final groups = groupSavedMedia(
        mediaUrls: {'u1': 'C:/lib/one.jpg', 'u2': 'C:/lib/two.jpg'},
        refs: {
          'u1': SavedTweetRef(
            tweetId: '42',
            username: 'fan',
            savedAt: DateTime.utc(2026),
          ),
          'u2': SavedTweetRef(
            tweetId: '42',
            username: 'fan',
            savedAt: DateTime.utc(2026),
          ),
        },
        entries: [entry('C:/lib/one.jpg'), entry('C:/lib/two.jpg', modifiedDay: 2)],
      );

      expect(groups, hasLength(1),
          reason: 'Two media of one tweet are one card, not two');
      expect(groups.single.tweetId, '42');
      expect(groups.single.items, hasLength(2),
          reason: 'Both media stay listed so each can be deleted on its own');
    });

    test('Should keep a file without tweet info as its own card', () {
      final groups = groupSavedMedia(
        mediaUrls: {'u1': 'C:/lib/one.jpg'},
        refs: const {},
        entries: [entry('C:/lib/one.jpg')],
      );

      expect(groups, hasLength(1),
          reason: 'Downloads made before the tweet ledger existed still appear');
      expect(groups.single.tweetId, isNull);
      expect(groups.single.items.single.entry.name, 'one.jpg',
          reason: 'Without a tweet the file name is the only identity left');
    });

    test('Should skip a ledger row whose file is gone', () {
      final groups = groupSavedMedia(
        mediaUrls: {'u1': 'C:/lib/gone.jpg'},
        refs: const {},
        entries: const [],
      );

      expect(groups, isEmpty,
          reason: 'A file deleted outside the app must not leave a ghost card');
    });
  });
}
