part of 'client.dart';

/// Reads a TweetDetail body: the focal tweet and the conversation under it.
TweetStatus parseTweetDetail(Map<String, dynamic> result) {
  var instructions = _timelineInstructions(
    _field(
      _field(result['data'], 'threaded_conversation_with_injections_v2'),
      'instructions',
    ),
  );
  if (instructions.isEmpty) {
    return TweetStatus(chains: [], cursorBottom: null, cursorTop: null);
  }

  var addEntriesInstructions = instructions.firstWhereOrNull(
    (e) => _nodeType(e) == 'TimelineAddEntries',
  );
  if (addEntriesInstructions == null) {
    return TweetStatus(chains: [], cursorBottom: null, cursorTop: null);
  }

  var addEntries = _timelineList(addEntriesInstructions['entries']);
  var repEntries = instructions
      .where((e) => _nodeType(e) == 'TimelineReplaceEntry')
      .toList();

  // TODO: Could this use createUnconversationedChains at some point?
  var chains = createTweetChains(addEntries);

  String? cursorBottom = getCursor(
    addEntries,
    repEntries,
    'cursor-bottom',
    'Bottom',
  );
  String? cursorTop = getCursor(addEntries, repEntries, 'cursor-top', 'Top');

  return TweetStatus(
    chains: chains,
    cursorBottom: cursorBottom,
    cursorTop: cursorTop,
  );
}

/// Reads a SearchTimeline body. The Media tab answers with a grid of modules
/// rather than a list of entries, hence the branch.
TweetStatus parseSearchTimeline(
  Map<String, dynamic> result, {
  String product = "Latest",
}) {
  var timeline = result['data']?['search_by_raw_query']?['search_timeline'];
  if (timeline == null) {
    return TweetStatus(chains: [], cursorBottom: null, cursorTop: null);
  }

  if (product == "Media") {
    return _createChainsFromGridModule(timeline);
  }

  return createUnconversationedChainsGraphql(
    timeline,
    'tweet',
    const [],
    true,
    preserveServerOrder: true,
  );
}

TweetStatus _createChainsFromGridModule(Map<String, dynamic> timeline) {
  var instructions = _timelineInstructions(
    _field(timeline['timeline'], 'instructions'),
  );
  var addEntries = _timelineList(
    instructions.firstWhereOrNull(
          (e) => _nodeType(e) == 'TimelineAddEntries',
        )?['entries'],
  );
  var addModItems = _timelineList(
    instructions.firstWhereOrNull(
          (e) => _nodeType(e) == 'TimelineAddToModule',
        )?['moduleItems'],
  );
  var repEntries = instructions
      .where((e) => _nodeType(e) == 'TimelineReplaceEntry')
      .toList();

  String? cursorBottom = getCursor(
    addEntries,
    repEntries,
    'cursor-bottom',
    'Bottom',
  );
  String? cursorTop = getCursor(addEntries, repEntries, 'cursor-top', 'Top');

  var moduleItems = [
    ...addEntries.whereType<Map>().where((e) {
      final content = e['content'];
      return _field(content, 'entryType') == 'TimelineTimelineModule' ||
          _nodeType(content) == 'TimelineTimelineModule';
    }).expand((e) => _timelineList(_field(e['content'], 'items'))),
    ...addModItems,
  ];

  List<TweetChain> chains = [];
  for (final item in moduleItems.whereType<Map>()) {
    final node = _mapOf(item['item']) ?? _mapOf(item);
    if (node == null) continue;
    final result =
        _mapOf(_field(_field(item, 'itemContent'), 'tweet_results')?['result']) ??
        _mapOf(_field(_field(node, 'content'), 'tweetResult')?['result']) ??
        _mapOf(_field(_field(node, 'content'), 'tweet_results')?['result']) ??
        _mapOf(_field(_field(_itemContentOf(node), 'tweet_results'), 'result'));
    if (result == null) continue;
    final unwrapped = _mapOf(result['tweet']) ?? result;
    final restId = _tweetIdOf(unwrapped);
    if (restId == null) continue;
    final tweet = _parseTweet(unwrapped);
    if (tweet == null) continue;
    chains.add(TweetChain(id: restId, tweets: [tweet], isPinned: false));
  }

  return TweetStatus(
    chains: chains,
    cursorBottom: cursorBottom,
    cursorTop: cursorTop,
  );
}

