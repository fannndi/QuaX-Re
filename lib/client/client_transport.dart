part of 'client.dart';

class _QuackerTwitterClient extends TwitterClient {
  static final log = Logger('_QuackerTwitterClient');

  // Identical requests flying at the same time (two tabs refreshing, a soft
  // refresh racing the pager) share one response instead of burning another
  // rate-limit slot.
  static final Map<String, Future<http.Response>> _inflight = {};

  _QuackerTwitterClient()
    : super(consumerKey: '', consumerSecret: '', token: '', secret: '');

  @override
  Future<http.Response> get(
    Uri uri, {
    Map<String, String>? headers,
    Duration? timeout,
  }) => _coalesceGet(uri, headers: headers);

  /// A request that must run as the account the user chose, never as whichever
  /// other login the health selector would rotate to. Likes and Bookmarks are
  /// the two endpoints in this app that X answers per session identity.
  static Future<http.Response> getScoped(
    Uri uri, {
    Map<String, String>? headers,
  }) => _coalesceGet(uri, headers: headers, accountScoped: true);

  static Future<http.Response> _coalesceGet(
    Uri uri, {
    Map<String, String>? headers,
    bool accountScoped = false,
  }) {
    // `timeout` is deliberately unused: a coalesced caller used to get the
    // *first* caller's deadline, so a caller asking for 5s silently waited 30s.
    // Callers that need a shorter bound can wrap the returned future.
    final key = requestCoalescingKey(uri, accountScoped: accountScoped);
    final running = _inflight[key];
    if (running != null) return running;

    late final Future<http.Response> future;
    future = fetch(uri, headers: headers, accountScoped: accountScoped)
        .timeout(_defaultTimeout)
        .then<http.Response>((response) {
          if (response.statusCode >= 200 && response.statusCode < 300) {
            return response;
          } else {
            return Future.error(HttpException(response));
          }
        })
        .whenComplete(() {
          if (identical(_inflight[key], future)) _inflight.remove(key);
        });

    _inflight[key] = future;
    return future;
  }

  /// Authenticated JSON POST for GraphQL operations X serves as POST
  /// (HomeLatestTimeline). Mirrors [get]'s status handling and request
  /// coalescing. Static because `TwitterApi.client` is typed as the
  /// package's AbstractTwitterClient, which has no such helper.
  static Future<http.Response> postJson(
    Uri uri, {
    Map<String, String>? headers,
    required String body,
    bool accountScoped = false,
  }) {
    // Keyed on the method, body and account as well as the URI: a GET whose
    // string form happens to match must never share the response, and neither
    // must the same request after an account switch.
    final key = requestCoalescingKey(
      uri,
      body: body,
      accountScoped: accountScoped,
    );
    final running = _inflight[key];
    if (running != null) return running;

    late final Future<http.Response> future;
    future =
        fetch(uri, headers: headers, body: body, accountScoped: accountScoped)
            .timeout(_defaultTimeout)
            .then<http.Response>((response) {
              if (response.statusCode >= 200 && response.statusCode < 300) {
                return response;
              } else {
                return Future.error(HttpException(response));
              }
            })
            .whenComplete(() {
              if (identical(_inflight[key], future)) _inflight.remove(key);
            });

    _inflight[key] = future;
    return future;
  }

