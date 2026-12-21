import 'package:dart_twitter_api/twitter_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quax/tweet/_video.dart';
import 'package:quax/tweet/media_actions.dart';

void main() {
  Variant variant(String url, {int? bitrate, String contentType = 'video/mp4'}) => Variant()
    ..url = url
    ..bitrate = bitrate
    ..contentType = contentType;

  Future<TweetVideoUrls> build(List<Variant> variants) =>
      TweetVideoMetadata.streamUrlsBuilderFromVariants(variants)();

  group('TweetVideoMetadata.streamUrlsBuilderFromVariants()', () {
    test('Should list the MP4 files with the highest bitrate first', () async {
      final urls = await build([
        variant('https://video.x.com/master.m3u8', contentType: 'application/x-mpegURL'),
        variant('https://video.x.com/640x360/low.mp4', bitrate: 632000),
        variant('https://video.x.com/1280x720/high.mp4', bitrate: 2176000),
      ]);

      expect(urls.qualities.map((q) => q.label), ['720p', '360p'],
          reason: 'The quality menu should show the best one first and take the name from the '
              'size in the URL. The HLS file should not appear in the menu at all');
      expect(urls.streamUrl, contains('high.mp4'),
          reason: 'Playback should use the MP4 files and not the HLS playlist, because HLS gives '
              'the quality menu nothing to choose from');
    });

    test('Should use the first file when the tweet has no MP4', () async {
      final urls = await build([
        variant('https://video.x.com/master.m3u8',
            bitrate: 0, contentType: 'application/x-mpegURL'),
      ]);

      expect(urls.streamUrl, endsWith('master.m3u8'),
          reason: 'Live videos only ship HLS, which the player can read on its own, so it should '
              'be used rather than nothing');
      expect(urls.qualities, isEmpty,
          reason: 'There is no MP4 to choose from, so the quality menu should stay empty');
      expect(urls.downloadUrl, isNull,
          reason: 'There is no progressive file to save, so no download should be offered');
    });

    test('Should name a quality with its bitrate when the URL has no size in it', () async {
      final urls = await build([variant('https://video.x.com/clip.mp4', bitrate: 2500000)]);

      expect(urls.qualities, hasLength(1),
          reason: 'One MP4 file should give exactly one entry in the quality menu');
      expect(urls.qualities.first.label, '2.5 Mbps',
          reason: 'Not every MP4 URL carries the video size, so the bitrate should be used '
              'instead. Otherwise the quality menu shows an empty name');
    });

    test('Should estimate a rendition size from its bitrate and the clip duration', () async {
      final urls = await TweetVideoMetadata.streamUrlsBuilderFromVariants(
        [variant('https://video.x.com/1280x720/high.mp4', bitrate: 2176000)],
        durationMillis: 10000,
      )();

      expect(
        urls.qualities.single.estimatedBytes,
        2720000,
        reason:
            '2.176 Mbps over 10 s is 2.72 MB. The download sheet shows this estimate '
            'before (or instead of) an exact HEAD answer, so the math has to be right',
      );
    });

    test('Should leave the size estimate empty when the duration is unknown', () async {
      final urls = await build([
        variant('https://video.x.com/1280x720/high.mp4', bitrate: 2176000),
      ]);

      expect(
        urls.qualities.single.estimatedBytes,
        isNull,
        reason:
            'Without a duration the bitrate cannot become a size; showing a made-up '
            'number is worse than showing none',
      );
    });

    test('Should give no playable URL when the tweet has no video file at all', () async {
      late final Future<TweetVideoUrls> built;
      expect(() => built = build([]), returnsNormally,
          reason: 'TweetVideoMetadata.fromMedia passes `media.videoInfo?.variants ?? []`, so an '
              'empty list is an expected input and should be handled here. Throwing takes the '
              'video widget down instead of showing a tweet with nothing to play');
      await expectLater(built, completes,
          reason: 'Building the URLs should also succeed later on, not only synchronously');

      final urls = await built;
      expect(urls.streamUrl, isEmpty,
          reason: 'There is nothing to play, so the stream URL should be empty and let the player '
              'report the failure through its own error path');
      expect(urls.qualities, isEmpty,
          reason: 'There is no MP4 to choose from, so the quality menu should stay empty');
      expect(urls.downloadUrl, isNull,
          reason: 'There is no progressive file to save, so no download should be offered');
    });

    test('Should give no playable URL when every variant is missing its URL', () async {
      late final Future<TweetVideoUrls> built;
      expect(() => built = build([variant('', contentType: 'application/x-mpegURL')..url = null]),
          returnsNormally,
          reason: 'A variant can arrive without a URL, so it should be skipped rather than read '
              'and turned into a crash');
      await expectLater(built, completes,
          reason: 'Building the URLs should also succeed later on, not only synchronously');

      expect((await built).streamUrl, isEmpty,
          reason: 'No variant carries a URL, so there is nothing to play');
    });
  });

  group('largestVideoVariantUrl()', () {
    Media mediaWithVariants(List<Variant> variants) {
      final media = Media()
        ..type = 'video'
        ..mediaUrlHttps = 'https://pbs.twimg.com/poster.jpg'
        ..videoInfo = VideoInfo();
      media.videoInfo!.variants = variants;
      return media;
    }

    test('Should pick the highest-bitrate MP4 and ignore an HLS master', () {
      final media = mediaWithVariants([
        variant('https://video.x.com/master.m3u8', contentType: 'application/x-mpegURL'),
        variant('https://video.x.com/360.mp4', bitrate: 632000),
        variant('https://video.x.com/720.mp4', bitrate: 2176000),
      ]);

      expect(largestVideoVariantUrl(media), 'https://video.x.com/720.mp4',
          reason: 'The download/share action must keep the best file WhatsApp and the gallery can '
              'play, not the HLS playlist or the lowest quality');
    });

    test('Should return null when the tweet has no MP4 variant', () {
      final media = mediaWithVariants([
        variant('https://video.x.com/master.m3u8', contentType: 'application/x-mpegURL'),
      ]);

      expect(largestVideoVariantUrl(media), isNull,
          reason: 'Handing an HLS URL to the downloader used to save a playlist as a video');
    });
  });

  group('TweetVideoMetadata.fromMedia() aspect ratio', () {
    Media mediaWith(List<int>? aspectRatio) => Media()
      ..type = 'video'
      ..mediaUrlHttps = 'https://pbs.twimg.com/poster.jpg'
      ..videoInfo = VideoInfo()
      ..videoInfo!.aspectRatio = aspectRatio
      ..videoInfo!.variants = [];

    double ratioOf(List<int>? aspectRatio) => TweetVideoMetadata.fromMedia(mediaWith(aspectRatio)).aspectRatio;

    test('Should read a normal ratio', () {
      expect(ratioOf([16, 9]), closeTo(16 / 9, 0.0001),
          reason: 'A well-formed ratio is what sizes the player, so it must be used as given');
    });

    test('Should fall back to square instead of dividing by zero', () {
      expect(ratioOf([0, 0]), 1.0,
          reason: 'X has sent [0, 0] for media whose dimensions it dropped. Dividing by the zero '
              'denominator gives Infinity, which flows into AspectRatio and asserts a finite '
              'value — a red screen during build, outside any try/catch');
    });

    test('Should fall back to square on a present-but-empty list', () {
      expect(ratioOf([]), 1.0,
          reason: 'A list that is there but has no entries would otherwise be a RangeError on the '
              'first index');
    });

    test('Should fall back to square on a single-element list', () {
      expect(ratioOf([16]), 1.0,
          reason: 'The denominator is the second element; a one-element list has none');
    });

    test('Should fall back to square when there is no ratio at all', () {
      expect(ratioOf(null), 1.0,
          reason: 'videoInfo.aspectRatio is optional, and its absence is the ordinary case for '
              'media X has not fully processed');
    });
  });
}
