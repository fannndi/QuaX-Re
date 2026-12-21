import 'package:flutter_test/flutter_test.dart';
import 'package:quax/downloads/network_monitor.dart';

void main() {
  final monitor = NetworkMonitor();

  setUp(monitor.resetForTests);
  tearDown(monitor.resetForTests);

  test('Should treat a network with no event yet as online', () {
    expect(
      monitor.isOnline,
      isTrue,
      reason:
          'Devices without the native callback (or before its first event) must '
          'not hold every download as if they were offline',
    );
  });

  test('Should follow the native events', () {
    monitor.handleLost(online: false, metered: true);

    expect(
      monitor.online.value,
      isFalse,
      reason: 'The transfer loop aborts its socket on this value',
    );
    expect(monitor.metered.value, isTrue);

    monitor.handleAvailable();

    expect(monitor.online.value, isTrue);
    expect(
      monitor.metered.value,
      isTrue,
      reason: 'An event without a metered flag must keep the last known value',
    );
  });

  test('Should count networks coming and going, not capability updates', () {
    expect(monitor.revision.value, 0);

    monitor.handleAvailable();
    monitor.handleLost(online: true);
    expect(
      monitor.revision.value,
      2,
      reason:
          'The download watcher treats a network switch as a fresh retry budget',
    );

    monitor.handleMetered(metered: false);
    expect(
      monitor.revision.value,
      2,
      reason:
          'Signal-strength or metered updates arrive constantly; resetting the '
          'budget on them would remove the cap entirely',
    );
  });

  test('Should resolve a wait as soon as the network returns', () async {
    monitor.handleLost(online: false);
    final waiting = monitor.waitUntilOnline();

    monitor.handleAvailable();

    expect(
      await waiting,
      isTrue,
      reason: 'A retry must not sit out the backoff on a network that is already back',
    );
  });

  test('Should stop waiting when the transfer is cancelled', () async {
    monitor.handleLost(online: false);
    var cancelled = false;
    final waiting = monitor.waitUntilOnline(
      isCancelled: () => cancelled,
      timeout: const Duration(seconds: 30),
    );

    cancelled = true;

    expect(
      await waiting,
      isFalse,
      reason:
          'A pause or cancel that arrives while offline has to end the wait; '
          'otherwise the worker holds the queue until the timeout',
    );
  });
}
