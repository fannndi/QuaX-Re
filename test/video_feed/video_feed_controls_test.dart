import 'package:flutter_test/flutter_test.dart';
import 'package:quax/video_feed/video_feed_controls.dart';

void main() {
  group('reelTimeLabels()', () {
    test('Should stay hidden until the duration is known', () {
      expect(
        reelTimeLabels(Duration.zero, Duration.zero),
        isNull,
        reason: 'A live or still-loading clip has no total, so a 0:00 row '
            'would be a lie that never updates',
      );
    });

    test('Should show elapsed and remaining like YouTube', () {
      final labels = reelTimeLabels(
        const Duration(seconds: 12),
        const Duration(minutes: 1, seconds: 5),
      );

      expect(labels?.elapsed, '0:12',
          reason: 'The left label is the current position');
      expect(labels?.remaining, '-0:53',
          reason: 'The right label counts down, so the reader sees what is left');
    });

    test('Should clamp a position that overruns the duration', () {
      final labels = reelTimeLabels(
        const Duration(seconds: 90),
        const Duration(seconds: 65),
      );

      expect(labels?.elapsed, '1:05',
          reason: 'A late progress event must not show more than the clip');
      expect(labels?.remaining, '-0:00',
          reason: 'The remaining label never goes negative');
    });
  });
}