TweetStatus createUnconversationedChainsGraphql(
  Map<String, dynamic> result,
  String tweetIndicator,
  List<String> pinnedTweets,
  bool mapToThreads, {
  bool preserveServerOrder = false,
}) {
  // A timeline body X has reshaped arrives without the wrapper or the entries
  // this reads; an empty page is what it means, not a reason to throw.
  var instructions = _timelineInstructions(
    _field(result['timeline'], 'instructions'),
  );
  if (instructions.isEmpty ||
      !instructions.any((e) => _nodeType(e) == 'TimelineAddEntries')) {
    return TweetStatus(chains: [], cursorBottom: null, cursorTop: null);
  }

  var addEntries = _timelineList(
    instructions.firstWhere(
      (e) => _nodeType(e) == 'TimelineAddEntries',
    )['entries'],
  );
  var repEntries = instructions
      .where((e) => _nodeType(e) == 'TimelineReplaceEntry')
      .toList();

  String? cursorBottom = getCursor(
    addEntries,
    repEntries,
    'cursor-bottom',
    'Bottom',
  );
  String? cursorTop = getCursor(addEntries, repEntries, 'cursor-top', 'Top');

  var tweets = _createTweetsGraphql(tweetIndicator, addEntries);

  // First, get all the IDs of the tweets we need to display.
  String? entryRestId(dynamic e) {
    final result = _tweetResultOf(_mapOf(e['content']) ?? const {});
    return result == null ? null : _tweetIdOf(result);
  }

  // Membership only: the order comes from the conversation map below. The old
  // sort read `sortIndex` as an int, but X sends it as a string, so every
  // comparison was 0 and the sorted list was discarded anyway.
  final tweetEntries = addEntries
      .where(
        (e) =>
            _entryIdOf(e)?.contains(tweetIndicator) == true &&
            entryRestId(e) != null,
      )
      .map(entryRestId)
      .whereType<String>()
      .toSet();

  Map<String, List<TweetWithCard>> conversations = tweets.values
      .where((e) => tweetEntries.contains(e.idStr))
      .groupBy((e) {
        // TODO: I don't think a flag is the right way to handle this
        if (mapToThreads) {
          // Then group the tweets-to-display by their conversation ID
          return e.conversationIdStr;
        }

        return e.idStr;
      })
      .cast<String, List<TweetWithCard>>();

  List<TweetChain> chains = [];

  // Search and Bookmarks are explicitly ordered by X. Other timelines retain
  // their historical newest-first grouping.
  final orderedConversations = preserveServerOrder
      ? conversations.entries
      : conversations.entries.sorted((a, b) => b.key.compareTo(a.key));
  for (var conversation in orderedConversations) {
    final chainTweets =
        (preserveServerOrder
                ? conversation.value
                : conversation.value.sorted(
                    (a, b) => a.idStr!.compareTo(b.idStr!),
                  ))
            .toList();

    chains.add(
      TweetChain(id: conversation.key, tweets: chainTweets, isPinned: false),
    );
  }

  // If we want to show pinned tweets, add them before the chains that we already have
  if (pinnedTweets.isNotEmpty) {
    for (var id in pinnedTweets) {
      // It's possible for the pinned tweet to either not exist, or not be returned, so handle that
      if (tweets.containsKey(id)) {
        chains.insert(
          0,
          TweetChain(id: id, tweets: [tweets[id]!], isPinned: true),
        );
      }
    }
  }

  return TweetStatus(
    chains: chains,
    cursorBottom: cursorBottom,
    cursorTop: cursorTop,
  );
}

