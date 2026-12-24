part of 'client.dart';

/// X normally sends counts as strings, but a JSON number in one tweet used to
/// throw inside the per-tweet parser and silently drop that post. Accept both
/// shapes instead of assuming the wire format never changes.
@visibleForTesting
int? parseIntLike(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value);
  return null;
}

Map<String, dynamic>? _mapOf(dynamic value) =>
    value is Map ? Map<String, dynamic>.from(value) : null;

/// Adapts X's 2026-12 tweet result shape (details/counts/perspective/
/// media_entities2/mention_entities/url_entities) to the legacy field map
/// [TweetWithCard.fromData] reads. Legacy fixture shapes never reach this.
Map<String, dynamic> _normalizeModernLegacy(Map<String, dynamic> result) {
  final legacy = _mapOf(result['legacy']) ?? <String, dynamic>{};
  final details = _mapOf(result['details']);
  if (details != null) {
    legacy['full_text'] = details['full_text'] ?? legacy['full_text'];
    legacy['display_text_range'] =
        details['display_text_range'] ?? legacy['display_text_range'];
    final createdMs = parseIntLike(details['created_at_ms']);
    if (createdMs != null) {
      legacy['created_at'] = DateTime.fromMillisecondsSinceEpoch(
        createdMs,
        isUtc: true,
      ).toIso8601String();
    }
    final entities = _modernEntities(result, details);
    legacy['entities'] = entities;
    final media = entities['media'];
    if (media is List && media.isNotEmpty) {
      legacy['extended_entities'] = {'media': media};
    }
  }

  final counts = _mapOf(result['counts']);
  if (counts != null) {
    legacy['favorite_count'] = counts['favorite_count'];
    legacy['reply_count'] = counts['reply_count'];
    legacy['retweet_count'] = counts['retweet_count'];
    legacy['quote_count'] = counts['quote_count'];
  }
  final perspective = _mapOf(result['perspective']);
  if (perspective != null) {
    legacy['favorited'] = perspective['favorited'];
    legacy['retweeted'] = perspective['retweeted'];
  }
  legacy['id_str'] = result['rest_id'] ?? legacy['id_str'];
  return legacy;
}

Map<String, dynamic> _modernEntities(
  Map<String, dynamic> result,
  Map<String, dynamic> details,
) {
  final media = _mapsOf(result['media_entities2'])
      .map(_modernMedia)
      .toList();
  final symbols = _mapsOf(
    details['cashtag_entities'] ?? result['cashtag_attachments'],
  );
  return {
    'hashtags': _mapsOf(details['hashtag_entities'])
        .map((e) => {'text': e['text'], 'indices': e['indices']})
        .toList(),
    'symbols': symbols
        .map(
          (e) => {
            'text': e['text'] ?? e['cashtag'] ?? e['symbol'],
            'indices': e['indices'],
          },
        )
        .toList(),
    'urls': _mapsOf(result['url_entities'])
        .map(
          (e) => {
            'display_url': e['display_url'],
            'expanded_url': e['expanded_url'],
            'url': e['url'],
            'indices': e['indices'],
          },
        )
        .toList(),
    'user_mentions': _mapsOf(result['mention_entities'])
        .map(
          (e) => {
            'id_str': e['id_str'],
            'screen_name': e['screen_name'],
            'name': e['name'],
            'indices': e['indices'],
          },
        )
        .toList(),
    if (media.isNotEmpty) 'media': media,
  };
}

Map<String, dynamic> _modernMedia(Map<String, dynamic> raw) {
  final original = _mapOf(raw['original_info']);
  final width = parseIntLike(original?['width']);
  final height = parseIntLike(original?['height']);
  final videoInfo = _mapOf(raw['video_info']);
  final additionalInfo = _mapOf(raw['additional_media_info']);
  final sizes = _modernSizes(width, height);

  return {
    'display_url': raw['display_url'] ?? raw['expanded_url'],
    'expanded_url': raw['expanded_url'],
    'id_str': raw['id_str'],
    'indices': raw['indices'],
    'media_url': raw['media_url_https'],
    'media_url_https': raw['media_url_https'],
    'sizes': ?sizes,
    if (raw['source_status_id_str'] != null)
      'source_status_id_str': raw['source_status_id_str'],
    'type': raw['type'],
    'url': raw['url'] ?? raw['expanded_url'],
    if (videoInfo != null)
      'video_info': _modernVideoInfo(videoInfo, width, height),
    'additional_media_info': ?additionalInfo,
  };
}

