import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quax/constants.dart';

/// Android's view of the default network, fed by the ConnectivityManager
/// callback the native side registers through [quaxMethodChannel].
///
/// The download queue uses it for two things a socket timeout cannot do well:
/// aborting a transfer the moment its network disappears (instead of waiting
/// for the idle timeout), and waiting for the next network before spending a
/// retry attempt. Values are null until the first native event, which is
/// treated as "assume online" so a device without the callback keeps working.
class NetworkMonitor {
  static final NetworkMonitor _instance = NetworkMonitor._();

  factory NetworkMonitor() => _instance;

  NetworkMonitor._();

  /// True/false from the last native event; null before the first one.
  final ValueNotifier<bool?> online = ValueNotifier<bool?>(null);

  /// Whether the current network is metered; null when unknown.
  final ValueNotifier<bool?> metered = ValueNotifier<bool?>(null);

  /// Bumped whenever networks come or go (not on a capability update). The
  /// download watcher uses it to treat a network switch as a fresh chance
  /// without resetting its retry budget on every signal-strength change.
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  bool _watching = false;

  /// Registers the native callback once per process. Safe to call on every
  /// download: a second call is a no-op.
  Future<void> ensure() async {
    if (_watching) return;
    _watching = true;
    try {
      await quaxMethodChannel.invokeMethod('watchNetwork');
    } catch (_) {
      // No callback is not fatal: timeouts still drive the retry loop.
      _watching = false;
    }
  }

  /// A network (possibly a different one) became the default.
  void handleAvailable({bool? metered}) {
    online.value = true;
    handleMetered(metered: metered);
    revision.value++;
  }

  /// A network went away. [online] says whether another one still carries
  /// traffic, which is what a Wi-Fi to cellular handover looks like.
  void handleLost({required bool online, bool? metered}) {
    this.online.value = online;
    handleMetered(metered: metered);
    revision.value++;
  }

  /// The default network's capabilities changed; connectivity did not.
  void handleMetered({bool? metered}) {
    if (metered != null) this.metered.value = metered;
  }

  /// True unless the last event said there is no network.
  bool get isOnline => online.value != false;

  /// Completes when the network is back: true immediately when it was never
  /// reported down, false when [isCancelled] turned true while waiting or
  /// [timeout] elapsed first.
  Future<bool> waitUntilOnline({
    Duration timeout = const Duration(minutes: 5),
    bool Function()? isCancelled,
  }) {
    if (isOnline) return Future.value(true);

    final completer = Completer<bool>();
    Timer? deadline;
    Timer? poll;

    late void Function() listener;

    void finish(bool value) {
      if (completer.isCompleted) return;
      deadline?.cancel();
      poll?.cancel();
      online.removeListener(listener);
      completer.complete(value);
    }

    listener = () {
      if (online.value == true) finish(true);
    };

    online.addListener(listener);
    deadline = Timer(timeout, () => finish(false));
    if (isCancelled != null) {
      poll = Timer.periodic(const Duration(milliseconds: 250), (_) {
        if (isCancelled()) finish(false);
      });
    }
    return completer.future;
  }

  @visibleForTesting
  void resetForTests() {
    online.value = null;
    metered.value = null;
    revision.value = 0;
    _watching = false;
  }
}