TweetStatus createUnconversationedChains(
  Map<String, dynamic> result,
  String tweetIndicator,
  List<String> pinnedTweets,
  bool showPinnedTweet,
) {
  final timeline =
      result["data"]?["user"]?["result"]?["timeline_v2"] ??
      result["data"]?["user"]?["result"]?["timeline"];
  var instructions = _timelineInstructions(
    _field(_field(timeline, 'timeline'), 'instructions'),
  );
  var addEntriesInstructions = instructions.firstWhereOrNull(
    (e) => _nodeType(e) == 'TimelineAddEntries',
  );
  var addModEntriesInstructions = instructions.firstWhereOrNull(
    (e) => _nodeType(e) == 'TimelineAddToModule',
  );
  List addModEntries = _timelineList(
    addModEntriesInstructions?['moduleItems'],
  );

  if (addEntriesInstructions == null && addModEntries.isEmpty) {
    return TweetStatus(chains: [], cursorBottom: null, cursorTop: null);
  }

  var addPinnedTweetsInstructions = instructions.firstWhereOrNull(
    (e) => _nodeType(e) == 'TimelinePinEntry',
  );
  var addEntries = _timelineList(addEntriesInstructions?['entries']);
  var repEntries = instructions
      .where((e) => _nodeType(e) == 'TimelineReplaceEntry')
      .toList();
  List addPinnedEntries = List<dynamic>.empty(growable: true);
  if (addPinnedTweetsInstructions != null) {
    addPinnedEntries.add(addPinnedTweetsInstructions['entry']);
  }

  String? cursorBottom = getCursor(
    addEntries,
    repEntries,
    'cursor-bottom',
    'Bottom',
  );
  String? cursorTop = getCursor(addEntries, repEntries, 'cursor-top', 'Top');

  var chains = createTweets(addEntries);
  // var debugTweets = json.encode(chains);
  //var debugTweets2 = json.encode(addEntries);
  var pinnedChains = createTweets(addPinnedEntries, true);

  for (final addModEntry in addModEntries.whereType<Map>()) {
    final rawEntryId = addModEntry['entryId'] ?? addModEntry['entry_id'];
    final entryId = rawEntryId is String ? rawEntryId : '';
    if (entryId.startsWith('profile-grid-')) {
      final node = addModEntry['item'];
      final tweetResult =
          _field(_field(_field(node, 'content'), 'tweetResult'), 'result') ??
          _field(_field(_field(node, 'itemContent'), 'tweet_results'), 'result') ??
          _field(_field(_field(node, 'content'), 'tweet_results'), 'result');
      // fromGraphqlJson handles the TweetWithVisibilityResults wrapper itself
      final rawId = tweetResult is Map
          ? (tweetResult['rest_id'] ?? _field(tweetResult['tweet'], 'rest_id'))
          : null;
      final id = rawId is String ? rawId : null;
      final tweet = _parseTweet(tweetResult);
      if (id != null && tweet != null) {
        chains.add(TweetChain(id: id, tweets: [tweet], isPinned: false));
      }
    }
  }

  //If we want to show pinned tweets, add them before the others that we already have
  if (pinnedTweets.isNotEmpty && showPinnedTweet) {
    chains.insertAll(0, pinnedChains);
  }
  return TweetStatus(
    chains: chains,
    cursorBottom: cursorBottom,
    cursorTop: cursorTop,
  );
}

