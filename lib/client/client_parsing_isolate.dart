part of 'client.dart';

/// Which parser [parseOffThread] should run. An enum instead of a callback:
/// only top-level references travel to another isolate.
enum ParseJob { tweetDetail, profile, follows, search, searchUsers, bookmarks }

enum _ParseMode { offThread, chains }

class _ParseRequest {
  const _ParseRequest({
    required this.mode,
    required this.body,
    this.job,
    this.extra,
    this.expectedRoot = const [],
    this.conversationless = false,
    this.tweetIndicator = 'tweet',
    this.pinnedTweets = const [],
    this.showPinnedTweet = false,
    this.workerSendPort,
  });

  final _ParseMode mode;
  final String body;
  final ParseJob? job;
  final String? extra;
  final List<String> expectedRoot;
  final bool conversationless;
  final String tweetIndicator;
  final List<String> pinnedTweets;
  final bool showPinnedTweet;
  final SendPort? workerSendPort;
}

/// A parse that never comes back must not leave an isolate behind. Unlike
/// `Isolate.run().timeout`, this owns the isolate handle and kills it on expiry.
const _parseTimeout = Duration(seconds: 30);

Future<Object> _parseRequest(_ParseRequest request) async {
  await L10n.load(const Locale('en'));
  final uri = request.extra ?? '';
  final json = _decodeGraphqlBody(request.body, uri: uri);

  if (request.mode == _ParseMode.chains) {
    _validateGraphqlRoot(json, expectedRoot: request.expectedRoot, uri: uri);
    return request.conversationless
        ? createUnconversationedChains(
            json,
            request.tweetIndicator,
            request.pinnedTweets,
            request.showPinnedTweet,
          )
        : createTimelineChains(
            json,
            request.tweetIndicator,
            request.pinnedTweets,
            request.showPinnedTweet,
          );
  }

  switch (request.job) {
    case ParseJob.tweetDetail:
      _validateGraphqlRoot(
        json,
        expectedRoot: const [
          'data',
          'threaded_conversation_with_injections_v2',
        ],
        uri: uri,
      );
      return parseTweetDetail(json);
    case ParseJob.profile:
      return parseProfile(json, request.extra!);
    case ParseJob.follows:
      _validateGraphqlRoot(
        json,
        expectedRoot: const ['data', 'user', 'result', 'timeline', 'timeline'],
        uri: uri,
      );
      return parseFollows(json);
    case ParseJob.search:
      _validateGraphqlRoot(
        json,
        expectedRoot: const ['data', 'search_by_raw_query', 'search_timeline'],
        uri: uri,
      );
      return parseSearchTimeline(json, product: request.extra!);
    case ParseJob.searchUsers:
      _validateGraphqlRoot(
        json,
        expectedRoot: const ['data', 'search_by_raw_query', 'search_timeline'],
        uri: uri,
      );
      return parseSearchUsers(json);
    case ParseJob.bookmarks:
      final error = _graphqlErrorIn(json);
      if (error != null) {
        throw TwitterError(code: error.code, message: error.message, uri: uri);
      }
      if (json['data']?['bookmark_timeline_v2'] is Map<String, dynamic>) {
        return parseBookmarkTimeline(json);
      }
      _validateGraphqlRoot(
        json,
        expectedRoot: const ['data', 'bookmark_timeline'],
        uri: uri,
      );
      return parseBookmarkTimeline(json);
    case null:
      throw StateError('A parse request needs a job');
  }
}

void _parseWorker(_ParseRequest request) {
  final send = request.workerSendPort!;
  void sendFailure(Object error, StackTrace stackTrace) {
    if (error is TwitterError) {
      send.send({
        'ok': false,
        'twitterError': {
          'code': error.code,
          'message': error.message,
          'uri': error.uri,
        },
        'stackTrace': stackTrace.toString(),
      });
    } else {
      send.send({
        'ok': false,
        'error': error,
        'stackTrace': stackTrace.toString(),
      });
    }
  }

  runZonedGuarded(() {
    unawaited(
      _parseRequest(request).then(
        (value) => send.send({'ok': true, 'value': value}),
        onError: sendFailure,
      ),
    );
  }, sendFailure);
}

