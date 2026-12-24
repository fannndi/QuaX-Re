part of 'client.dart';

/// Reads a UserByScreenName or UserByRestId body. Separate from the request so
/// a recorded response can be replayed through the very same code.
Profile parseProfile(Map<String, dynamic> content, String uri) {
  final error = _graphqlErrorIn(content);
  if (error != null) {
    throw TwitterError(code: error.code, message: error.message, uri: uri);
  }

  final data = content['data'];
  if (data != null && data is! Map<String, dynamic>) {
    throw TwitterError(code: 0, message: L10n.current.unknown_error, uri: uri);
  }
  final user = data is Map<String, dynamic> ? data['user'] : null;
  if (user != null && user is! Map<String, dynamic>) {
    throw TwitterError(code: 0, message: L10n.current.unknown_error, uri: uri);
  }

  final result = user is Map<String, dynamic> ? user['result'] : null;
  if (result == null) {
    throw TwitterError(
      uri: uri,
      code: 50,
      message: L10n.current.user_not_found,
    );
  }
  if (result is! Map<String, dynamic>) {
    throw TwitterError(code: 0, message: L10n.current.unknown_error, uri: uri);
  }

  var resultType = result['__typename'];
  if (resultType != null) {
    switch (resultType) {
      case 'UserUnavailable':
        var code = result['reason'];
        if (code == 'Suspended') {
          throw TwitterError(code: 63, message: result['reason'], uri: uri);
        } else {
          throw TwitterError(code: -1, message: result['reason'], uri: uri);
        }
      case 'User':
        // This means everything's fine
        break;
      default:
        break;
    }
  }

  final parsedUser = UserWithExtra.fromNonLegacyJson(result);

  return Profile(parsedUser, UserWithExtra.pinnedTweetIdsOf(result));
}

// GraphQL "Following"

/// Reads a Following or Followers body; both share the timeline shape.
PaginatedUsers parseFollows(Map<String, dynamic> body) {
  final users = PaginatedUsers()..users = [];
  dynamic instructions =
      body["data"]?["user"]?["result"]?["timeline"]?["timeline"]?["instructions"];
  final instructionList = instructions is List ? instructions : const [];
  final addEntries = instructionList
      .where((e) => e is Map && _nodeType(e) == 'TimelineAddEntries')
      .expand((e) => e is Map && e['entries'] is List ? e['entries'] as List : const [])
      .toList();
  final replaceEntries = instructionList
      .where((e) => e is Map && _nodeType(e) == 'TimelineReplaceEntry')
      .toList();

  users.nextCursorStr = getCursor(
    addEntries,
    replaceEntries,
    'cursor-bottom',
    'Bottom',
  );
  users.previousCursorStr = getCursor(
    addEntries,
    replaceEntries,
    'cursor-top',
    'Top',
  );

  for (final entry in addEntries) {
    if (entry is! Map<String, dynamic>) continue;
    final userResult = _field(
      _field(_itemContentOf(entry["content"]), "user_results"),
      "result",
    );
    if (userResult is! Map<String, dynamic>) continue;
    // The same parser the profile and search paths use. One malformed user must
    // not take the whole page down with it, exactly like _parseTweet below.
    try {
      users.users!.add(UserWithExtra.fromNonLegacyJson(userResult));
    } catch (e) {
      _QuackerTwitterClient.log.warning('Skipping an unparseable user: $e');
    }
  }
  return users;
}