/// The Following feed (HomeLatestTimeline) answers with the home-timeline
/// shape: `data.home.home_timeline_urt.timeline.instructions`. It shares the
/// entry-walking logic with `createUnconversationedChains`, only the root
/// differs — home timelines are conversationless by design, so pinned tweets
/// are always shown when present.
TweetStatus createTimelineChains(
  Map<String, dynamic> result,
  String tweetIndicator,
  List<String> pinnedTweets,
  bool showPinnedTweet,
) {
  final home = _field(result["data"], 'home');
  final timeline =
      _field(_field(home, 'home_latest_timeline'), 'home_timeline_urt') ??
      _field(home, 'home_timeline_urt');
  var instructions = _timelineInstructions(
    _field(timeline, 'instructions'),
  );
  var addEntriesInstructions = instructions.firstWhereOrNull(
    (e) => _nodeType(e) == 'TimelineAddEntries',
  );
  var addModEntriesInstructions = instructions.firstWhereOrNull(
    (e) => _nodeType(e) == 'TimelineAddToModule',
  );
  List addModEntries = _timelineList(
    addModEntriesInstructions?['moduleItems'],
  );

  if (addEntriesInstructions == null && addModEntries.isEmpty) {
    return TweetStatus(chains: [], cursorBottom: null, cursorTop: null);
  }

  var addPinnedTweetsInstructions = instructions.firstWhereOrNull(
    (e) => _nodeType(e) == 'TimelinePinEntry',
  );
  var addEntries = _timelineList(addEntriesInstructions?['entries']);
  var repEntries = instructions
      .where((e) => _nodeType(e) == 'TimelineReplaceEntry')
      .toList();
  List addPinnedEntries = List<dynamic>.empty(growable: true);
  if (addPinnedTweetsInstructions != null) {
    addPinnedEntries.add(addPinnedTweetsInstructions['entry']);
  }

  String? cursorBottom = getCursor(
    addEntries,
    repEntries,
    'cursor-bottom',
    'Bottom',
  );
  String? cursorTop = getCursor(addEntries, repEntries, 'cursor-top', 'Top');

  var chains = createTweets(addEntries);
  var pinnedChains = createTweets(addPinnedEntries, true);

  for (final addModEntry in addModEntries.whereType<Map>()) {
    final rawEntryId = addModEntry['entryId'] ?? addModEntry['entry_id'];
    final entryId = rawEntryId is String ? rawEntryId : '';
    if (entryId.startsWith('profile-grid-')) {
      final node = addModEntry['item'];
      final tweetResult =
          _field(_field(_field(node, 'content'), 'tweetResult'), 'result') ??
          _field(_field(_field(node, 'itemContent'), 'tweet_results'), 'result') ??
          _field(_field(_field(node, 'content'), 'tweet_results'), 'result');
      final rawId = tweetResult is Map
          ? (tweetResult['rest_id'] ?? _field(tweetResult['tweet'], 'rest_id'))
          : null;
      final id = rawId is String ? rawId : null;
      final tweet = _parseTweet(tweetResult);
      if (id != null && tweet != null) {
        chains.add(TweetChain(id: id, tweets: [tweet], isPinned: false));
      }
    }
  }

  // Home timelines are conversationless: pinned tweets are always shown.
  if (pinnedTweets.isNotEmpty && showPinnedTweet) {
    chains.insertAll(0, pinnedChains);
  }
  return TweetStatus(
    chains: chains,
    cursorBottom: cursorBottom,
    cursorTop: cursorTop,
  );
}

List<TweetChain> createTweetChains(List<dynamic> addEntries) {
  List<TweetChain> replies = [];

  for (final entry in addEntries.whereType<Map>()) {
    final entryId = _entryIdOf(entry);
    if (entryId == null) continue;

    if (entryId.startsWith('tweet-')) {
      final content = entry['content'];
      if (content is! Map<String, dynamic>) continue;

      final tweetResult = _field(
        _field(_itemContentOf(content), 'tweet_results'),
        'result',
      );

      // This may happen for tweets that x.com cannot open neither
      if (tweetResult is! Map<String, dynamic>) continue;

      final result = _tweetResultOf(content);
      final id = result == null ? null : _tweetIdOf(result);
      if (result != null && id != null) {
        final tweet = _parseTweet(result);
        if (tweet == null) continue;
        replies.add(TweetChain(id: id, tweets: [tweet], isPinned: false));
      } else {
        // Pass the real tombstone payload, not an empty map: X's own reason
        // ("This post was deleted", age-gated, ...) is in tweetResult['tombstone'],
        // and an empty map made every tombstone in a thread show the generic
        // "unavailable" text while the specific one sat unused in hand.
        final tombstone = tweetResult['tombstone'] ?? tweetResult;
        replies.add(
          TweetChain(
            id: entryId.substring(6),
            tweets: [TweetWithCard.tombstone(tombstone)],
            isPinned: false,
          ),
        );
      }
    }

    if (entryId.startsWith('cursor-bottom') ||
        entryId.startsWith('cursor-showMore')) {
      // TODO: Use as the "next page" cursor
    }

    if (entryId.startsWith('conversationthread')) {
      List<TweetWithCard> tweets = [];

      // TODO: This is missing tombstone support
      final content = entry['content'];
      final items = content is Map ? content['items'] : null;
      for (final item
          in (items is List
              ? items.whereType<Map<String, dynamic>>()
              : const <Map<String, dynamic>>[])) {
        if (!isNotPromoted(item)) continue;
        final itemContent = _itemContentOf(item['item']);
        if (itemContent == null ||
            (itemContent['itemType'] != 'TimelineTweet' &&
                itemContent['__typename'] != 'TimelineTweet')) {
          continue;
        }
        final tweet = _parseTweet(
          _field(_field(itemContent['tweet_results'], 'result'), 'tweet') ??
              _field(itemContent['tweet_results'], 'result'),
        );
        if (tweet != null) {
          tweets.add(tweet);
        }
      }

      // TODO: There must be a better way of getting the conversation ID
      replies.add(
        TweetChain(
          id: entryId.replaceFirst('conversationthread-', ''),
          tweets: tweets,
          isPinned: false,
        ),
      );
    }
  }

  return replies;
}

