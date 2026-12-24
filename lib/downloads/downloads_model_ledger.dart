part of 'downloads_model.dart';

bool _loaded = false;
Future<void>? _writeInFlight;
Future<void>? _worker;
bool _serviceUnavailable = false;
bool _dirty = false;
int _lastSaveAt = 0;

/// Finished rows kept in the ledger; older ones are pruned on the next
/// enqueue so the history cannot grow forever.
const _maxFinishedHistory = 50;

/// Each running download leaves its abort hook here; the queue screen is able
/// to pull it without owning the HTTP machinery.
final Map<String, void Function()> _cancelHooks = {};
final Set<String> _cancelled = {};
final Set<String> _paused = {};
final Map<String, String> _cancelledNames = {};

/// Hooks fired when a download lands at its destination: the Downloaded tab
/// re-scans the library folder through these.
final Map<String, void Function()> _doneListeners = {};

Future<File> _ledgerFile() async {
  final dir = DownloadsModel.debugDirectoryOverride ??
      await getApplicationSupportDirectory();
  return File(p.join(dir.path, 'downloads.json'));
}

/// Progress updates arrive several times a second; status changes are
/// forced. The throttle only applies to progress, never to serialization.
/// [state] is the current queue serialized on each write.
Future<void> saveLedger(List<DownloadQueueItem> state,
    {bool force = false}) async {
  final now = DateTime.now().millisecondsSinceEpoch;
  if (!force && now - _lastSaveAt < 1500) return;
  _lastSaveAt = now;

  if (_writeInFlight != null) {
    _dirty = true;
    return;
  }

  _writeInFlight = _writeLoop(state);
  try {
    await _writeInFlight;
    while (_dirty) {
      _dirty = false;
      await _writeLoop(state);
    }
  } finally {
    _writeInFlight = null;
  }
}

Future<void> _writeLoop(List<DownloadQueueItem> state) async {
  do {
    _dirty = false;
    try {
      final file = await _ledgerFile();
      await writeAtomically(
        file,
        jsonEncode(state.map((e) => e.toJson()).toList()),
      );
    } catch (e) {
      debugPrint('DownloadsModel save failed: $e');
    }
  } while (_dirty);
}

/// Test seam: drops the in-memory transient maps (the on-disk ledger is
/// untouched).
@visibleForTesting
void clearTransientMaps() {
  _cancelHooks.clear();
  _cancelled.clear();
  _paused.clear();
  _cancelledNames.clear();
  _doneListeners.clear();
  _writeInFlight = null;
  _serviceUnavailable = false;
  _dirty = false;
  _lastSaveAt = 0;
  _loaded = false;
}