Map<String, dynamic>? _modernSizes(int? width, int? height) {
  if (width == null || height == null || width <= 0 || height <= 0) {
    return null;
  }
  final size = {'w': width, 'h': height, 'resize': 'fit'};
  return {'large': size, 'medium': size, 'small': size, 'thumb': size};
}

Map<String, dynamic> _modernVideoInfo(
  Map<String, dynamic> info,
  int? width,
  int? height,
) {
  final variants = _mapsOf(info['variants'])
      .map(
        (v) => {
          if (v['bitrate'] != null) 'bitrate': parseIntLike(v['bitrate']),
          'content_type': v['content_type'],
          'url': v['url'],
        },
      )
      .toList();
  return {
    if (width != null && height != null && width > 0 && height > 0)
      'aspect_ratio': [width, height],
    if (info['duration_millis'] != null)
      'duration_millis': parseIntLike(info['duration_millis']),
    'variants': variants,
  };
}

class TweetWithCard extends Tweet {
  String? noteText;
  Entities? noteEntities;
  Map<String, dynamic>? card;
  String? conversationIdStr;
  TweetWithCard? quotedStatusWithCard;
  TweetWithCard? retweetedStatusWithCard;
  bool? isTombstone;
  TweetWithCard? birdwatchQuotedStatus; // Community notes
  int? viewCount;
  bool? bookmarked;

  TweetWithCard();

  @override
  Map<String, dynamic> toJson() {
    var json = super.toJson();
    json['card'] = card;
    json['conversationIdStr'] = conversationIdStr;
    json['quotedStatusWithCard'] = quotedStatusWithCard?.toJson();
    json['retweetedStatusWithCard'] = retweetedStatusWithCard?.toJson();
    json['isTombstone'] = isTombstone;
    json['viewCount'] = viewCount;
    json['bookmarked'] = bookmarked;
    json['noteText'] = noteText;
    json['noteEntities'] = noteEntities?.toJson();

    return json;
  }

  factory TweetWithCard.tombstone(dynamic e) {
    var tweetWithCard = TweetWithCard();
    tweetWithCard.idStr = '';
    tweetWithCard.isTombstone = true;
    // A tombstone payload X does not shape the way we expect must not turn a
    // "this post was deleted" card into a thrown error inside the parse
    // isolate, which would surface as a generic failure instead of the card.
    // Each level is checked: X has sent richText as a plain string, and
    // indexing a String with a key throws.
    final Map? payload = e is Map ? e : null;
    String? text;
    for (final key in const ['richText', 'text']) {
      final node = payload?[key];
      if (node is Map && node['text'] is String) {
        text = node['text'] as String;
        break;
      }
    }
    tweetWithCard.text = (text ?? L10n.current.this_tweet_is_unavailable)
        .replaceFirst(' Learn more', '');

    return tweetWithCard;
  }

