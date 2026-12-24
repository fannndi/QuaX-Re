part of 'accounts.dart';

/// Bumped whenever the preferred account actually changes, so feeds reload
/// against the new account without knowing the settings screen exists. A
/// re-selection of the current account leaves it untouched: there is nothing
/// to reload.
final ValueNotifier<int> accountsRevision = ValueNotifier<int>(0);

/// The account the app talks to, kept in memory (id + handle) so the app bar
/// and the per-account feed state (scroll positions) can use it without a
/// database read per frame. Loaded once at startup, updated on every switch.
class ActiveAccount {
  final String id;
  final String? screenName;
  // The numeric X user id, when a login page or profile request has filled it
  // in. The Likes endpoint needs it; it is not the ct0 token [id] holds.
  final String? userId;
  // The stable owner key local likes (and future per-account data) use.
  final String localId;
  final bool sessionExpired;

  const ActiveAccount({
    required this.id,
    this.screenName,
    this.userId,
    String? localId,
    this.sessionExpired = false,
  }) : localId = localId ?? id;

  String? get handle =>
      screenName == null || screenName!.isEmpty ? null : screenName;
}

final ValueNotifier<ActiveAccount?> activeAccount =
    ValueNotifier<ActiveAccount?>(null);

const _sessionCrypto = SessionCrypto();
Future<void> _accountMutationQueue = Future<void>.value();

/// One FIFO for every operation that can change account identity or the active
/// flag. The queue is process-wide: two screens (or a login and a switch) can
/// never commit in one order and publish their in-memory state in another.
Future<T> _serialized<T>(Future<T> Function() action) {
  final result = _accountMutationQueue.then((_) => action());
  _accountMutationQueue = result.then<void>(
    (_) {},
    onError: (Object _, StackTrace _) {},
  );
  return result;
}

String? _numericUserId(String? value) =>
    value != null && RegExp(r'^\d+$').hasMatch(value) ? value : null;

String? _handleKey(String? value) {
  final handle = value?.trim().replaceFirst(RegExp(r'^@'), '');
  return handle == null || handle.isEmpty ? null : handle.toLowerCase();
}

Future<List<Map<String, Object?>>> _accountRows() => Repository.read(
  (db) => db.query(
    tableAccounts,
    orderBy: 'is_active DESC, screen_name COLLATE NOCASE',
  ),
);

Future<List<Account>> _readAccounts({bool decryptHeaders = true}) async {
  final rows = await _accountRows();
  if (!decryptHeaders) return rows.map(Account.fromMap).toList();

  final accounts = <Account>[];
  final legacyRows = <({String id, String plaintext})>[];
  for (final row in rows) {
    final raw = row['auth_header'];
    var header = raw;
    if (raw is String) {
      try {
        header = await _sessionCrypto.decryptStored(raw);
      } on Object {
        // One row that cannot be decrypted (the Keystore key is lost after a
        // backup restore) must not take every other login down with it: keep
        // the row headerless and flag it as a rejected session so the account
        // sheet offers a re-login instead of the whole read failing.
        accounts.add(
          Account.fromMap({
            ...row,
            'auth_header': null,
            columnLastAuthErrorAt: DateTime.now().toIso8601String(),
          }),
        );
        continue;
      }
      if (!SessionCrypto.isEncrypted(raw)) {
        legacyRows.add((id: row['id'] as String, plaintext: raw));
      }
    }
    accounts.add(Account.fromMap({...row, 'auth_header': header}));
  }

  if (legacyRows.isNotEmpty) {
    final upgrades = <({String id, String plaintext, String encrypted})>[];
    for (final legacy in legacyRows) {
      try {
        upgrades.add((
          id: legacy.id,
          plaintext: legacy.plaintext,
          encrypted: await _sessionCrypto.encrypt(legacy.plaintext),
        ));
      } catch (_) {
        // Reading an older install must still work if Keystore is unavailable.
      }
    }

    if (upgrades.isNotEmpty) {
      try {
        final database = await Repository.writable();
        for (final upgrade in upgrades) {
          await database.update(
            tableAccounts,
            {'auth_header': upgrade.encrypted},
            where: 'id = ? AND auth_header = ?',
            whereArgs: [upgrade.id, upgrade.plaintext],
          );
        }
      } catch (_) {
        // The compare-and-swap update is opportunistic, never a read dependency.
      }
    }
  }
  return accounts;
}

Future<List<Account>> getAccounts({bool decryptHeaders = true}) =>
    _readAccounts(decryptHeaders: decryptHeaders);

/// The account the app prefers for every request, or null when none is set
/// (the health-aware selector then decides alone).
Future<Account?> getActiveAccount() async {
  final accounts = await getAccounts();
  for (final account in accounts) {
    if (account.isActive) return account;
  }
  return null;
}
