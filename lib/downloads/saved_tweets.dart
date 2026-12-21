import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:quax/library/library_model.dart';
import 'package:quax/utils/atomic_file.dart';

/// The tweet a downloaded media file came from, captured when the reader asks
/// for the download. The queue keeps only bounded history; this outlives it.
class SavedTweetRef {
  const SavedTweetRef({
    required this.tweetId,
    required this.username,
    required this.savedAt,
  });

  final String tweetId;
  final String? username;
  final DateTime savedAt;

  Map<String, Object?> toJson() => {
    'tweetId': tweetId,
    'username': username,
    'savedAt': savedAt.toIso8601String(),
  };

  static SavedTweetRef? fromJson(dynamic raw) {
    if (raw is! Map<String, dynamic>) return null;
    final tweetId = raw['tweetId'];
    if (tweetId is! String || tweetId.isEmpty) return null;
    final username = raw['username'];
    final savedAt =
        DateTime.tryParse(raw['savedAt'] is String ? raw['savedAt'] as String : '');
    return SavedTweetRef(
      tweetId: tweetId,
      username: username is String && username.isNotEmpty ? username : null,
      savedAt: savedAt ?? DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

/// What a download call site knows about the tweet behind the media.
class SavedMediaContext {
  const SavedMediaContext({required this.tweetId, this.username});

  final String tweetId;
  final String? username;
}

/// URL→tweet ledger stored beside `.quax-media.json` in the library root. The
/// media ledger answers "where is this URL"; this one answers "whose post was
/// it". They stay separate because the media ledger is rewritten from a plain
/// URL→path map and would drop extra fields.
class SavedTweetIndex {
  SavedTweetIndex(this.root);

  final String root;

  static const fileName = '.quax-tweets.json';

  static final Map<String, Map<String, SavedTweetRef>> _cached = {};
  static final Map<String, Future<void>> _writes = {};

  Future<Map<String, SavedTweetRef>> load() async {
    if (root.isEmpty) return {};
    final cached = _cached[root];
    if (cached != null) return cached;

    final mapping = <String, SavedTweetRef>{};
    try {
      final file = File(p.join(root, fileName));
      if (await file.exists()) {
        final decoded = jsonDecode(await file.readAsString());
        final entries =
            decoded is Map<String, dynamic> ? decoded['entries'] : null;
        if (entries is Map) {
          for (final entry in entries.entries) {
            final key = entry.key;
            final value = SavedTweetRef.fromJson(entry.value);
            if (key is String && key.isNotEmpty && value != null) {
              mapping[key] = value;
            }
          }
        }
      }
    } catch (_) {
      // A missing or damaged ledger only costs the grouping; the media files
      // themselves stay untouched.
    }
    return _cached[root] = mapping;
  }

  Future<void> register(String url, SavedTweetRef ref) async {
    if (root.isEmpty || url.isEmpty) return;
    await _mutate((mapping) => mapping[url] = ref);
  }

  Future<void> removeUrls(Iterable<String> urls) async {
    if (root.isEmpty) return;
    final drop = urls.where((url) => url.isNotEmpty).toSet();
    if (drop.isEmpty) return;
    await _mutate((mapping) {
      for (final url in drop) {
        mapping.remove(url);
      }
    });
  }

  /// Serialises read-modify-write cycles per root: two downloads finishing at
  /// once must not drop each other's row.
  Future<void> _mutate(void Function(Map<String, SavedTweetRef>) change) async {
    final previous = _writes[root];
    final completer = Completer<void>();
    _writes[root] = completer.future;
    if (previous != null) await previous;
    try {
      final mapping = await load();
      change(mapping);
      await writeAtomically(
        File(p.join(root, fileName)),
        jsonEncode({
          'version': 1,
          'entries': {
            for (final entry in mapping.entries) entry.key: entry.value.toJson(),
          },
        }),
      );
    } catch (_) {
      // Losing the ledger write never loses the download.
    } finally {
      completer.complete();
      if (identical(_writes[root], completer.future)) _writes.remove(root);
    }
  }

  @visibleForTesting
  static void resetForTests() {
    _cached.clear();
    _writes.clear();
  }
}

class SavedMediaItem {
  const SavedMediaItem({required this.url, required this.entry});

  final String url;
  final LibraryEntry entry;
}

/// One card in the Downloads tab: the media saved from one tweet, or a single
/// file when the tweet behind it is unknown.
class SavedMediaGroup {
  SavedMediaGroup({this.tweetId, this.username});

  final String? tweetId;
  String? username;
  final List<SavedMediaItem> items = [];

  DateTime get newest => items.fold(
    DateTime.fromMillisecondsSinceEpoch(0),
    (latest, item) =>
        item.entry.modified.isAfter(latest) ? item.entry.modified : latest,
  );
}

/// Joins the media ledger (URL→file) with the tweet ledger (URL→tweet) and the
/// scanned entries. Rows whose file is gone are dropped: the reader may have
/// deleted them outside the app.
List<SavedMediaGroup> groupSavedMedia({
  required Map<String, String> mediaUrls,
  required Map<String, SavedTweetRef> refs,
  required List<LibraryEntry> entries,
}) {
  final byPath = <String, LibraryEntry>{
    for (final entry in entries) p.normalize(entry.file.path): entry,
  };
  final groups = <String, SavedMediaGroup>{};
  mediaUrls.forEach((url, path) {
    final entry = byPath[p.normalize(path)];
    if (entry == null) return;
    final ref = refs[url];
    final key = ref == null ? 'file:${entry.file.path}' : 'tweet:${ref.tweetId}';
    final group = groups.putIfAbsent(
      key,
      () => SavedMediaGroup(tweetId: ref?.tweetId, username: ref?.username),
    );
    group.username ??= ref?.username;
    group.items.add(SavedMediaItem(url: url, entry: entry));
  });

  final result = groups.values.toList();
  for (final group in result) {
    group.items.sort((a, b) => b.entry.modified.compareTo(a.entry.modified));
  }
  result.sort((a, b) => b.newest.compareTo(a.newest));
  return result;
}