  factory TweetWithCard.fromJson(Map<String, dynamic> e) {
    var tweet = Tweet.fromJson(e);

    var tweetWithCard = TweetWithCard();
    tweetWithCard.card = e['card'];
    tweetWithCard.conversationIdStr = e['conversationIdStr'];
    tweetWithCard.createdAt = tweet.createdAt;
    tweetWithCard.entities = tweet.entities;
    tweetWithCard.displayTextRange = tweet.displayTextRange;
    tweetWithCard.extendedEntities = tweet.extendedEntities;
    tweetWithCard.favorited = tweet.favorited;
    tweetWithCard.favoriteCount = tweet.favoriteCount;
    tweetWithCard.bookmarked = e['bookmarked'] as bool?;
    tweetWithCard.fullText = tweet.fullText;
    tweetWithCard.idStr = tweet.idStr;
    tweetWithCard.inReplyToScreenName = tweet.inReplyToScreenName;
    tweetWithCard.inReplyToStatusIdStr = tweet.inReplyToStatusIdStr;
    tweetWithCard.inReplyToUserIdStr = tweet.inReplyToUserIdStr;
    tweetWithCard.isQuoteStatus = tweet.isQuoteStatus;
    tweetWithCard.isTombstone = e['isTombstone'];
    tweetWithCard.lang = tweet.lang;
    tweetWithCard.quoteCount = tweet.quoteCount;
    tweetWithCard.quotedStatusIdStr = tweet.quotedStatusIdStr;
    tweetWithCard.quotedStatusPermalink = tweet.quotedStatusPermalink;
    tweetWithCard.quotedStatusWithCard = e['quotedStatusWithCard'] == null
        ? null
        : TweetWithCard.fromJson(e['quotedStatusWithCard']);
    tweetWithCard.replyCount = tweet.replyCount;
    tweetWithCard.retweetCount = tweet.retweetCount;
    tweetWithCard.retweeted = tweet.retweeted;
    tweetWithCard.retweetedStatus = tweet.retweetedStatus;
    tweetWithCard.retweetedStatusWithCard = e['retweetedStatusWithCard'] == null
        ? null
        : TweetWithCard.fromJson(e['retweetedStatusWithCard']);
    tweetWithCard.viewCount = e['viewCount'];
    tweetWithCard.source = tweet.source;
    tweetWithCard.text = tweet.text;
    tweetWithCard.user = tweet.user;
    tweetWithCard.coordinates = tweet.coordinates;
    tweetWithCard.truncated = tweet.truncated;
    tweetWithCard.place = tweet.place;
    tweetWithCard.possiblySensitive = tweet.possiblySensitive;
    tweetWithCard.possiblySensitiveAppealable =
        tweet.possiblySensitiveAppealable;
    tweetWithCard.noteText = e['noteText'];
    tweetWithCard.noteEntities = e['noteEntities'] == null
        ? null
        : Entities.fromJson(e['noteEntities']);

    return tweetWithCard;
  }

