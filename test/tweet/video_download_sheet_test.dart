import 'package:dart_twitter_api/twitter_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quax/generated/l10n.dart';
import 'package:quax/tweet/video_download_sheet.dart';
import 'package:quax/tweet/video_quality.dart';

Variant variant(String url, int bitrate, {String contentType = 'video/mp4'}) =>
    Variant()
      ..url = url
      ..bitrate = bitrate
      ..contentType = contentType;

Media video({List<Variant>? variants, int? durationMillis}) {
  final media = Media()
    ..type = 'video'
    ..mediaUrlHttps = 'https://pbs.twimg.com/poster.jpg'
    ..videoInfo = VideoInfo();
  media.videoInfo!.variants = variants;
  media.videoInfo!.durationMillis = durationMillis;
  return media;
}

void main() {
  group('downloadOptionsForMedia()', () {
    test('Should offer every MP4 rendition, best first, with a size estimate', () {
      final options = downloadOptionsForMedia(
        video(
          durationMillis: 10000,
          variants: [
            variant('https://video.x.com/master.m3u8', 0,
                contentType: 'application/x-mpegURL'),
            variant('https://video.x.com/640x360/low.mp4', 632000),
            variant('https://video.x.com/1280x720/high.mp4', 2176000),
          ],
        ),
      );

      expect(
        options.map((option) => option.label),
        ['720p', '360p'],
        reason:
            'The sheet mirrors the player list: the HLS master has no bitrate and '
            'is not a saveable file, and the best MP4 comes first',
      );
      expect(
        options.first.estimatedBytes,
        2720000,
        reason: '2.176 Mbps over 10 s is 2.72 MB, shown before the HEAD answers',
      );
    });

    test('Should offer nothing for a clip without a progressive MP4', () {
      final options = downloadOptionsForMedia(
        video(
          variants: [
            variant('https://video.x.com/master.m3u8', 0,
                contentType: 'application/x-mpegURL'),
          ],
        ),
      );

      expect(
        options,
        isEmpty,
        reason:
            'An HLS playlist is not a file; the caller falls back to the single '
            'stream URL instead of pretending it is a quality choice',
      );
    });
  });

  group('sanitizedDownloadName()', () {
    test('Should keep a clean name', () {
      expect(sanitizedDownloadName('user-clip.mp4', fallbackExtension: 'mp4'),
          'user-clip.mp4');
    });

    test('Should add the extension when the reader removed it', () {
      expect(
        sanitizedDownloadName('holiday clip', fallbackExtension: 'mp4'),
        'holiday clip.mp4',
        reason:
            'The media scanner keys on the extension; a file without one never '
            'shows up in the gallery',
      );
    });

    test('Should replace the characters Android rejects', () {
      expect(
        sanitizedDownloadName('a/b:c*?"<>|.mp4', fallbackExtension: 'mp4'),
        'a_b_c______.mp4',
        reason:
            'A slash would silently save into a subfolder and the rest make the '
            'file unopenable on some devices',
      );
    });

    test('Should refuse a name that is only dots', () {
      expect(
        sanitizedDownloadName('..', fallbackExtension: 'mp4'),
        isEmpty,
        reason: '".." resolves to the parent folder, so it must never be saved',
      );
    });

    test('Should cap the name while keeping the extension', () {
      final name = sanitizedDownloadName(
        '${'a' * 300}.mp4',
        fallbackExtension: 'mp4',
      );

      expect(name.length, 180);
      expect(
        name.endsWith('.mp4'),
        isTrue,
        reason:
            'Truncating past the extension would turn a video into a file the '
            'gallery cannot classify',
      );
    });
  });

  group('formatDownloadSize()', () {
    test('Should use MB for large sizes and KB below one MB', () {
      expect(formatDownloadSize(2720000), '2.6 MB');
      expect(formatDownloadSize(2048), '2 KB');
      expect(formatDownloadSize(512), '512 B');
    });
  });

  testWidgets('Should return the edited name and the chosen quality', (
    tester,
  ) async {
    VideoDownloadChoice? choice;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [
          L10n.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        supportedLocales: const [Locale('en')],
        locale: const Locale('en'),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                choice = await showVideoDownloadSheet(
                  context,
                  defaultFileName: 'user-clip.mp4',
                  qualities: const [
                    TweetVideoQuality(
                      'https://video.x.com/720.mp4',
                      '720p',
                      bitrate: 2176000,
                      estimatedBytes: 2720000,
                    ),
                    TweetVideoQuality(
                      'https://video.x.com/360.mp4',
                      '360p',
                      bitrate: 632000,
                      estimatedBytes: 790000,
                    ),
                  ],
                );
              },
              child: const Text('go'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(
      find.text('user-clip.mp4'),
      findsOneWidget,
      reason: 'The sheet must start from the name the caller derived',
    );

    await tester.enterText(find.byType(TextField), 'renamed');
    await tester.tap(find.text('360p'));
    await tester.pump();
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();

    expect(
      choice?.fileName,
      'renamed.mp4',
      reason:
          'A name typed without an extension still has to be saved as a video',
    );
    expect(
      choice?.url,
      'https://video.x.com/360.mp4',
      reason: 'The chosen rendition is what the queue downloads',
    );
  });
}