  /// Tries accounts (healthy ones first, then flagged ones as a fallback),
  /// retrying on another account when one returns a 429 (rate-limited for that
  /// endpoint, tracked in memory) or a 401/404 (session or queryId rejected).
  /// Rate limits are per-endpoint, so a 429 on one endpoint never blocks another.
  ///
  /// A real request is always attempted before any error: with accounts, each is
  /// tried; with none, an unauthenticated (guest) request is sent. Errors surface
  /// only from actual responses: [RateLimitedException] when every account was
  /// rate-limited on the endpoint, [NoWorkingAccountException] when they all
  /// returned 401/404 (or their sessions could not be decoded), and
  /// [NoAccountAvailableException] only when there is no account and the guest
  /// request also failed. Network-level failures (socket, timeout, TLS) are
  /// absorbed once per fetch with a short pause, since they never reached X and
  /// are no account's fault; a second one is surfaced as-is.
  ///
  /// [accountScoped] turns off rotation: Likes and Bookmarks are answered per
  /// session identity, so falling back to another login would show one account's
  /// private data under another. If the active account is unusable the request
  /// fails instead.
  static Future<http.Response> fetch(
    Uri uri, {
    Map<String, String>? headers,
    String? body,
    bool accountScoped = false,
  }) async {
    // Capture before the first await: the coalescing key was made from this same
    // in-memory choice, and a switch may update SQLite while getAccounts() runs.
    final requestedScopedAccountId = accountScoped
        ? activeAccount.value?.id
        : null;
    final endpoint = uri.path;
    final now = DateTime.now();
    final accounts = await (debugAccountsReader?.call() ??
        getAccounts(decryptHeaders: false));
    final selector = AccountSelector(
      accounts,
      now,
      isRateLimited: (a) => RateLimitTracker.isLimited(a.id, endpoint, now),
    );
    final active = accountScoped
        ? accounts.firstWhereOrNull(
            (a) => requestedScopedAccountId == null
                ? a.isActive
                : a.id == requestedScopedAccountId,
          )
        : null;
    if (accountScoped && active == null) {
      throw NoAccountAvailableException();
    }
    if (accountScoped &&
        RateLimitTracker.isLimited(active!.id, endpoint, now)) {
      throw RateLimitedException();
    }
    if (accountScoped && active!.isSessionExpired) {
      // A rejected session cannot be retried into working. Answer straight away
      // so the UI can offer a re-login instead of spending a request on a 401.
      throw NoWorkingAccountException();
    }
    final tried = <String>{};
    final terminalResponses = <int, http.Response>{};
    var transportAttempts = 0;
    var networkFailures = 0;
    var retriedTransactionId = false;
    var retriedSession = false;
    Map<String, String>? retryAuthHeader;
    Account? retryAccount;
    Object? lastNetworkError;
    StackTrace? lastNetworkStackTrace;

    while (true) {
      final account =
          retryAccount ??
          (accountScoped
              ? (tried.isEmpty ? active : null)
              : selector.pick(exclude: tried));
      retryAccount = null;
      if (account == null) break;
      tried.add(account.id);

      final authHeader = retryAuthHeader ?? await _decodeAuthHeader(account);
      retryAuthHeader = null;
      if (authHeader == null) {
        // A corrupt or undecryptable row is not a network failure. Exclude it
        // without spending the retry budget or delaying the next healthy login.
        continue;
      }

      transportAttempts++;
      http.Response response;
      try {
        response = await XRegularAccount().fetch(
          uri,
          headers: headers,
          body: body,
          log: log,
          authHeader: authHeader,
        );
      } on Object catch (e, st) {
        lastNetworkError = e;
        lastNetworkStackTrace = st;
        if (++networkFailures >= 2) break;
        await Future<void>.delayed(const Duration(seconds: 1));
        tried.remove(
          account.id,
        ); // the network failed, not the account: it may be retried
        continue;
      }
      final code = response.statusCode;

      if (code < 200 || code >= 300 && kDebugMode) {
        debugPrint('QuaX fetch $code ${uri.path}');
      }

      // X rotates the session cookies (ct0 above all) in responses. Applying
      // them here is what keeps a working login from turning into a 401; a
      // rotated cookie on a 401 is retried once with the merged header instead
      // of burning the account.
      final rotated = rotatedSessionCookies(response.headers);
      if (rotated.isNotEmpty) {
        if (code == 401 && !retriedSession) {
          final merged = await refreshAccountSession(account.id, rotated);
          if (merged != null) {
            retriedSession = true;
            retryAuthHeader = merged;
            tried.remove(account.id);
            retryAccount = account;
            continue;
          }
        } else {
          unawaited(refreshAccountSession(account.id, rotated));
        }
      }

      // A 403 means the transaction-id key is wrong, not that this account is
      // unusable. Drop the cached generator and retry the same account once.
      if (code == 403 &&
          !retriedTransactionId &&
          TwitterHeaders.invalidateNow()) {
        retriedTransactionId = true;
        tried.remove(account.id);
        retryAccount = account;
        continue;
      }

      if (code >= 200 && code < 300) {
        if (response.headers['x-rate-limit-remaining'] == '0') {
          RateLimitTracker.flag(
            account.id,
            endpoint,
            _resetFromHeaders(response),
          );
        } else {
          RateLimitTracker.clear(account.id, endpoint);
        }
        if (!account.isClean) {
          _bestEffortHealthWrite(
            () => recordAccountSuccess(account.id, requestStartedAt: now),
          );
        }
        return response;
      }

      terminalResponses[code] = response;
      if (code == 429) {
        RateLimitTracker.flag(
          account.id,
          endpoint,
          _resetFromHeaders(response),
        );
        continue;
      }
      if (code == 401) {
        TwitterHeaders.invalidateIfStale();
        _bestEffortHealthWrite(() => recordAuthFailure(account.id));
        continue;
      }
      if (code == 404) {
        TwitterHeaders.invalidateIfStale();
        // A 404 is a queryId/route or resource verdict, never an auth verdict:
        // a rotated id and a deleted broadcast both answer 404 with a healthy
        // login, so it must not count against the account's health.
        continue;
      }
      return response; // other errors surfaced immediately
    }

    if (!accountScoped && transportAttempts == 0) {
      // A POST body is private data; no usable account means no request.
      if (body != null) throw NoAccountAvailableException();
      // No account at all (or every row was malformed): still attempt a guest
      // read so we never error before sending one.
      final guest =
          await (debugGuestFetchOverride?.call(
                uri,
                headers: headers,
                log: log,
              ) ??
              fetchUnauthenticated(uri, headers: headers, log: log));
      if (guest.statusCode >= 200 && guest.statusCode < 300) return guest;
      throw NoAccountAvailableException(statusCode: guest.statusCode);
    }

    if (terminalResponses.isNotEmpty) {
      final statuses = terminalResponses.keys;
      if (statuses.every((status) => status == 429)) {
        throw RateLimitedException();
      }
      if (statuses.every((status) => status == 401 || status == 404)) {
        throw NoWorkingAccountException();
      }
      // Mixed terminal failures return a real response, selected by a fixed
      // priority rather than whichever account happened to answer last.
      for (final status in const [401, 404, 429, 403, 400, 500]) {
        final response = terminalResponses[status];
        if (response != null) return response;
      }
      return terminalResponses[statuses.reduce((a, b) => a < b ? a : b)]!;
    }

    if (lastNetworkError != null) {
      Error.throwWithStackTrace(lastNetworkError, lastNetworkStackTrace!);
    }
    // Scoped request with only malformed rows, or no selectable account.
    throw NoWorkingAccountException();
  }