List<TweetChain> createTweets(
  List<dynamic> addEntries, [
  bool isPinned = false,
]) {
  List<TweetChain> replies = [];

  for (var entry in addEntries) {
    final entryId = _entryIdOf(entry);
    if (entryId == null) continue;

    if (entryId.startsWith('tweet-')) {
      final content = entry['content'];
      if (content is! Map<String, dynamic>) continue;

      final result = _tweetResultOf(content);
      final id = result == null ? null : _tweetIdOf(result);
      if (result == null || id == null) continue;

      final tweet = _parseTweet(result);
      if (tweet == null) continue;

      replies.add(TweetChain(id: id, tweets: [tweet], isPinned: isPinned));
    } else if (entryId.startsWith('profile-grid-') ||
        entryId.startsWith('profile-photo-grid-')) {
      // We got a tweet queried from the media tab
      final content = entry['content'];
      final items = content is Map ? content['items'] : null;
      for (final mediaTweet
          in (items is List
              ? items.whereType<Map<String, dynamic>>()
              : const <Map<String, dynamic>>[])) {
        final item = _mapOf(mediaTweet['item']);
        if (item == null) continue;

        final result = _tweetResultOf(item);
        final id = result == null ? null : _tweetIdOf(result);
        if (result == null || id == null) continue;

        final tweet = _parseTweet(result);
        if (tweet == null) continue;

        replies.add(TweetChain(id: id, tweets: [tweet], isPinned: isPinned));
      }
    }

    if (entryId.startsWith('cursor-bottom') ||
        entryId.startsWith('cursor-showMore')) {
      // TODO: Use as the "next page" cursor
    }

    if (entryId.startsWith('profile-conversation') ||
        entryId.startsWith('home-conversation-')) {
      final tweets = _moduleTweets(entry);
      if (tweets.isEmpty) continue;
      final prefix = entryId.startsWith('home-conversation-')
          ? 'home-conversation-'
          : 'profile-conversation-';
      replies.add(
        TweetChain(
          id: entryId.replaceFirst(prefix, ''),
          tweets: tweets,
          isPinned: false,
        ),
      );
    }
  }
  return replies;
}

