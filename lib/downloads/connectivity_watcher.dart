import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:pref/pref.dart';
import 'package:quax/constants.dart';
import 'package:quax/downloads/downloads_model.dart';
import 'package:quax/downloads/network_monitor.dart';
import 'package:quax/utils/downloads.dart';
import 'package:quax/utils/network_status.dart';

/// Brings failed downloads back to life on their own: while the queue holds
/// retryable failures, a light reachability probe runs every 15 seconds and,
/// once the network answers, the entries are queued again through the normal
/// one-at-a-time machinery (with a Range resume). Each attempt is auto-resumed at
/// most [_maxAutoResumes] times per app run, so a permanently broken server
/// falls back to the manual Retry instead of being hammered.
class ConnectivityWatcher with WidgetsBindingObserver {
  static final ConnectivityWatcher _instance = ConnectivityWatcher._();

  factory ConnectivityWatcher() => _instance;

  ConnectivityWatcher._();

  static const _probeInterval = Duration(seconds: 15);
  static const _maxAutoResumes = 3;

  final Map<String, int> _autoResumes = {};
  Timer? _timer;
  BasePrefService? _prefs;
  bool _probing = false;
  bool _observing = false;
  bool _foreground = true;
  bool _networkListenerAttached = false;
  bool _meteredListenerAttached = false;
  bool _wifiOnlyListenerAttached = false;

  @visibleForTesting
  static bool? debugForeground;
  @visibleForTesting
  static Future<bool> Function()? debugReachable;
  @visibleForTesting
  static void Function(DownloadQueueItem item, BasePrefService prefs)?
  debugResume;
  @visibleForTesting
  static void Function(BasePrefService prefs)? debugKick;

  bool get isForeground => debugForeground ?? _foreground;

  void _kick(BasePrefService prefs) =>
      (debugKick ?? kickDownloadsWorker)(prefs);

  void ensure(BasePrefService prefs) {
    _prefs = prefs;
    if (!_observing) {
      _observing = true;
      WidgetsBinding.instance.addObserver(this);
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    }
    if (!_networkListenerAttached) {
      // The native callback reports Wi-Fi/cellular switches right away; the
      // DNS probe below stays as the fallback for devices without it.
      _networkListenerAttached = true;
      NetworkMonitor().revision.addListener(_onNetworkChanged);
    }
    if (!_meteredListenerAttached) {
      // Wi-Fi-only downloads: pausing the running transfer and releasing the
      // held queue both hang off the metered flag.
      _meteredListenerAttached = true;
      NetworkMonitor().metered.addListener(_onMeteredChanged);
    }
    if (!_wifiOnlyListenerAttached) {
      _wifiOnlyListenerAttached = true;
      prefs.addKeyListener(optionDownloadWifiOnly, _onWifiOnlyChanged);
    }
    unawaited(_refreshMetered());
    final queue = DownloadsModel();
    final waitingOnData =
        (prefs.get<bool>(optionDownloadWifiOnly) ?? false) &&
        queue.state.any((item) => item.status == DownloadStatus.queued);
    if (queue.state.any(_isCandidate) || waitingOnData) scheduleCheck();
  }

  /// A process that starts on cellular never saw a network event, so the
  /// metered flag would be unknown until the first switch. Ask once.
  Future<void> _refreshMetered() async {
    final metered = await isMeteredConnection();
    if (metered == null) return;
    NetworkMonitor().handleMetered(metered: metered);
    _onMeteredChanged();
  }

  void _onMeteredChanged() {
    final prefs = _prefs;
    if (prefs == null) return;
    final wifiOnly = prefs.get<bool>(optionDownloadWifiOnly) ?? false;
    final metered = NetworkMonitor().metered.value;
    if (!wifiOnly || metered == null) return;
    if (metered) {
      _holdRunningForWifi();
    } else {
      _releaseWifiHold(prefs);
    }
  }

  /// Switching to mobile data mid-transfer pauses the running entry instead of
  /// spending the plan. The bytes stay for the Range resume.
  void _holdRunningForWifi() {
    final queue = DownloadsModel();
    for (final item in queue.state
        .where((item) => item.status == DownloadStatus.running)
        .toList()) {
      queue.pause(item.fileName, attemptId: item.attemptId, heldForWifi: true);
    }
  }

  void _releaseWifiHold(BasePrefService prefs) {
    final queue = DownloadsModel();
    if (queue.state.any((item) => item.heldForWifi)) {
      unawaited(queue.releaseWifiHold());
    }
    if (isForeground) _kick(prefs);
  }

  void _onWifiOnlyChanged() {
    final prefs = _prefs;
    if (prefs == null) return;
    if (!(prefs.get<bool>(optionDownloadWifiOnly) ?? false)) {
      // Turning the setting off must not strand what it held.
      _releaseWifiHold(prefs);
      return;
    }
    switch (NetworkMonitor().metered.value) {
      case true:
        _holdRunningForWifi();
      case false:
        if (isForeground) _kick(prefs);
      case null:
        unawaited(_refreshMetered());
    }
  }

