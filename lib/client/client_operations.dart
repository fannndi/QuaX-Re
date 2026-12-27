part of 'client.dart';

class Twitter {
  static final TwitterApi _twitterApi = TwitterApi(
    client: _QuackerTwitterClient(),
  );

  /// Test seam for the account-selection policy: exercises the real fetch loop
  /// (health, retries, 403 invalidation) without a socket. Production code
  /// always goes through the client wrapper.
  @visibleForTesting
  static Future<http.Response> debugFetch(
    Uri uri, {
    String? body,
    bool accountScoped = false,
  }) => _QuackerTwitterClient.fetch(
    uri,
    body: body,
    accountScoped: accountScoped,
  );

  /// The feature flags the live web client sends with every timeline call
  /// (captured from x.com in 2026-11). X shapes and strips responses by these;
  /// a stale or partial map is what makes a client look unusual.
  static const Map<String, bool> _timelineFeatures = {
    "articles_preview_enabled": true,
    "c9s_tweet_anatomy_moderator_badge_enabled": true,
    "communities_web_enable_tweet_community_results_fetch": true,
    "content_disclosure_ai_generated_indicator_enabled": true,
    "content_disclosure_indicator_enabled": true,
    "creator_subscriptions_tweet_preview_api_enabled": true,
    "freedom_of_speech_not_reach_fetch_enabled": true,
    "graphql_is_translatable_rweb_tweet_is_translatable_enabled": true,
    "longform_notetweets_consumption_enabled": true,
    "longform_notetweets_inline_media_enabled": false,
    "longform_notetweets_rich_text_read_enabled": true,
    "post_ctas_fetch_enabled": true,
    "premium_content_api_read_enabled": false,
    "profile_label_improvements_pcf_label_in_post_enabled": true,
    "responsive_web_edit_tweet_api_enabled": true,
    "responsive_web_enhance_cards_enabled": false,
    "responsive_web_graphql_timeline_navigation_enabled": true,
    "responsive_web_grok_analysis_button_from_backend": true,
    "responsive_web_grok_analyze_button_fetch_trends_enabled": false,
    "responsive_web_grok_analyze_post_followups_enabled": true,
    "responsive_web_grok_annotations_enabled": true,
    "responsive_web_grok_community_note_auto_translation_is_enabled": true,
    "responsive_web_grok_image_annotation_enabled": true,
    "responsive_web_grok_imagine_annotation_enabled": true,
    "responsive_web_grok_share_attachment_enabled": true,
    "responsive_web_grok_show_grok_translated_post": true,
    "responsive_web_jetfuel_frame": true,
    "responsive_web_nested_quote_preview_enabled": true,
    "responsive_web_profile_redirect_enabled": true,
    "responsive_web_twitter_article_tweet_consumption_enabled": true,
    "rweb_cashtags_composer_attachment_enabled": true,
    "rweb_cashtags_enabled": true,
    "rweb_conversational_replies_downvote_enabled": false,
    "rweb_sports_post_context_enabled": true,
    "rweb_tipjar_consumption_enabled": false,
    "rweb_video_screen_enabled": false,
    "standardized_nudges_misinfo": true,
    "tweet_with_visibility_results_prefer_gql_limited_actions_policy_enabled":
        true,
    "verified_phone_label_enabled": false,
    "view_counts_everywhere_api_enabled": true,
    "x_elections_post_context_enabled": true,
    "responsive_web_made_on_x_label_enabled": false,
  };