/// Pulls the individual tweets out of a timeline module entry. Following's
/// home timeline packs replies into `home-conversation-*` modules; the old
/// parser only knew `profile-conversation`, so those posts silently vanished.
List<TweetWithCard> _moduleTweets(dynamic entry) {
  final content = _mapOf(entry is Map ? entry['content'] : null);
  final items =
      content?['items'] ?? content?['moduleItems'] ?? content?['module_items'];
  if (items is! List) return const [];
  final tweets = <TweetWithCard>[];
  for (final item in items.whereType<Map>()) {
    final itemMap = Map<String, dynamic>.from(item);
    if (!isNotPromoted(itemMap)) continue;
    final itemData = _mapOf(itemMap['item']) ?? itemMap;
    final itemContent = _itemContentOf(itemData);
    if (itemContent == null ||
        (itemContent['itemType'] != 'TimelineTweet' &&
            itemContent['__typename'] != 'TimelineTweet')) {
      continue;
    }
    final result = _tweetResultOf(itemData);
    if (result == null) continue;
    final tweet = _parseTweet(result);
    if (tweet != null) tweets.add(tweet);
  }
  return tweets;
}

/// The posts the active account bookmarked (x.com/i/bookmarks), served by
/// X's Bookmarks endpoint — like Likes, X only answers it for the account
/// the request runs as. The timeline nests under data.bookmark_timeline_v2,
/// so the GraphQL timeline parser reads it.
TweetStatus parseBookmarkTimeline(Map<String, dynamic> body) {
  final timeline =
      body['data']?['bookmark_timeline_v2'] ??
      body['data']?['bookmark_timeline'];
  if (timeline is! Map<String, dynamic>) {
    return TweetStatus(chains: [], cursorBottom: null, cursorTop: null);
  }
  return createUnconversationedChainsGraphql(
    timeline,
    'tweet',
    const [],
    true,
    preserveServerOrder: true,
  );
}

/// The user entries and bottom cursor of a SearchTimeline answer for
/// `product: People`.
UserSearchPage parseSearchUsers(Map<String, dynamic> body) {
  final rawInstructions =
      body['data']?['search_by_raw_query']?['search_timeline']?['timeline']?['instructions'];
  final instructions = rawInstructions is List ? rawInstructions : const [];
  final addEntries = instructions
      .where((e) => e is Map && _nodeType(e) == 'TimelineAddEntries')
      .expand((e) => e is Map && e['entries'] is List ? e['entries'] as List : const [])
      .toList();
  final replaceEntries = instructions
      .where((e) => e is Map && _nodeType(e) == 'TimelineReplaceEntry')
      .toList();
  final nextCursor = getCursor(
    addEntries,
    replaceEntries,
    'cursor-bottom',
    'Bottom',
  );

  final users = <UserWithExtra>[];
  for (final entry in addEntries) {
    if (entry is! Map<String, dynamic>) continue;
    if (!(_entryIdOf(entry)?.startsWith('user-') ?? false)) continue;
    final result =
        _field(_field(_itemContentOf(entry['content']), 'user_results'), 'result');
    if (result is! Map<String, dynamic> || result['rest_id'] == null) continue;
    try {
      users.add(UserWithExtra.fromNonLegacyJson(result));
    } catch (e) {
      // One changed user shape should cost that row, not the People page.
      _QuackerTwitterClient.log.warning(
        'Skipping an unparseable search user: $e',
      );
    }
  }
  return (users: users, nextCursor: nextCursor);
}

Map<String, TweetWithCard> _createTweetsGraphql(
  String entryPrefix,
  List<dynamic> allTweets,
) {
  bool includeTweet(dynamic t) {
    // Exclude any items that aren't tweets
    if (t is! Map) return false;

    final entryId = _entryIdOf(t);
    if (entryId == null || !entryId.startsWith(entryPrefix)) {
      return false;
    }

    final itemContent = _itemContentOf(t['content']);
    if (itemContent == null) return false;
    if (itemContent['promotedMetadata'] != null ||
        itemContent['promoted_metadata'] != null) {
      return false;
    }

    if (_field(itemContent['tweet_results'], 'result') == null) {
      return false;
    }

    return true;
  }

  var filteredTweets = allTweets.where(includeTweet);

  var globalTweets = List.from(
    filteredTweets.map(
      (e) => _tweetResultOf(_mapOf(e['content']) ?? const {}),
    ),
  );

  final tweets = globalTweets
      .map(_parseTweet)
      .whereType<TweetWithCard>()
      .toList();

  return {
    for (var e in tweets)
      if (e.idStr != null) e.idStr!: e,
  };
}