Future<T> _runParseIsolate<T>(_ParseRequest request, Duration timeout) async {
  final port = ReceivePort();
  final completer = Completer<T>();
  Timer? timer;
  late final Isolate isolate;

  void finish(void Function() complete) {
    timer?.cancel();
    if (completer.isCompleted) return;
    port.close();
    complete();
  }

  try {
    isolate = await Isolate.spawn(
      _parseWorker,
      _ParseRequest(
        mode: request.mode,
        body: request.body,
        job: request.job,
        extra: request.extra,
        expectedRoot: request.expectedRoot,
        conversationless: request.conversationless,
        tweetIndicator: request.tweetIndicator,
        pinnedTweets: request.pinnedTweets,
        showPinnedTweet: request.showPinnedTweet,
        workerSendPort: port.sendPort,
      ),
      onError: port.sendPort,
    );
  } catch (error, stackTrace) {
    port.close();
    Error.throwWithStackTrace(error, stackTrace);
  }

  timer = Timer(timeout, () {
    if (completer.isCompleted) return;
    isolate.kill(priority: Isolate.immediate);
    finish(
      () => completer.completeError(
        TimeoutException('Timeline parsing timed out'),
      ),
    );
  });

  port.listen((message) {
    if (message is List && message.length == 2) {
      finish(
        () => completer.completeError(
          StateError('Parse isolate failed: ${message.join('\n')}'),
          StackTrace.current,
        ),
      );
      return;
    }
    if (message is! Map) {
      finish(
        () => completer.completeError(
          StateError('Parse isolate exited without a result'),
        ),
      );
      return;
    }
    timer?.cancel();
    if (message['ok'] == true) {
      finish(() => completer.complete(message['value'] as T));
    } else {
      final twitterError = message['twitterError'];
      final error = twitterError is Map
          ? TwitterError(
              code: twitterError['code'] as int,
              message: twitterError['message'] as String,
              uri: twitterError['uri'] as String,
            )
          : message['error'] ?? StateError('Parse isolate failed');
      final stackTrace = StackTrace.fromString(
        message['stackTrace']?.toString() ?? '',
      );
      finish(() => completer.completeError(error, stackTrace));
    }
  });

  return completer.future;
}

/// Decodes [body] and runs the matching parser on a worker isolate, so pages
/// of a few hundred KB do not block the frame they arrive on. The locale is
/// loaded there too: tombstones and other localized bits are resolved while
/// parsing, and `L10n.current` would trip in a fresh isolate.
Future<T> parseOffThread<T>(
  String body,
  ParseJob job, {
  String? extra,
  Duration parseTimeout = _parseTimeout,
}) async {
  final result = await _runParseIsolate<Object>(
    _ParseRequest(
      mode: _ParseMode.offThread,
      body: body,
      job: job,
      extra: extra,
    ),
    parseTimeout,
  );
  return result as T;
}

/// Decodes and parses one timeline page on a worker isolate: the body runs to
/// hundreds of KB, and the decode plus parse takes tens of milliseconds that
/// would otherwise land as dropped frames when the page arrives mid-scroll.
///
/// The "give up after repeated near-empty pages" counters belong to the feed
/// and cannot cross an isolate boundary, so the rule they drive is applied
/// here, on the calling isolate, once the parse is back.
Future<TweetStatus> parseChainsOnIsolate(
  String body, {
  required bool conversationless,
  required String tweetIndicator,
  required List<String> pinnedTweets,
  required bool showPinnedTweet,
  required int Function() getTweetsCounter,
  required void Function() incrementTweetsCounter,
  void Function()? resetTweetsCounter,
  List<String>? expectedRoot,
  Duration parseTimeout = _parseTimeout,
}) async {
  final root =
      expectedRoot ??
      (conversationless
          ? const ['data', 'user', 'result', 'timeline']
          : const ['data', 'home', 'home_timeline_urt']);
  TweetStatus parse() {
    final result = _decodeGraphqlBody(body, uri: '');
    _validateGraphqlRoot(result, expectedRoot: root, uri: '');
    return conversationless
        ? createUnconversationedChains(
            result,
            tweetIndicator,
            pinnedTweets,
            showPinnedTweet,
          )
        : createTimelineChains(
            result,
            tweetIndicator,
            pinnedTweets,
            showPinnedTweet,
          );
  }

  // A tiny page (an empty one, usually) parses faster than an isolate spawns.
  final status = body.length < 50000
      ? parse()
      : await _runParseIsolate<TweetStatus>(
          _ParseRequest(
            mode: _ParseMode.chains,
            body: body,
            expectedRoot: root,
            conversationless: conversationless,
            tweetIndicator: tweetIndicator,
            pinnedTweets: pinnedTweets,
            showPinnedTweet: showPinnedTweet,
          ),
          parseTimeout,
        );

  if (status.chains.length >= 5) {
    // A healthy page resets the count. Without this the counter only ever grew:
    // after six near-empty pages it stayed above the threshold forever, and the
    // feed could never page again until its widget was rebuilt — even once X
    // went back to serving full pages.
    resetTweetsCounter?.call();
    return status;
  }

  incrementTweetsCounter();
  if (getTweetsCounter() > 5) {
    return TweetStatus(
      chains: status.chains,
      cursorBottom: null,
      cursorTop: status.cursorTop,
    );
  }
  return status;
}