  /// The Relay `providedVariables` the current HomeTimeline and
  /// HomeLatestTimelineQuery persisted queries require in the request
  /// `variables` object (captured from x.com 2026-12-23). Omitting any of them
  /// makes X answer 422 GRAPHQL_VALIDATION_FAILED ("must be defined"). Values
  /// mirror x.com's feature switches for a logged-in web session.
  static const Map<String, bool> _homeProvidedVariables = {
    '__relay_internal__pv__xclientsfeaturesappviewerisloggedinrelayprovider':
        true,
    '__relay_internal__pv__xclientsfeaturestweetcomponentssupplementaryframeenabledrelayprovider':
        true,
    '__relay_internal__pv__replydownvoteenabledrelayprovider': false,
    '__relay_internal__pv__xclientsfeaturestweetcomponentspostctapostctafetchenabledrelayprovider':
        true,
    '__relay_internal__pv__xclientsfeaturestweetcomponentsgrokanalyzepostrelayprovider':
        true,
    '__relay_internal__pv__xclientsfeaturestranslationgroktranslatedpostenabledrelayprovider':
        true,
    '__relay_internal__pv__xclientsfeaturestranslationnoteautotranslationenabledrelayprovider':
        true,
    '__relay_internal__pv__brandpartnerlabelenabledrelayprovider': false,
    '__relay_internal__pv__brandpartnerreviewenabledrelayprovider': false,
    '__relay_internal__pv__xclientsfeaturestweetcomponentsmediavideochaptersfetchenabledrelayprovider':
        false,
    '__relay_internal__pv__brandpartnertaggingenabledrelayprovider': false,
    '__relay_internal__pv__composerv2enabledrelayprovider': false,
    '__relay_internal__pv__xclientsfeaturestweetliveeventpostcontextliveeventpostcontextenabledrelayprovider':
        true,
    '__relay_internal__pv__xclientsfeaturestweetsportspostcontextenabledrelayprovider':
        true,
    '__relay_internal__pv__timelineuserbioautotranslationrelayprovider': false,
  };

  /// Sent alongside the timeline features, exactly as the web client does.
  static const Map<String, Object> _timelineFieldToggles = {
    "withPayments": false,
  };

  /// The Likes endpoint sends this pair; the other timelines only send
  /// withPayments. Bookmarks (`getBookmarks`) sends no fieldToggles and no
  /// capture or fixture shows otherwise — add them only with a fresh one.
  static const Map<String, Object> _likesFieldToggles = {
    "withPayments": false,
    "withArticlePlainText": false,
  };

  static Future<http.Response> _requestGraphql(
    String operation, {
    required Map<String, dynamic> variables,
    Map<String, dynamic>? features,
    Map<String, dynamic>? fieldToggles,
    bool accountScoped = false,
    bool forcePost = false,
  }) {
    final endpoint = graphQlEndpoints[operation]!;
    final payload = <String, dynamic>{
      'variables': variables,
      'features': ?features,
      'fieldToggles': ?fieldToggles,
    };
    if (forcePost || endpoint.method == 'POST') {
      return _QuackerTwitterClient.postJson(
        endpoint.uri(),
        body: jsonEncode(payload),
        accountScoped: accountScoped,
      );
    }
    final uri = endpoint.uri(
      variables: variables,
      query: {
        ...?(features == null ? null : {'features': jsonEncode(features)}),
        ...?(fieldToggles == null
            ? null
            : {'fieldToggles': jsonEncode(fieldToggles)}),
      },
    );
    return accountScoped
        ? _QuackerTwitterClient.getScoped(uri)
        : _twitterApi.client.get(uri);
  }

  static const Map<String, bool> _profileFeatures = {
    "creator_subscriptions_tweet_preview_api_enabled": true,
    "hidden_profile_subscriptions_enabled": true,
    "highlights_tweets_tab_ui_enabled": true,
    "profile_label_improvements_pcf_label_in_post_enabled": true,
    "responsive_web_graphql_timeline_navigation_enabled": true,
    "responsive_web_profile_redirect_enabled": true,
    "responsive_web_twitter_article_notes_tab_enabled": true,
    "rweb_tipjar_consumption_enabled": false,
    "subscriptions_feature_can_gift_premium": true,
    "subscriptions_verification_info_is_identity_verified_enabled": true,
    "subscriptions_verification_info_verified_since_enabled": true,
    "verified_phone_label_enabled": false,
  };

