import 'package:flutter_test/flutter_test.dart';
import 'package:quax/client/accounts.dart';

void main() {
  group('rotatedSessionCookies', () {
    test(
      'Should read rotated session cookies out of a combined set-cookie header',
      () {
        final rotated = rotatedSessionCookies({
          'set-cookie':
              'ct0=abc123; Path=/; Expires=Sat, 21 Nov 2026 00:00:00 GMT, '
              'auth_token=def456; Path=/; Secure; HttpOnly',
        });

        expect(
          rotated['ct0'],
          'abc123',
          reason: 'A rotated csrf token is the cookie that keeps a session alive',
        );
        expect(
          rotated['auth_token'],
          'def456',
          reason: 'The comma inside Expires must not stop the scan',
        );
      },
    );

    test('Should ignore a cookie X is deleting', () {
      final rotated = rotatedSessionCookies({
        'set-cookie': 'ct0=; Max-Age=0; Path=/',
      });

      expect(
        rotated,
        isEmpty,
        reason: 'An empty cookie must never overwrite a working session',
      );
    });

    test('Should ignore responses without a set-cookie header', () {
      expect(
        rotatedSessionCookies({'content-type': 'application/json'}),
        isEmpty,
        reason: 'Most responses rotate nothing; parsing must stay free',
      );
    });
  });

  group('mergeSessionCookies', () {
    test('Should replace a rotated ct0 and keep the csrf header in sync', () {
      final merged = mergeSessionCookies(
        {
          'Cookie': 'auth_token=t1; ct0=old; guest_id=g1',
          'x-csrf-token': 'old',
        },
        {'ct0': 'new'},
      );

      expect(
        merged['Cookie'],
        'auth_token=t1; ct0=new; guest_id=g1',
        reason: 'Untouched cookies keep their order so an unchanged header '
            'compares equal and skips the database write',
      );
      expect(
        merged['x-csrf-token'],
        'new',
        reason: 'X validates the csrf header against ct0',
      );
    });

    test('Should leave the header equal when nothing rotated', () {
      final header = {'Cookie': 'ct0=old', 'x-csrf-token': 'old'};

      final merged = mergeSessionCookies(header, const {});

      expect(
        merged,
        header,
        reason: 'An equal header means no Keystore round-trip and no write',
      );
    });

    test('Should add a cookie the stored header did not carry', () {
      final merged = mergeSessionCookies({'Cookie': 'ct0=old'}, {'att': 'a1'});

      expect(
        merged['Cookie'],
        'ct0=old; att=a1',
        reason: 'A cookie X started sending must be kept for later requests',
      );
    });
  });
}
