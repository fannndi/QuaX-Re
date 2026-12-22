import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quax/downloads/downloads_model.dart';
import 'package:quax/utils/downloads.dart';

void main() {
  final model = DownloadsModel();
  late Directory support;

  setUp(() {
    support = Directory.systemTemp.createTempSync('quax-wifi-only-');
    DownloadsModel.debugDirectoryOverride = support;
    model.resetForTests();
  });

  tearDown(() async {
    await model.saveNow();
    model.resetForTests();
    DownloadsModel.debugDirectoryOverride = null;
    support.deleteSync(recursive: true);
  });

  group('shouldHoldForMetered()', () {
    test('Should hold only when the setting is on and the network is metered', () {
      expect(
        shouldHoldForMetered(wifiOnly: true, metered: true),
        isTrue,
        reason: 'Wi-Fi only on cellular is exactly the queue hold',
      );
      expect(
        shouldHoldForMetered(wifiOnly: true, metered: false),
        isFalse,
        reason: 'Wi-Fi is not metered, so nothing should wait',
      );
      expect(
        shouldHoldForMetered(wifiOnly: false, metered: true),
        isFalse,
        reason: 'Without the setting the queue keeps spending data as before',
      );
      expect(
        shouldHoldForMetered(wifiOnly: true, metered: null),
        isFalse,
        reason: 'An unknown network must not deadlock the queue forever',
      );
    });
  });

  test('Should release every entry held for Wi-Fi', () async {
    model.register('a.mp4', 'https://example.com/a.mp4', true);
    model.register('b.mp4', 'https://example.com/b.mp4', true);
    await model.pause('a.mp4', heldForWifi: true);
    await model.pause('b.mp4', heldForWifi: true);

    await model.releaseWifiHold();

    expect(
      model.state.every(
        (item) => item.status == DownloadStatus.queued && !item.heldForWifi,
      ),
      isTrue,
      reason:
          'Held entries must rejoin the waiting line with no stale marker, or Wi-Fi '
          'would resume a pause the user made on purpose',
    );
  });

  test('Should clear the hold marker when the user pauses', () async {
    model.register('a.mp4', 'https://example.com/a.mp4', true);
    await model.pause('a.mp4', heldForWifi: true);

    await model.pause('a.mp4');

    expect(
      model.itemFor('a.mp4')?.heldForWifi,
      isFalse,
      reason:
          'A manual pause is not a network hold: it must not come back by itself',
    );
  });

  test('Should keep a held entry waiting across a restart', () async {
    model.register('a.mp4', 'https://example.com/a.mp4', true);
    await model.pause('a.mp4', heldForWifi: true);
    await model.saveNow();

    model.resetForTests();
    await model.load();

    expect(
      model.state.single.status,
      DownloadStatus.queued,
      reason:
          'A Wi-Fi hold is not an interrupted transfer: it should start on Wi-Fi '
          'without a manual Resume-all',
    );
    expect(
      model.state.single.heldForWifi,
      isTrue,
      reason: 'The hold has to survive the restart to be released by the watcher',
    );
  });
}