  /// One cheap authenticated read as [account] itself, classified so the UI
  /// can tell a dead session from a rotated queryId or a rate limit. A 404 is
  /// never presented as the account's fault, and a network failure is not an
  /// auth verdict.
  static Future<AccountCheckResult> checkAccount(Account account) async {
    final handle = account.screenName;
    if (handle == null || handle.isEmpty) {
      return const AccountCheckResult(AccountCheckStatus.noHandle);
    }
    final uri = graphQlEndpoints['UserByScreenName']!.uri(
      variables: {'screen_name': handle},
      query: {'features': jsonEncode(_profileFeatures)},
    );
    final started = DateTime.now();
    try {
      final response = await _QuackerTwitterClient.fetchAs(
        uri,
        account: account,
      );
      final elapsed = DateTime.now().difference(started);
      final code = response.statusCode;
      if (code >= 200 && code < 300) {
        await recordAccountSuccess(account.id);
        return AccountCheckResult(
          AccountCheckStatus.ok,
          statusCode: code,
          elapsed: elapsed,
        );
      }
      if (code == 401) {
        await recordAuthFailure(account.id);
        return AccountCheckResult(
          AccountCheckStatus.sessionExpired,
          statusCode: code,
          elapsed: elapsed,
        );
      }
      final status = switch (code) {
        404 => AccountCheckStatus.endpointMoved,
        429 => AccountCheckStatus.rateLimited,
        403 => AccountCheckStatus.blocked,
        _ => AccountCheckStatus.unknown,
      };
      return AccountCheckResult(status, statusCode: code, elapsed: elapsed);
    } on Object {
      return AccountCheckResult(
        AccountCheckStatus.network,
        elapsed: DateTime.now().difference(started),
      );
    }
  }

  static Future<Profile> getProfileById(String id) async {
    final endpoint = graphQlEndpoints['UserByRestId']!;
    final uri = endpoint.uri(
      variables: {
        'userId': id,
        'withHighlightedLabel': true,
        'withSafetyModeUserFields': true,
        'withSuperFollowsUserFields': true,
      },
      query: {'features': jsonEncode(_profileFeatures)},
    );

    return _getProfile(uri);
  }

  static Future<Profile> getProfileByScreenName(String screenName) async {
    if (screenName.startsWith('@')) {
      screenName = screenName.substring(1);
    }
    final endpoint = graphQlEndpoints['UserByScreenName']!;
    final uri = endpoint.uri(
      variables: {'screen_name': screenName, 'withGrokTranslatedBio': true},
      query: {
        'features': jsonEncode(_profileFeatures),
        'fieldToggles': jsonEncode({
          'withPayments': false,
          'withAuxiliaryUserLabels': true,
        }),
      },
    );

    return _getProfile(uri);
  }

  static Future<Profile> _getProfile(Uri uri) async {
    var response = await _twitterApi.client.get(uri);
    return parseOffThread<Profile>(
      response.body,
      ParseJob.profile,
      extra: uri.toString(),
    );
  }

  static Future<PaginatedUsers> friendsList(
    String userId,
    int count, {
    String? cursor,
  }) =>
      _graphqlFollows(userId, count, cursor: cursor, operation: 'Following');

  // GraphQL "Followers"
  static Future<PaginatedUsers> followersList(
    String userId,
    int count, {
    String? cursor,
  }) =>
      _graphqlFollows(userId, count, cursor: cursor, operation: 'Followers');

  // Shared cursor-paginated GraphQL user-list fetch (Following / Followers share
  // the same timeline shape; only the operation differs).
  static Future<PaginatedUsers> _graphqlFollows(
    String userId,
    int count, {
    String? cursor,
    required String operation,
  }) async {
    final response = await _requestGraphql(
      operation,
      variables: {
        "userId": userId,
        "count": count,
        "cursor": ?cursor,
        "includePromotedContent": false,
        "withGrokTranslatedBio": true,
      },
      features: _timelineFeatures,
    );

    return parseOffThread<PaginatedUsers>(response.body, ParseJob.follows);
  }

  static Future<Follows> getProfileFollows(
    String screenName,
    String type, {
    String? cursor,
    int? count = 200,
    String? id,
  }) async {
    id ??= (await getProfileByScreenName(screenName)).user.idStr;
    var response = type == 'following'
        ? await friendsList(id!, count!, cursor: cursor)
        : await followersList(id!, count!, cursor: cursor);

    // `parseFollows` already builds UserWithExtra objects; the round-trip
    // through toJson()/fromJson() only dropped fields the pair disagreed on.
    return Follows(
      cursorBottom: response.nextCursorStr,
      cursorTop: response.previousCursorStr,
      users: response.users?.whereType<UserWithExtra>().toList() ?? [],
    );
  }

