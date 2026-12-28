import 'dart:async';
import 'dart:convert';

import 'package:quax/client/browser_fingerprint.dart';
import 'package:quax/client/http_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One read-only GraphQL contract. The defaults below are a fallback seed; the
/// controller refreshes them from the live x-web bundles at startup and keeps
/// the effective map served by [graphQlEndpoints].
class GraphQlEndpoint {
  const GraphQlEndpoint({
    required this.operation,
    required this.method,
    required this.queryId,
    required this.expectedRoot,
  });

  final String operation;
  final String method;
  final String queryId;
  final List<String> expectedRoot;

  String get path => '/i/api/graphql/$queryId/$operation';

  Uri uri({Map<String, dynamic>? variables, Map<String, String>? query}) =>
      Uri.https('x.com', path, {
        if (variables != null) 'variables': jsonEncode(variables),
        ...?query,
      });

  GraphQlEndpoint copyWith({String? queryId}) => GraphQlEndpoint(
    operation: operation,
    method: method,
    queryId: queryId ?? this.queryId,
    expectedRoot: expectedRoot,
  );
}

const defaultGraphQlEndpoints = <String, GraphQlEndpoint>{
  'HomeTimeline': GraphQlEndpoint(
    operation: 'HomeTimeline',
    method: 'GET',
    queryId: '2c6tmlXp4P7qsDigv9x-cQ',
    expectedRoot: ['data', 'home', 'home_timeline_urt'],
  ),
  'HomeLatestTimeline': GraphQlEndpoint(
    operation: 'HomeLatestTimelineQuery',
    method: 'GET',
    queryId: 'npRVtzkWXZcJd8ynGJ61-A',
    // Newer responses nest it under home_latest_timeline; older fixtures keep
    // it directly under home, and the parser accepts either shape.
    expectedRoot: ['data', 'home'],
  ),
  'UserByRestId': GraphQlEndpoint(
    operation: 'UserByRestId',
    method: 'GET',
    queryId: 'mxaYWwt52eAb6OAzYHMVzg',
    expectedRoot: ['data', 'user', 'result'],
  ),
  'UserByScreenName': GraphQlEndpoint(
    operation: 'UserByScreenName',
    method: 'GET',
    queryId: 'AMIBMjtxEEATh4z8V9GtRg',
    expectedRoot: ['data', 'user', 'result'],
  ),
  'Following': GraphQlEndpoint(
    operation: 'Following',
    method: 'GET',
    queryId: 'eDqlbOS46zda8jDT8dEQ_Q',
    expectedRoot: ['data', 'user', 'result', 'timeline', 'timeline'],
  ),
  'Followers': GraphQlEndpoint(
    operation: 'Followers',
    method: 'GET',
    queryId: 'Xe3y9_ndZ9-RtWz8zd_wpg',
    expectedRoot: ['data', 'user', 'result', 'timeline', 'timeline'],
  ),
  'TweetDetail': GraphQlEndpoint(
    operation: 'TweetDetail',
    method: 'GET',
    queryId: 'dQDdKtt882nl-Km98FJGSQ',
    expectedRoot: ['data', 'threaded_conversation_with_injections_v2'],
  ),
  'SearchTimeline': GraphQlEndpoint(
    operation: 'SearchTimeline',
    method: 'GET',
    queryId: 'vLHjqbDv7TPFMBkIIO1nOA',
    expectedRoot: ['data', 'search_by_raw_query', 'search_timeline'],
  ),
  'Likes': GraphQlEndpoint(
    operation: 'Likes',
    method: 'GET',
    queryId: 'ZjyvI1V9gajq5eclHCObzA',
    expectedRoot: ['data', 'user', 'result'],
  ),
  'Bookmarks': GraphQlEndpoint(
    operation: 'Bookmarks',
    method: 'GET',
    queryId: 'fjf5b5Lu82lYMSBRhppK2g',
    expectedRoot: ['data', 'bookmark_timeline_v2'],
  ),
  'UserVideoTimeline': GraphQlEndpoint(
    operation: 'UserVideoTimeline',
    method: 'GET',
    queryId: '1UmMb8X-BFHS98GG6DyRsQ',
    expectedRoot: ['data', 'user', 'result'],
  ),
  'UserMedia': GraphQlEndpoint(
    operation: 'UserMedia',
    method: 'GET',
    queryId: 'QWOimofaocjeRda7Tm5pNA',
    expectedRoot: ['data', 'user', 'result'],
  ),
  'UserRepliesTimeline': GraphQlEndpoint(
    operation: 'UserRepliesTimeline',
    method: 'GET',
    queryId: 'fpl-c0_APDI3nZ1CeeBMbg',
    expectedRoot: ['data', 'user', 'result'],
  ),
  'UserOriginalsTimeline': GraphQlEndpoint(
    operation: 'UserOriginalsTimeline',
    method: 'GET',
    queryId: 'ZFKu1DFS63hgrkLzR3Hsdw',
    expectedRoot: ['data', 'user', 'result'],
  ),
};