  factory TweetWithCard.fromGraphqlJson(Map<String, dynamic> result) {
    dynamic retweetedStatus;
    dynamic quotedStatus;
    dynamic user;

    if (result['tweet'] != null) {
      result = _mapOf(result['tweet'])!;
    }

    // The nested result is what the recursion reads; X renamed the key from
    // singular to plural in the 2026-12 schema.
    final legacy = _mapOf(result['legacy']);
    final nested =
        legacy?['retweeted_status_result'] ??
        legacy?['retweeted_status_results'];
    final retweeted = nested is Map ? nested['result'] : null;
    if (retweeted != null) {
      retweetedStatus = _parseTweet(retweeted);
    }

    final quotedResult =
        result['quoted_status_result'] ??
        result['quoted_status_results'] ??
        legacy?['quoted_status_result'] ??
        legacy?['quoted_status_results'];
    if (quotedResult is Map && quotedResult['result'] != null) {
      // tweets that limit who can reply (TweetWithVisibilityResults) are wrapped in another layer
      final inner = quotedResult['result'];
      var quotedTweetResult =
          inner is Map && inner['__typename'] == 'TweetWithVisibilityResults'
          ? inner['tweet']
          : inner;
      if (quotedTweetResult is Map<String, dynamic>) {
        quotedStatus = _parseTweet(quotedTweetResult);
      }
    }

    var resCore = result['core']?['user_results']?['result'];
    if (resCore is Map<String, dynamic> && resCore['rest_id'] != null) {
      user = UserWithExtra.fromNonLegacyJson(resCore);
    }

    String? noteText;
    Entities? noteEntities;

    var noteResult = result['note_tweet']?['note_tweet_results']?['result'];
    if (noteResult is Map<String, dynamic>) {
      noteText = noteResult['text'];
      noteEntities = Entities.fromJson(noteResult['entity_set']);
    }

    if (result['tombstone'] != null) {
      return TweetWithCard.tombstone(result['tombstone']!);
    }

    // Some results (suspended/unavailable/visibility-restricted tweets) carry no
    // `legacy` payload and no `tombstone`, so there is nothing to build from.
    if (result['legacy'] == null) {
      return TweetWithCard.tombstone(result);
    }

    final legacyData = result['details'] is Map
        ? _normalizeModernLegacy(result)
        : result['legacy'] as Map<String, dynamic>;
    var tweet = TweetWithCard.fromData(
      legacyData,
      noteText,
      noteEntities,
      user,
      retweetedStatus,
      quotedStatus,
      parseIntLike(result['views'] is Map ? result['views']['count'] : null),
    );

    final card = result['card'];
    if (tweet.card == null &&
        card is Map &&
        card['legacy'] is Map<String, dynamic>) {
      tweet.card = card['legacy'];
      var bindingValuesList = tweet.card!['binding_values'] as List?;
      if (bindingValuesList != null) {
        var bindingValues = <String, dynamic>{};
        for (var elm in bindingValuesList) {
          // A binding without a key has nothing to bind to.
          final key = elm is Map ? elm['key'] : null;
          if (key is! String) continue;
          bindingValues[key] = elm['value'];
        }
        tweet.card!['binding_values'] = bindingValues;
      }
    }
    if (result['birdwatch_pivot'] is Map) {
      final subtitle = result['birdwatch_pivot']['subtitle'];
      // A note without a body, or in a shape this port does not know, simply
      // has no quoted status to show — it must not take the post down with it.
      final rearranged = subtitle is Map<String, dynamic>
          ? TweetWithCard.rearrangeBirdwatch(subtitle)
          : null;
      if (rearranged != null) {
        tweet.birdwatchQuotedStatus = TweetWithCard.fromJson(rearranged);
      }
    }

    return tweet;
  }

  /// X hands a Community Note under its own keys; this reshapes it into the
  /// tweet JSON [TweetWithCard.fromJson] reads. Returns null when the note is
  /// missing a body or its link table is in a shape this port does not
  /// recognise, which the caller takes as "no note to show" rather than as a
  /// reason to fail the whole post.
  static Map<String, dynamic>? rearrangeBirdwatch(
    Map<String, dynamic> birdwatch,
  ) {
    final text = birdwatch['text'];
    if (text is! String) return null;

    final urls = <dynamic>[];
    final entities = birdwatch['entities'];
    if (entities is List) {
      for (final entity in entities) {
        if (entity is! Map<String, dynamic>) continue;
        final fromIndex = entity['fromIndex'];
        final toIndex = entity['toIndex'];
        final ref = entity['ref'];
        // A link whose span does not land inside the text cannot be drawn, so
        // it is dropped rather than trusted into a substring call.
        if (fromIndex is! int || toIndex is! int) continue;
        if (fromIndex < 0 || toIndex > text.length || fromIndex > toIndex) {
          continue;
        }
        final url = ref is Map<String, dynamic> ? ref['url'] : null;
        if (url is! String) continue;

        urls.add({
          'display_url': text.substring(fromIndex, toIndex),
          'expanded_url': url,
          'url': url,
          'indices': [fromIndex, toIndex],
        });
      }
    }

    return {
      'text': text,
      'display_text_range': [0, text.isEmpty ? 0 : text.length - 1],
      'entities': {'urls': urls},
    };
  }