  static Future<TweetStatus> getTweet(String id, {String? cursor}) async {
    final variables = <String, dynamic>{
      "focalTweetId": "0",
      "with_rux_injections": false,
      "rankingMode": "Relevance",
      "includePromotedContent": true,
      "withCommunity": true,
      "withQuickPromoteEligibilityTweetFields": true,
      "withBirdwatchNotes": true,
      "withVoice": true,
    };
    variables["focalTweetId"] = id;
    if (cursor != null) variables['cursor'] = cursor;

    final cacheKey = TimelineCache.keyFor('thread.$id');
    try {
      final endpoint = graphQlEndpoints['TweetDetail']!;
      final uri = endpoint.uri(
        variables: variables,
        query: {
          'features': jsonEncode(_timelineFeatures),
          'fieldToggles': jsonEncode({
            "withArticleRichContentState": true,
            "withArticlePlainText": false,
            "withArticleSummaryText": false,
            "withArticleVoiceOver": false,
            "withGrokAnalyze": false,
            "withDisallowedReplyControls": false,
          }),
        },
      );
      final response = await _twitterApi.client.get(uri);
      final parsed = await parseOffThread<TweetStatus>(
        response.body,
        ParseJob.tweetDetail,
        extra: uri.toString(),
      );
      if (cursor == null) {
        // Cache only a body the parser accepted: a moved response shape must
        // not overwrite the last readable thread.
        unawaited(TimelineCache.write(cacheKey, response.body));
      }
      return parsed;
    } on TwitterError {
      // A GraphQL error or moved root is not an offline read. Surface it and
      // keep the last good cache entry untouched.
      rethrow;
    } on Exception {
      // Offline (or X unreachable): serve the stored conversation, if any.
      // Errors (TypeError/RangeError) mean the shape moved, and the cache is
      // not a valid substitute for a body the parser cannot read.
      if (cursor == null) {
        final cached = await TimelineCache.read(cacheKey);
        if (cached != null) {
          return await parseOffThread<TweetStatus>(
            cached,
            ParseJob.tweetDetail,
          );
        }
      }
      rethrow;
    }
  }

  /// The variables both search endpoints share; only `product` and a few flags
  /// differ, and the two copies of this map had already drifted apart.
  static Map<String, dynamic> _searchVariables(
    String query,
    int limit,
    String product, {
    String? cursor,
  }) {
    final variables = {
      "rawQuery": query,
      "count": limit,
      "querySource": "typed_query",
      "product": product,
    };
    if (cursor != null) variables['cursor'] = cursor;
    return variables;
  }

  static Future<TweetStatus> searchTweets(
    String query, {
    int limit = 20,
    String? cursor,
    String product = "Latest",
  }) async {
    var variables = _searchVariables(query, limit, product, cursor: cursor)
      ..["withGrokTranslatedBio"] = product == 'Top' || product == 'People'
      ..["withQuickPromoteEligibilityTweetFields"] = false;

    final response = await _requestGraphql(
      'SearchTimeline',
      variables: variables,
      features: _timelineFeatures,
    );
    return parseOffThread<TweetStatus>(
      response.body,
      ParseJob.search,
      extra: product,
    );
  }

  static Future<UserSearchPage> searchUsers(
    String query, {
    int limit = 25,
    String? cursor,
  }) async {
    var variables = _searchVariables(query, limit, 'People', cursor: cursor)
      ..["withDownvotePerspective"] = false
      ..["withReactionsMetadata"] = false
      ..["withReactionsPerspective"] = false
      ..["withGrokTranslatedBio"] = true
      ..["withQuickPromoteEligibilityTweetFields"] = false;

    final response = await _requestGraphql(
      'SearchTimeline',
      variables: variables,
      features: _timelineFeatures,
    );
    // On the worker isolate, like every other page: the hand-rolled copy of the
    // walk used to run here and blocked the frame for a page of hundreds of KB.
    return parseOffThread<UserSearchPage>(response.body, ParseJob.searchUsers);
  }