  /// A fresh network is a fresh chance: retry counters from the previous
  /// network must not make the queue give up, and the probe must not wait for
  /// its next tick before resuming.
  void _onNetworkChanged() {
    if (NetworkMonitor().online.value != true) return;
    _autoResumes.clear();
    if (!isForeground || !DownloadsModel().state.any(_isCandidate)) return;
    scheduleCheck();
    unawaited(_probe());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) {
      unawaited(DownloadsModel().flush());
    }
    if (!_foreground) return;
    final prefs = _prefs;
    final queue = DownloadsModel();
    // A held queue can only be started from the foreground (Android 12+
    // refuses a foreground service started from the background).
    if (prefs != null &&
        queue.state.any((item) => item.status == DownloadStatus.queued)) {
      _kick(prefs);
    }
    if (queue.state.any(_isCandidate)) scheduleCheck();
  }

  /// Called whenever an entry leaves the running state: keeps the probe alive
  /// while candidates remain, and stops it when there are none.
  ///
  /// The probe waits for the first tick. It used to run immediately on every
  /// failure, which undid the worker's own backoff and turned one 503 into a
  /// dozen identical requests inside a minute.
  void scheduleCheck() {
    _timer ??= Timer.periodic(_probeInterval, (_) => _probe());
  }

  bool _isCandidate(DownloadQueueItem item) =>
      item.status == DownloadStatus.error &&
      isRetryableDownloadError(item.error) &&
      (_autoResumes[item.attemptId] ?? 0) < _maxAutoResumes;

  Future<void> _probe() async {
    // One probe at a time. scheduleCheck() is called on every non-running status
    // transition — several times per download — and each call used to spawn its
    // own unawaited probe. Overlapping probes are individually harmless (a
    // read-only DNS lookup), but each one walked the candidate list and called
    // resumeDownload for it, double-incrementing _autoResumes. With a budget of
    // three, a genuinely flaky network got about 1.5 real retries.
    if (_probing) return;
    _probing = true;
    try {
      final prefs = _prefs;
      if (prefs == null || !isForeground) return;

      final queue = DownloadsModel();
      // Forget counters for attempts that left the queue. A replacement row can
      // reuse the file name, but it must start with a fresh budget.
      final queuedAttemptIds = queue.state
          .map((item) => item.attemptId)
          .toSet();
      _autoResumes.removeWhere(
        (attemptId, _) => !queuedAttemptIds.contains(attemptId),
      );
      final candidates = queue.state.where(_isCandidate).toList();
      final wifiOnly = prefs.get<bool>(optionDownloadWifiOnly) ?? false;
      if (wifiOnly) {
        // Devices without the native callback only learn about a Wi-Fi
        // switch here; a changed flag releases the held queue through the
        // metered listener.
        final metered = await isMeteredConnection();
        if (metered != null) NetworkMonitor().handleMetered(metered: metered);
      }
      final holding = shouldHoldForMetered(
        wifiOnly: wifiOnly,
        metered: NetworkMonitor().metered.value,
      );
      final waitingForWifi =
          holding &&
          queue.state.any((item) => item.status == DownloadStatus.queued);
      if (candidates.isEmpty && !waitingForWifi) {
        _stop();
        return;
      }

      if (!await _reachable() || !isForeground) return;
      // Auto-retrying on mobile data would spend the plan the setting exists
      // to protect; the entries keep their partial bytes for Wi-Fi.
      if (holding) return;

      for (final item in candidates) {
        if (!isForeground || queue.itemForAttempt(item.attemptId) == null) {
          continue;
        }
        _autoResumes[item.attemptId] = (_autoResumes[item.attemptId] ?? 0) + 1;
        final resume =
            debugResume ??
            ((item, prefs) => resumeDownload(item, prefs: prefs));
        resume(item, prefs);
      }
    } finally {
      _probing = false;
    }
  }

  /// Shares the app's single reachability probe: a second lookup and timer here
  /// meant two DNS requests and two places to change the target.
  Future<bool> _reachable() async =>
      debugReachable?.call() ?? NetworkStatus().check(force: true);

  @visibleForTesting
  Future<void> debugProbeNow() => _probe();

  @visibleForTesting
  void resetForTests() {
    _stop();
    if (_observing) {
      WidgetsBinding.instance.removeObserver(this);
      _observing = false;
    }
    if (_networkListenerAttached) {
      NetworkMonitor().revision.removeListener(_onNetworkChanged);
      _networkListenerAttached = false;
    }
    if (_meteredListenerAttached) {
      NetworkMonitor().metered.removeListener(_onMeteredChanged);
      _meteredListenerAttached = false;
    }
    if (_wifiOnlyListenerAttached) {
      _prefs?.removeKeyListener(optionDownloadWifiOnly, _onWifiOnlyChanged);
      _wifiOnlyListenerAttached = false;
    }
    _autoResumes.clear();
    _prefs = null;
    _probing = false;
    _foreground = true;
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }
}
