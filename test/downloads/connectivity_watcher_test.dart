import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pref/pref.dart';
import 'package:quax/constants.dart';
import 'package:quax/downloads/connectivity_watcher.dart';
import 'package:quax/downloads/downloads_model.dart';
import 'package:quax/downloads/network_monitor.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final queue = DownloadsModel();
  final watcher = ConnectivityWatcher();
  late Directory support;

  setUp(() {
    support = Directory.systemTemp.createTempSync('quax-connectivity-');
    DownloadsModel.debugDirectoryOverride = support;
    queue.resetForTests();
    watcher.resetForTests();
    ConnectivityWatcher.debugForeground = true;
    ConnectivityWatcher.debugReachable = () async => true;
  });

  tearDown(() async {
    watcher.resetForTests();
    NetworkMonitor().resetForTests();
    await queue.flush();
    queue.resetForTests();
    DownloadsModel.debugDirectoryOverride = null;
    support.deleteSync(recursive: true);
    ConnectivityWatcher.debugForeground = null;
    ConnectivityWatcher.debugReachable = null;
    ConnectivityWatcher.debugResume = null;
    ConnectivityWatcher.debugKick = null;
  });

  test('Should not auto-resume while the app is backgrounded', () async {
    final prefs = PrefServiceCache();
    queue.register('clip.mp4', 'https://x/clip.mp4', true);
    queue.startRunning('clip.mp4');
    queue.fail('clip.mp4', error: 'timeout');
    final resumed = <String>[];
    ConnectivityWatcher.debugResume = (item, prefs) =>
        resumed.add(item.fileName);
    ConnectivityWatcher.debugForeground = false;
    watcher.ensure(prefs);

    await watcher.debugProbeNow();

    expect(
      resumed,
      isEmpty,
      reason: 'A cached process must not start a new foreground-service transfer in the background',
    );
    expect(queue.itemFor('clip.mp4')?.status, DownloadStatus.error);
  });

  test('Should give a replacement attempt a fresh auto-resume budget', () async {
    final prefs = PrefServiceCache();
    queue.register('clip.mp4', 'https://x/old.mp4', true);
    queue.startRunning('clip.mp4');
    queue.fail('clip.mp4', error: 'timeout');
    final first = queue.itemFor('clip.mp4')!;
    final resumed = <String>[];
    ConnectivityWatcher.debugResume = (item, prefs) =>
        resumed.add(item.attemptId);
    watcher.ensure(prefs);

    for (var i = 0; i < 3; i++) {
      await watcher.debugProbeNow();
    }
    await watcher.debugProbeNow();
    expect(
      resumed,
      [first.attemptId, first.attemptId, first.attemptId],
      reason:
          'One exhausted attempt must stop consuming the per-run retry budget',
    );

    queue.register('clip.mp4', 'https://x/new.mp4', true);
    queue.startRunning('clip.mp4');
    queue.fail('clip.mp4', error: 'timeout');
    final replacement = queue.itemFor('clip.mp4')!;
    await watcher.debugProbeNow();

    expect(
      resumed.last,
      replacement.attemptId,
      reason: 'Re-downloading the same name must not inherit the replaced attempt counter',
    );
  });

  test(
    'Should give the queue a fresh budget when the network changes',
    () async {
      final prefs = PrefServiceCache();
      queue.register('clip.mp4', 'https://x/clip.mp4', true);
      queue.startRunning('clip.mp4');
      queue.fail('clip.mp4', error: 'timeout');
      final resumed = <String>[];
      ConnectivityWatcher.debugResume = (item, prefs) =>
          resumed.add(item.fileName);
      watcher.ensure(prefs);

      for (var i = 0; i < 4; i++) {
        await watcher.debugProbeNow();
      }
      expect(
        resumed,
        hasLength(3),
        reason:
            'The per-run budget stops a broken server from being hammered on one network',
      );

      NetworkMonitor().handleLost(online: false);
      NetworkMonitor().handleAvailable();
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(
        resumed,
        hasLength(4),
        reason:
            'Switching Wi-Fi to cellular is a new chance: the exhausted counters '
            'must not keep the queue dead until the user retries by hand',
      );
    },
  );

  test(
    'Should auto-resume a retryable failure after the app returns foreground',
    () async {
      final prefs = PrefServiceCache();
      queue.register('clip.mp4', 'https://x/clip.mp4', true);
      queue.startRunning('clip.mp4');
      queue.fail('clip.mp4', error: 'timeout');
      final resumed = <String>[];
      ConnectivityWatcher.debugResume = (item, prefs) =>
          resumed.add(item.fileName);
      watcher.ensure(prefs);

      await watcher.debugProbeNow();

      expect(resumed, [
        'clip.mp4',
      ], reason: 'Foreground recovery still uses the normal queue path');
    },
  );

  test(
    'Should hold a running transfer on mobile data and release it on Wi-Fi',
    () async {
      final prefs = PrefServiceCache(cache: {optionDownloadWifiOnly: true});
      queue.register('clip.mp4', 'https://x/clip.mp4', true);
      queue.startRunning('clip.mp4');
      final kicks = <String>[];
      ConnectivityWatcher.debugKick = (_) => kicks.add('kick');
      NetworkMonitor().handleAvailable(metered: false);
      watcher.ensure(prefs);

      NetworkMonitor().handleAvailable(metered: true);

      final held = queue.itemFor('clip.mp4')!;
      expect(
        held.status,
        DownloadStatus.paused,
        reason:
            'A running transfer must stop the moment the phone switches to mobile data',
      );
      expect(
        held.heldForWifi,
        isTrue,
        reason: 'The hold marker is what brings the entry back by itself on Wi-Fi',
      );
      expect(
        kicks,
        isEmpty,
        reason: 'Nothing may start while the network is still metered',
      );

      NetworkMonitor().handleAvailable(metered: false);

      expect(
        queue.itemFor('clip.mp4')?.status,
        DownloadStatus.queued,
        reason: 'Back on Wi-Fi the entry rejoins the waiting line',
      );
      expect(
        queue.itemFor('clip.mp4')?.heldForWifi,
        isFalse,
        reason: 'A stale marker would requeue a pause the user made later',
      );
      expect(
        kicks,
        isNotEmpty,
        reason: 'Releasing without kicking would leave the queue asleep on Wi-Fi',
      );
    },
  );

  test('Should not auto-resume a retryable failure on mobile data', () async {
    final prefs = PrefServiceCache(cache: {optionDownloadWifiOnly: true});
    queue.register('clip.mp4', 'https://x/clip.mp4', true);
    queue.startRunning('clip.mp4');
    queue.fail('clip.mp4', error: 'timeout');
    final resumed = <String>[];
    ConnectivityWatcher.debugResume = (item, prefs) =>
        resumed.add(item.fileName);
    NetworkMonitor().handleAvailable(metered: true);
    watcher.ensure(prefs);

    await watcher.debugProbeNow();

    expect(
      resumed,
      isEmpty,
      reason: 'Retrying on cellular spends the data plan the setting protects',
    );
    expect(queue.itemFor('clip.mp4')?.status, DownloadStatus.error);
  });

  test('Should release a held queue when the setting is turned off', () async {
    final prefs = PrefServiceCache(cache: {optionDownloadWifiOnly: true});
    queue.register('clip.mp4', 'https://x/clip.mp4', true);
    await queue.pause('clip.mp4', heldForWifi: true);
    NetworkMonitor().handleAvailable(metered: true);
    final kicks = <String>[];
    ConnectivityWatcher.debugKick = (_) => kicks.add('kick');
    watcher.ensure(prefs);

    await prefs.set(optionDownloadWifiOnly, false);

    expect(
      queue.itemFor('clip.mp4')?.heldForWifi,
      isFalse,
      reason: 'Turning the setting off must not strand what it held',
    );
    expect(
      kicks,
      isNotEmpty,
      reason: 'The released entry has to be started, not just unmarked',
    );
  });
}