  /// The For You (ranked) home timeline. The variables mirror what x.com
  /// actually sends (see the recorded fixture): crucially `requestContext:
  /// "launch"` on the first page — without it X keeps serving a stale slice of
  /// the ranked feed. [seenTweetIds] carries what is already on screen so a
  /// refresh comes back with genuinely different posts instead of a repeat.
  /// [id], [type] and [includeReplies] are deprecated and ignored: the ranked
  /// home operation does not take a profile id or reply policy. They remain in
  /// the signature because existing UI callers still pass them.
  static Future<TweetStatus> getTimelineTweets(
    String id,
    String type, {
    List<String>? pinnedTweets,
    List<String>? seenTweetIds,
    int count = 10,
    String? cursor,
    bool includeReplies = true,
    required int Function() getTweetsCounter,
    required void Function() incrementTweetsCounter,
    void Function()? resetTweetsCounter,
  }) async {
    final seen = cursor == null && seenTweetIds != null && seenTweetIds.isNotEmpty
        ? seenTweetIds
        : null;
    final variables = <String, dynamic>{
      ..._homeProvidedVariables,
      "count": count,
      if (cursor == null) "requestContext": "launch" else "cursor": cursor,
      "seenTweetIds": ?seen,
    };

    final response = await _requestGraphql(
      'HomeTimeline',
      variables: variables,
      forcePost: seen != null,
      // For You is personalised; falling back to another login would show a
      // different reader's feed under the chosen account.
      accountScoped: true,
    );
    // Pinned posts only belong on the first page.
    return parseChainsOnIsolate(
      response.body,
      conversationless: false,
      tweetIndicator: 'tweet',
      pinnedTweets: pinnedTweets ?? [],
      showPinnedTweet: cursor == null,
      getTweetsCounter: getTweetsCounter,
      incrementTweetsCounter: incrementTweetsCounter,
      resetTweetsCounter: resetTweetsCounter,
      expectedRoot: graphQlEndpoints['HomeTimeline']!.expectedRoot,
    );
  }

  /// Chronological "Following" home timeline, served by X's HomeLatestTimeline
  /// endpoint. Its body has the same shape as HomeTimeline's; newer responses
  /// nest it under `data.home.home_latest_timeline.home_timeline_urt` while
  /// older fixtures keep it under `data.home.home_timeline_urt`, and the
  /// parser accepts both.
  /// X rotates queryIds at each deploy: this one is tracked by the community at
  /// https://github.com/fa0311/twitter-openapi — a 404 on this endpoint usually
  /// means it changed and the id below needs updating (capture the new one from
  /// the network tab of a x.com/home "Following" tab visit, or from that repo).
  static Future<TweetStatus> getHomeLatestTimeline({
    int count = 20,
    String? cursor,
    List<String>? seenTweetIds,
    required int Function() getTweetsCounter,
    required void Function() incrementTweetsCounter,
    void Function()? resetTweetsCounter,
  }) async {
    final seen = cursor == null && seenTweetIds != null && seenTweetIds.isNotEmpty
        ? seenTweetIds
        : null;
    final variables = <String, dynamic>{
      ..._homeProvidedVariables,
      "count": count,
      "enableRanking": false,
      if (cursor == null) "requestContext": "launch" else "cursor": cursor,
      "seenTweetIds": ?seen,
    };

    final response = await _requestGraphql(
      'HomeLatestTimeline',
      variables: variables,
      forcePost: seen != null,
      // Scoped: the chronological list belongs to the chosen login, so the health
      // selector must not swap in another account's timeline.
      accountScoped: true,
    );
    return parseChainsOnIsolate(
      response.body,
      conversationless: false,
      tweetIndicator: 'tweet',
      pinnedTweets: const [],
      showPinnedTweet: false,
      getTweetsCounter: getTweetsCounter,
      incrementTweetsCounter: incrementTweetsCounter,
      resetTweetsCounter: resetTweetsCounter,
      expectedRoot: graphQlEndpoints['HomeLatestTimeline']!.expectedRoot,
    );
  }

  /// The posts an account liked, served by X's Likes endpoint — usable for the
  /// account the request runs as (X keeps likes private otherwise). The body
  /// has the usual user-timeline shape, so the shared parser reads it. The
  /// queryId is community-tracked (fa0311/twitter-openapi); refresh it when a
  /// 404 shows up.
  static Future<TweetStatus> getLikes(
    String userId, {
    int count = 20,
    String? cursor,
    required int Function() getTweetsCounter,
    required void Function() incrementTweetsCounter,
    void Function()? resetTweetsCounter,
  }) async {
    var variables = {
      "userId": userId,
      "count": count,
      "includePromotedContent": false,
      "withClientEventToken": false,
      "withBirdwatchNotes": false,
      "withVoice": true,
    };
    if (cursor != null) {
      variables['cursor'] = cursor;
    }

    final response = await _requestGraphql(
      'Likes',
      variables: variables,
      features: _timelineFeatures,
      fieldToggles: _likesFieldToggles,
      accountScoped: true,
    );
    return parseChainsOnIsolate(
      response.body,
      conversationless: true,
      tweetIndicator: 'tweet',
      pinnedTweets: const [],
      showPinnedTweet: false,
      getTweetsCounter: getTweetsCounter,
      incrementTweetsCounter: incrementTweetsCounter,
      resetTweetsCounter: resetTweetsCounter,
      expectedRoot: graphQlEndpoints['Likes']!.expectedRoot,
    );
  }