  static Future<Map<String, String>?> _decodeAuthHeader(
    Account account,
  ) async {
    try {
      final stored = account.authHeader;
      if (stored is! String) return null;
      // Accounts are read without decrypting so a request only pays one
      // Keystore round-trip, for the account it is actually about to use.
      final plaintext = await const SessionCrypto().decryptStored(stored);
      final decoded = json.decode(plaintext);
      if (decoded is! Map) return null;
      final header = <String, String>{};
      for (final entry in decoded.entries) {
        if (entry.key is! String || entry.value is! String) return null;
        header[entry.key as String] = entry.value as String;
      }
      return header;
    } on Object {
      return null;
    }
  }

  /// Sends one request as [account] without the health selector: an account
  /// check must report on the login it was asked about, never on whichever
  /// other account would answer.
  static Future<http.Response> fetchAs(
    Uri uri, {
    required Account account,
    Map<String, String>? headers,
    String? body,
  }) async {
    final authHeader = await _decodeAuthHeader(account);
    if (authHeader == null) throw NoWorkingAccountException();
    return XRegularAccount().fetch(
      uri,
      headers: headers,
      body: body,
      log: log,
      authHeader: authHeader,
    );
  }

  static void _bestEffortHealthWrite(Future<void> Function() write) {
    unawaited(
      Future<void>.sync(write)
          .catchError((Object error, StackTrace stackTrace) {
            log.fine('Account health write failed', error, stackTrace);
          }),
    );
  }

  static DateTime _resetFromHeaders(http.Response response) {
    final reset = response.headers['x-rate-limit-reset']; // epoch seconds
    // tryParse: X has sent non-numeric and float-valued resets during incidents,
    // and this runs on the *success* path — an int.parse here would throw away a
    // perfectly good response and the whole page with it.
    final seconds = reset == null ? null : int.tryParse(reset);
    if (seconds != null) {
      return DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    }
    return DateTime.now().add(rateLimitFallback);
  }
}