/// Effective registry: bundled defaults plus any persisted x-web overrides.
Map<String, GraphQlEndpoint> get graphQlEndpoints =>
    XWebController.instance.endpoints;

typedef XWebFetchResult = ({int statusCode, String body});
typedef XWebFetcher = Future<XWebFetchResult> Function(Uri uri);

class XWebOperationDefinition {
  const XWebOperationDefinition({
    required this.name,
    required this.queryId,
    required this.providedVariableKeys,
  });

  final String name;
  final String queryId;
  final List<String> providedVariableKeys;
}

/// Owns the live X web endpoint registry and its freshness check.
///
/// On launch the persisted overrides are restored synchronously from local
/// preferences, then a background check walks x.com/home -> entry bundle ->
/// startup-dynamic bundle -> home route chunk and extracts the current query
/// ids and Relay provided variables for For You / Following. A failed or
/// changed x-web deploy is non-fatal: the last known-good endpoints stay.
class XWebController {
  XWebController({this.fetcher});

  static final XWebController instance = XWebController();

  static const _prefsKey = 'xweb.controller.v1';
  static const _homePage = 'https://x.com/home';
  static const _maxAge = Duration(hours:12);
  static const _refreshTimeout = Duration(seconds:8);
  static const _managedOperations = {'HomeTimeline', 'HomeLatestTimelineQuery'};

