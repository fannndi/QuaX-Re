part of 'client.dart';

/// Timeline bodies arrive as untrusted JSON: a reshaped response can serve a
/// non-map instruction or a non-list `entries`/`items`. Those read as an empty
/// page instead of letting one shape change throw the whole response away.
List<Map<String, dynamic>> _timelineInstructions(dynamic raw) => raw is List
    ? raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList()
    : const <Map<String, dynamic>>[];

List<dynamic> _timelineList(dynamic raw) =>
    raw is List ? raw : const <dynamic>[];

/// Null-safe field step for nested timeline JSON: a non-map reads as absent.
dynamic _field(dynamic node, String key) => node is Map ? node[key] : null;

/// Timeline entry id across the legacy camelCase shape and X's 2026-12
/// snake_case timeline shape.
String? _entryIdOf(dynamic entry) {
  final raw = _field(entry, 'entryId') ?? _field(entry, 'entry_id');
  return raw is String ? raw : null;
}

/// Instruction/timeline node type; X renamed `type` to `__typename`.
String? _nodeType(dynamic node) {
  final raw = _field(node, 'type') ?? _field(node, '__typename');
  return raw is String ? raw : null;
}

Map<String, dynamic>? _itemContentOf(dynamic node) {
  final content = _field(node, 'itemContent') ?? _field(node, 'item_content');
  return content is Map<String, dynamic> ? content : null;
}

Iterable<Map<String, dynamic>> _mapsOf(dynamic raw) => raw is List
    ? raw
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
    : const [];

TwitterError? _graphqlErrorIn(Map<String, dynamic> body) {
  final errors = body['errors'];
  if (errors is! List || errors.isEmpty) return null;
  final first = errors.first;
  final rawCode = first is Map ? first['code'] : null;
  final code = rawCode is num ? rawCode.toInt() : int.tryParse('$rawCode');
  final rawMessage = first is Map ? first['message'] : null;
  final message = rawMessage is String ? rawMessage : null;
  return TwitterError(
    code: code ?? 0,
    message: message ?? L10n.current.unknown_error,
    uri: '',
  );
}

void _validateGraphqlRoot(
  Map<String, dynamic> body, {
  required List<String> expectedRoot,
  required String uri,
}) {
  final error = _graphqlErrorIn(body);
  if (error != null) {
    throw TwitterError(code: error.code, message: error.message, uri: uri);
  }

  dynamic node = body;
  for (final segment in expectedRoot) {
    if (node is! Map<String, dynamic> ||
        node[segment] is! Map<String, dynamic>) {
      throw TwitterError(
        code: 0,
        message: L10n.current.unknown_error,
        uri: uri,
      );
    }
    node = node[segment];
  }
}

Map<String, dynamic> _decodeGraphqlBody(String body, {required String uri}) {
  final decoded = jsonDecode(body);
  if (decoded is! Map<String, dynamic>) {
    throw TwitterError(code: 0, message: L10n.current.unknown_error, uri: uri);
  }
  return decoded;
}

bool isNotPromoted(Map<String, dynamic> item) {
  final bool entryIdContainsPromoted =
      (_entryIdOf(item) ?? '').contains("promoted");
  final itemContent = _itemContentOf(item['item']);
  final bool hasPromotedMetadata =
      itemContent != null &&
      (itemContent.containsKey("promotedMetadata") ||
          itemContent.containsKey("promoted_metadata"));
  return !(entryIdContainsPromoted || hasPromotedMetadata);
}

/// Parses one tweet result, isolating failures: a single unparseable tweet is
/// logged and skipped instead of taking the whole page down with it.
TweetWithCard? _parseTweet(dynamic result) {
  if (result is! Map<String, dynamic>) {
    return null;
  }
  try {
    return TweetWithCard.fromGraphqlJson(result);
  } catch (e) {
    _QuackerTwitterClient.log.warning(
      'Skipping an unparseable tweet (${result['rest_id'] ?? '?'}): $e',
    );
    return null;
  }
}

/// Unwraps a timeline entry into the tweet result it carries, or null.
///
/// The visibility wrapper and the `tweet` fallback are both shapes X serves for
/// the same thing: the wrapped object is what holds the id, and one endpoint puts
/// it one level deeper than the other. Callers then only have to ask for the id.
///
/// [item] is the node holding `itemContent` — a timeline entry's `content`, or a
/// media-grid item's `item`.
Map<String, dynamic>? _tweetResultOf(Map<String, dynamic> item) {
  final result = _field(
    _field(_itemContentOf(item), 'tweet_results'),
    'result',
  );
  if (result is! Map<String, dynamic>) return null;

  if (result["__typename"] == "TweetWithVisibilityResults" &&
      result["tweet"] is Map<String, dynamic>) {
    return result["tweet"] as Map<String, dynamic>;
  }
  return result;
}

/// The id of a tweet result: the usual field, or the one the wrapped shape uses.
String? _tweetIdOf(Map<String, dynamic> result) {
  final id = result["rest_id"] ?? result["tweet"]?["rest_id"];
  return id is String ? id : null;
}

String? getCursor(
  List<dynamic> addEntries,
  List<dynamic> repEntries,
  String legacyType,
  String type,
) {
  // Every field below can be missing: X reorders, drops and renames entries
  // between deploys. One throw here would cost the whole page's pagination
  // rather than a single cursor, so each link in the chain is optional.
  String? entryId(dynamic entry) => _entryIdOf(entry);

  dynamic findEntry(
    Iterable<dynamic> entries,
    bool Function(dynamic entry) matches,
  ) {
    for (final entry in entries) {
      if (matches(entry)) return entry;
    }
    return null;
  }

  final dynamic cursorEntry;
  if (addEntries.any((e) => entryId(e)?.startsWith('cursor') ?? false)) {
    cursorEntry = findEntry(
      addEntries,
      (e) => entryId(e)?.contains(legacyType) ?? false,
    );
  } else {
    cursorEntry = findEntry(
      addEntries.where((e) => entryId(e)?.startsWith('sq-C') ?? false),
      (e) =>
          ((e['content']?['operation']?['cursor']?['cursorType'] ??
                      e['content']?['cursor_type'])
                  as String?)
              ?.toLowerCase() ==
          type.toLowerCase(),
    );
  }

  dynamic raw;
  if (cursorEntry is Map) {
    final content = cursorEntry['content'];
    if (content is! Map) {
      raw = null;
    } else if (content.containsKey('value')) {
      raw = content['value'];
    } else if (content.containsKey('operation')) {
      raw = content['operation']?['cursor']?['value'];
    } else {
      raw = content['itemContent']?['value'];
    }
  } else {
    // Look for a "replaceEntry" with the cursor.
    final replace = findEntry(
      repEntries,
      (e) =>
          e is Map &&
          (e['replaceEntry'] is Map
              ? ((e['replaceEntry']['entryIdToReplace'] as String?)
                        ?.toLowerCase()
                        .contains(type.toLowerCase()) ??
                    false)
              : ((e['entry']?['content']?['cursorType'] as String?)
                        ?.toLowerCase()
                        .contains(type.toLowerCase()) ??
                    false)),
    );

    raw = null;
    if (replace is Map) {
      if (replace['replaceEntry'] is Map) {
        raw =
            replace['replaceEntry']?['entry']?['content']?['operation']?['cursor']?['value'];
      } else {
        raw = replace['entry']?['content']?['value'];
      }
    }
  }

  return raw is String ? raw : null;
}