  factory TweetWithCard.fromData(
    Map<String, dynamic> e,
    String? noteText,
    Entities? noteEntities,
    UserWithExtra? user,
    TweetWithCard? retweetedStatus,
    TweetWithCard? quotedStatus,
    int? tweetViewCount,
  ) {
    TweetWithCard tweet = TweetWithCard();
    tweet.card = e['card'];
    tweet.conversationIdStr = e['conversation_id_str'];
    tweet.createdAt = convertTwitterDateTime(e['created_at']);
    tweet.entities = e['entities'] == null
        ? null
        : Entities.fromJson(e['entities']);
    tweet.extendedEntities = e['extended_entities'] == null
        ? null
        : Entities.fromJson(e['extended_entities']);
    tweet.favorited = e['favorited'] as bool?;
    tweet.favoriteCount = parseIntLike(e['favorite_count']);
    tweet.bookmarked = e['bookmarked'] as bool?;
    tweet.viewCount = tweetViewCount;
    tweet.fullText = e['full_text'] as String?;
    tweet.idStr = e['id_str'] as String?;
    tweet.inReplyToScreenName = e['in_reply_to_screen_name'] as String?;
    tweet.inReplyToStatusIdStr = e['in_reply_to_status_id_str'] as String?;
    tweet.inReplyToUserIdStr = e['in_reply_to_user_id_str'] as String?;
    tweet.isQuoteStatus = e['is_quote_status'] as bool?;
    tweet.isTombstone = e['is_tombstone'] as bool?;
    tweet.lang = e['lang'] as String?;
    tweet.possiblySensitive = e['possibly_sensitive'] as bool?;
    tweet.quoteCount = parseIntLike(e['quote_count']);
    tweet.quotedStatusIdStr = e['quoted_status_id_str'] as String?;
    tweet.quotedStatusPermalink = e['quoted_status_permalink'] == null
        ? null
        : QuotedStatusPermalink.fromJson(e['quoted_status_permalink']);
    tweet.replyCount = parseIntLike(e['reply_count']);
    tweet.retweetCount = parseIntLike(e['retweet_count']);
    tweet.retweeted = e['retweeted'] as bool?;
    tweet.source = e['source'] as String?;
    tweet.text = e['text'] ?? e['full_text'] as String?;
    tweet.user = user;

    if (tweet.user != null && e['user_id_str'] is String) {
      tweet.user!.idStr = e['user_id_str'] as String;
    }

    tweet.retweetedStatus = retweetedStatus;
    tweet.retweetedStatusWithCard = retweetedStatus;
    tweet.quotedStatus = quotedStatus;
    tweet.quotedStatusWithCard = quotedStatus;

    tweet.displayTextRange = (e['display_text_range'] as List<dynamic>?)
        ?.map(parseIntLike)
        .whereType<int>()
        .toList();

    // TODO
    tweet.coordinates = null;
    tweet.truncated = null;
    tweet.place = null;
    tweet.possiblySensitiveAppealable = null;

    // notes are a new kind of tweets that can be longer, compared to old ones now marked as "legacy" but still used
    tweet.noteText = noteText;
    tweet.noteEntities = noteEntities;

    return tweet;
  }
}

class TweetChain {
  final String id;
  final List<TweetWithCard> tweets;
  final bool isPinned;

  TweetChain({required this.id, required this.tweets, required this.isPinned});

  factory TweetChain.fromJson(Map<String, dynamic> e) {
    var tweets = List.from(e['tweets'])
        .map((e) => TweetWithCard.fromJson(e))
        .toList();

    return TweetChain(id: e['id'], tweets: tweets, isPinned: e['isPinned']);
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'tweets': tweets.map((e) => e.toJson()).toList(),
      'isPinned': isPinned,
    };
  }
}

class Follows {
  final String? cursorBottom;
  final String? cursorTop;
  final List<UserWithExtra> users;

  Follows({
    required this.cursorBottom,
    required this.cursorTop,
    required this.users,
  });
}

typedef UserSearchPage = ({List<UserWithExtra> users, String? nextCursor});

class TweetStatus {
  // final TweetChain after;
  // final TweetChain before;
  final String? cursorBottom;
  final String? cursorTop;
  final List<TweetChain> chains;

  TweetStatus({
    required this.chains,
    required this.cursorBottom,
    required this.cursorTop,
  });
}

class TwitterError implements Exception {
  final String uri;
  final int code;
  final String message;

  TwitterError({required this.uri, required this.code, required this.message});

  @override
  String toString() {
    return 'TwitterError{code: $code, message: $message, url: $uri}';
  }
}
