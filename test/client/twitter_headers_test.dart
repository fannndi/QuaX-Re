import 'package:flutter_test/flutter_test.dart';
import 'package:quax/client/browser_fingerprint.dart';
import 'package:quax/client/headers.dart';

void main() {
  setUp(TwitterHeaders.resetForTests);

  group('TwitterHeaders.invalidateNow()', () {
    test('Should allow one forced re-derivation, then hold the cooldown', () {
      expect(
        TwitterHeaders.invalidateNow(),
        isTrue,
        reason: 'The first 403 must be able to drop the cached transaction key',
      );
      expect(
        TwitterHeaders.invalidateNow(),
        isFalse,
        reason: 'A permanently broken page must not re-run the chunk walk on '
            'every request inside the cooldown',
      );
    });

    test('Should end the cooldown when reset for the next test', () {
      TwitterHeaders.invalidateNow();
      TwitterHeaders.resetForTests();

      expect(
        TwitterHeaders.invalidateNow(),
        isTrue,
        reason: 'Test isolation relies on resetForTests clearing the forced '
            'invalidation timestamp as well as the cached generator',
      );
    });
  });

  group('TwitterHeaders.invalidateIfStale()', () {
    test('Should be a safe no-op before a generator was ever derived', () {
      expect(TwitterHeaders.invalidateIfStale, returnsNormally,
          reason: 'A 404 before the first successful derivation must not throw');
    });
  });

  group('TwitterHeaders.getXClientTransactionIdHeader()', () {
    test('Should skip derivation when there is no URI', () async {
      expect(
        await TwitterHeaders.getXClientTransactionIdHeader(null),
        isNull,
        reason: 'A request without a URI has no path to sign and must not pay '
            'for a browser derivation',
      );
    });
  });

  group('TwitterHeaders.getHeaders()', () {
    test('Should advertise the user agent Chrome major in client hints', () async {
      final headers = await TwitterHeaders.getHeaders(null, null);
      final major = RegExp(
        r'Chrome/(\d+)',
      ).firstMatch(headers['user-agent']!)!.group(1);

      expect(
        headers['user-agent'],
        browserUserAgent,
        reason: 'The shared fingerprint constant is the single user agent the '
            'app sends',
      );
      expect(
        headers['sec-ch-ua'],
        contains('v="$major"'),
        reason: 'A browser never reports a different Chrome major in sec-ch-ua '
            'than in its user agent; X answers mismatches with 403s',
      );
    });

    test('Should add session headers only when an auth header was supplied', () async {
      final anonymous = await TwitterHeaders.getHeaders(null, null);
      final authenticated = await TwitterHeaders.getHeaders(null, {
        'x-csrf-token': 'token',
      });

      expect(
        anonymous.containsKey('x-twitter-auth-type'),
        isFalse,
        reason: 'Guest requests must not claim an authenticated session',
      );
      expect(
        authenticated['x-twitter-auth-type'],
        'OAuth2Session',
        reason: 'Authenticated requests mirror the web client session marker',
      );
      expect(authenticated['x-csrf-token'], 'token',
          reason: 'The account session headers must be merged into the request');
    });
  });
}