  static const Map<String, bool> defaultHomeProvidedVariables = {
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

  XWebFetcher? fetcher;
  final Map<String, String> _queryIdOverrides = {};
  List<String>? _providedVariableKeys;
  DateTime? _checkedAt;
  DateTime? _lastAttemptAt;
  Future<bool>? _inFlightRefresh;

  Map<String, GraphQlEndpoint> get endpoints {
    if (_queryIdOverrides.isEmpty) return defaultGraphQlEndpoints;
    return {
      for (final entry in defaultGraphQlEndpoints.entries)
        entry.key: _queryIdOverrides.containsKey(entry.key)
            ? entry.value.copyWith(queryId: _queryIdOverrides[entry.key])
            : entry.value,
    };
  }

  bool supportsOperation(String operation) =>
      _managedOperations.contains(operation);

  /// The Relay `providedVariables` the current home persisted queries require.
  /// Known flags keep their curated values; a newly discovered key defaults to
  /// true so a deploy that adds one cannot trigger a 422 again.
  Map<String, dynamic> homeProvidedVariables() {
    final keys = _providedVariableKeys;
    if (keys == null || keys.isEmpty) {
      return Map<String, dynamic>.of(defaultHomeProvidedVariables);
    }
    return {
      for (final key in keys) key: defaultHomeProvidedVariables[key] ?? true,
    };
  }

  Future<void> restore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw == null) return;
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) _applyState(decoded);
    } catch (_) {
      // Corrupt or unavailable preferences fall back to the bundled seeds.
    }
  }

  void _applyState(Map<String, dynamic> state) {
    final ids = state['queryIds'];
    if (ids is Map) {
      for (final entry in ids.entries) {
        final key = entry.key;
        final id = entry.value;
        final endpoint = defaultGraphQlEndpoints[key];
        if (key is! String ||
            id is! String ||
            id.isEmpty ||
            endpoint == null ||
            !supportsOperation(endpoint.operation)) {
          continue;
        }
        _queryIdOverrides[key] = id;
      }
    }
    final keys = state['providedVariables'];
    if (keys is List && keys.isNotEmpty && keys.every((key) => key is String)) {
      _providedVariableKeys = keys.cast<String>();
    }
    final checkedAt = state['checkedAt'];
    if (checkedAt is int) {
      _checkedAt = DateTime.fromMillisecondsSinceEpoch(checkedAt);
    }
  }

  /// Restores persisted overrides and checks x-web if [force] is false only
  /// when the last successful check is older than [maxAge].
  Future<bool> refreshIfDue({bool force = false, Duration maxAge = _maxAge}) async {
    await restore();
    if (!force &&
        _checkedAt != null &&
        DateTime.now().difference(_checkedAt!) < maxAge) {
      return false;
    }
    return refreshNow(force: force);
  }

  /// Fetches the live x-web home bundles and applies any rotated operation ids.
  /// Returns true when an endpoint or provided-variable contract changed.
  Future<bool> refreshNow({bool force = false}) {
    final running = _inFlightRefresh;
    if (running != null) return running;
    final now = DateTime.now();
    if (!force &&
        _lastAttemptAt != null &&
        now.difference(_lastAttemptAt!) < const Duration(minutes: 5)) {
      return Future.value(false);
    }
    _lastAttemptAt = now;
    late final Future<bool> future;
    future = _refresh().whenComplete(() {
      if (identical(_inFlightRefresh, future)) _inFlightRefresh = null;
    });
    _inFlightRefresh = future;
    return future;
  }

  Future<bool> _refresh() async {
    try {
      final fetch = fetcher ?? _defaultFetch;
      final home = await fetch(Uri.parse(_homePage));
      if (home.statusCode != 200) return false;
      final entryUrl = parseEntryScriptUrl(home.body);
      if (entryUrl == null) return false;
      final entry = await fetch(Uri.parse(entryUrl));
      if (entry.statusCode != 200) return false;
      final dynamicUrl = parseStartupDynamicUrl(
        entry.body,
        Uri.parse(entryUrl),
      );
      if (dynamicUrl == null) return false;
      final dynamicBundle = await fetch(Uri.parse(dynamicUrl));
      if (dynamicBundle.statusCode != 200) return false;
      final chunkUrl = parseHomeChunkUrl(
        dynamicBundle.body,
        Uri.parse(dynamicUrl),
      );
      if (chunkUrl == null) return false;
      final chunk = await fetch(Uri.parse(chunkUrl));
      if (chunk.statusCode != 200) return false;
      final definitions = parseOperationDefinitions(chunk.body);
      if (!definitions.values.any(
        (definition) => supportsOperation(definition.name),
      )) {
        return false;
      }
      final changed = _applyDefinitions(definitions);
      _checkedAt = DateTime.now();
      await _persist();
      return changed;
    } catch (_) {
      return false;
    }
  }

  bool _applyDefinitions(Map<String, XWebOperationDefinition> definitions) {
    var changed = false;
    for (final entry in defaultGraphQlEndpoints.entries) {
      final operation = entry.value.operation;
      if (!supportsOperation(operation)) continue;
      final live = definitions[operation];
      if (live == null) continue;
      final currentId = endpoints[entry.key]!.queryId;
      if (currentId != live.queryId) {
        if (live.queryId == entry.value.queryId) {
          _queryIdOverrides.remove(entry.key);
        } else {
          _queryIdOverrides[entry.key] = live.queryId;
        }
        changed = true;
      }
      final currentKeys =
          _providedVariableKeys ?? defaultHomeProvidedVariables.keys.toList();
      if (!_sameStrings(currentKeys, live.providedVariableKeys)) {
        _providedVariableKeys = List.of(live.providedVariableKeys);
        changed = true;
      }
    }
    return changed;
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _prefsKey,
        jsonEncode({
          'checkedAt': (_checkedAt ?? DateTime.now()).millisecondsSinceEpoch,
          'queryIds': _queryIdOverrides,
          if (_providedVariableKeys != null)
            'providedVariables': _providedVariableKeys,
        }),
      );
    } catch (_) {
      // Persistence is best effort; this run still has the fresh endpoints.
    }
  }

  Future<XWebFetchResult> _defaultFetch(Uri uri) => quaxHttpClient
      .readWithStatus(
        uri,
        headers: const {
          'user-agent': browserUserAgent,
          'accept': '*/*',
          'accept-language': 'en',
          'referer': 'https://x.com/',
        },
      )
      .timeout(_refreshTimeout);

  static final _entryAbsolute = RegExp(
    r'https://abs\.twimg\.com/x-web/x-web/entry-client[A-Za-z0-9._-]+\.js',
  );
  static final _entryRelative = RegExp(
    r'''["'`]([^"'`\s<>]*entry-client[A-Za-z0-9._-]*\.js)["'`]''',
  );
  static final _startupDynamic = RegExp(
    r'''["'`]([^"'`\s<>]*startup-dynamic[A-Za-z0-9._-]*\.js)["'`]''',
  );
  static final _homePath = RegExp(r'''path:\s*[`"']/home[^`"']*[`"']''');
  static final _homeComponent = RegExp(
    r'''component:\s*[\w$]+\(\s*([\w$]+)\s*,\s*[`"']component[`"']\s*\)''',
  );
  static final _lazyImport = RegExp(
    r'''import\(\s*[`"']([^`"']+\.js)[`"']\s*\)''',
  );
  static final _operationParams = RegExp(
    r'''params:\{\s*id:\s*[`"']([\w-]{10,40})[`"']\s*,\s*metadata:\s*\{\s*\}\s*,\s*name:\s*[`"']([\w$]+)[`"']\s*,\s*operationKind:\s*[`"']query[`"']\s*,\s*text:\s*null\s*,\s*providedVariables:\s*\{([^}]*)\}''',
  );
  static final _pvKey = RegExp(r'([A-Za-z_$][\w$]*)\s*:');

  static String? parseEntryScriptUrl(String html) {
    final absolute = _entryAbsolute.firstMatch(html);
    if (absolute != null) return absolute.group(0);
    final relative = _entryRelative.firstMatch(html);
    if (relative == null) return null;
    return Uri.parse(_homePage).resolve(relative.group(1)!).toString();
  }

  static String? parseStartupDynamicUrl(String entryJs, Uri entryUri) {
    final match = _startupDynamic.firstMatch(entryJs);
    if (match == null) return null;
    return entryUri.resolve(match.group(1)!).toString();
  }

  static String? parseHomeChunkUrl(String dynamicJs, Uri dynamicUri) {
    for (final route in _homePath.allMatches(dynamicJs)) {
      final end = route.end + 4000 < dynamicJs.length
          ? route.end + 4000
          : dynamicJs.length;
      final component = _homeComponent.firstMatch(
        dynamicJs.substring(route.end, end),
      );
      if (component == null) continue;
      final variable = RegExp.escape(component.group(1)!);
      final definition = RegExp(
        '(?:^|[,;]\\s*)$variable\\s*=\\s*\\(\\)\\s*=>',
      ).firstMatch(dynamicJs);
      if (definition == null) continue;
      final regionEnd = definition.start + 600 < dynamicJs.length
          ? definition.start + 600
          : dynamicJs.length;
      final importMatch = _lazyImport.firstMatch(
        dynamicJs.substring(definition.start, regionEnd),
      );
      if (importMatch == null) continue;
      return dynamicUri.resolve(importMatch.group(1)!).toString();
    }
    return null;
  }

  static Map<String, XWebOperationDefinition> parseOperationDefinitions(
    String chunkJs,
  ) {
    final result = <String, XWebOperationDefinition>{};
    for (final match in _operationParams.allMatches(chunkJs)) {
      final name = match.group(2)!;
      final keys = _pvKey
          .allMatches(match.group(3)!)
          .map((key) => key.group(1)!)
          .toList();
      result[name] = XWebOperationDefinition(
        name: name,
        queryId: match.group(1)!,
        providedVariableKeys: keys,
      );
    }
    return result;
  }

  /// Clears in-memory state so tests can exercise a fresh controller without
  /// leaking overrides or throttling between cases.
  void debugReset() {
    _queryIdOverrides.clear();
    _providedVariableKeys = null;
    _checkedAt = null;
    _lastAttemptAt = null;
    _inFlightRefresh = null;
  }

  static bool _sameStrings(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