  /// The posts the active account bookmarked (x.com/i/bookmarks), served by
  /// X's Bookmarks endpoint — like Likes, X only answers it for the account
  /// the request runs as. The timeline nests under data.bookmark_timeline_v2,
  /// so the GraphQL timeline parser reads it. The queryId is community-tracked
  /// (fa0311/twitter-openapi); refresh it when a 404 shows up.
  static Future<TweetStatus> getBookmarks({
    int count = 20,
    String? cursor,
    required int Function() getTweetsCounter,
    required void Function() incrementTweetsCounter,
    void Function()? resetTweetsCounter,
  }) async {
    var variables = {
      "count": count,
      "includePromotedContent": true,
      "cursor": ?cursor,
    };

    final response = await _requestGraphql(
      'Bookmarks',
      variables: variables,
      features: _timelineFeatures,
      accountScoped: true,
    );

    return parseOffThread<TweetStatus>(response.body, ParseJob.bookmarks);
  }

  static Future<TweetStatus> getTweets(
    String id,
    String type,
    List<String> pinnedTweets, {
    int count = 10,
    String? cursor,
    bool includeReplies = true,
    required int Function() getTweetsCounter,
    required void Function() incrementTweetsCounter,
    void Function()? resetTweetsCounter,
  }) async {
    // The web's profile tabs are separate operations now (captured 2026-10):
    // originals, replies, videos and a photo grid. The old UserTweets /
    // UserTweetsAndReplies / UserMedia query ids answer 404.
    late final String operation;
    late final Map<String, dynamic> variables;
    final gridVariables = <String, dynamic>{
      "userId": id,
      "count": count,
      "includePromotedContent": false,
      "withClientEventToken": false,
      "withBirdwatchNotes": false,
      "withVoice": true,
    };
    if (type == 'media') {
      operation = 'UserVideoTimeline';
      variables = {...gridVariables};
    } else if (type == 'photos') {
      operation = 'UserMedia';
      variables = {...gridVariables};
    } else if (includeReplies) {
      operation = 'UserRepliesTimeline';
      variables = {
        "userId": id,
        "count": count,
        "includePromotedContent": true,
        "withCommunity": true,
        "withVoice": true,
      };
    } else {
      operation = 'UserOriginalsTimeline';
      variables = {
        "userId": id,
        "count": count,
        "includePromotedContent": true,
        "withQuickPromoteEligibilityTweetFields": true,
        "withVoice": true,
      };
    }
    if (cursor != null) {
      variables['cursor'] = cursor;
    }

    final response = await _requestGraphql(
      operation,
      variables: variables,
      features: _timelineFeatures,
      fieldToggles: _timelineFieldToggles,
    );

    // Pinned tweets only belong on the first page of the posts/replies tabs;
    // the video and photo grids have no pinned slot.
    final showPinnedTweet =
        cursor == null && type != 'media' && type != 'photos';
    return parseChainsOnIsolate(
      response.body,
      conversationless: true,
      tweetIndicator: 'tweet',
      pinnedTweets: pinnedTweets,
      showPinnedTweet: showPinnedTweet,
      getTweetsCounter: getTweetsCounter,
      incrementTweetsCounter: incrementTweetsCounter,
      resetTweetsCounter: resetTweetsCounter,
      expectedRoot: graphQlEndpoints[operation]!.expectedRoot,
    );
  }

  static Future<Map<String, dynamic>> getBroadcastDetails(String key) async {
    final response = await _twitterApi.client.get(
      Uri.https('twitter.com', '/i/api/1.1/live_video_stream/status/$key'),
    );

    final decoded = json.decode(response.body);
    if (decoded is! Map<String, dynamic>) {
      // A non-object 200 is a shape change, not a usable payload.
      throw HttpException(response);
    }
    return decoded;
  }
}
