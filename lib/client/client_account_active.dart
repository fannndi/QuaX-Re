part of 'accounts.dart';

typedef _ActiveRow = ({
  String id,
  String? screenName,
  String? userId,
  String localId,
  bool sessionExpired,
});

Future<_ActiveRow?> _activeRowFrom(
  DatabaseExecutor database,
  String id,
) async {
  final rows = await database.query(
    tableAccounts,
    columns: ['screen_name', 'user_id', columnLocalId, columnLastAuthErrorAt],
    where: 'id = ?',
    whereArgs: [id],
  );
  if (rows.isEmpty) return null;
  final row = rows.first;
  final localId = await _ensureLocalId(
    database,
    Account(
      id: id,
      authHeader: '',
      screenName: row['screen_name'] as String?,
      userId: row['user_id'] as String?,
      localId: row[columnLocalId] as String?,
    ),
  );
  return (
    id: id,
    screenName: row['screen_name'] as String?,
    userId: _numericUserId(row['user_id'] as String?),
    localId: localId,
    sessionExpired: row[columnLastAuthErrorAt] != null,
  );
}

void _publishActive(_ActiveRow? row, {required bool bumpRevision}) {
  activeAccount.value = row == null
      ? null
      : ActiveAccount(
          id: row.id,
          screenName: row.screenName,
          userId: row.userId,
          localId: row.localId,
          sessionExpired: row.sessionExpired,
        );
  if (bumpRevision) accountsRevision.value++;
}

/// Fills [activeAccount] from the database. Called once during startup, before
/// the app builds: it does not touch [accountsRevision], so the feeds do not
/// reload over a value that was only being restored.
Future<void> loadActiveAccount() => _serialized(() async {
  final accounts = await _readAccounts(decryptHeaders: false);
  var account = accounts.where((candidate) => candidate.isActive).firstOrNull;
  final promote = account == null && accounts.isNotEmpty;
  if (promote) account = accounts.first;

  if (account == null) {
    activeAccount.value = null;
    return;
  }

  _ActiveRow? row;
  if (promote || account.localId.isEmpty || account.localId == account.id) {
    final database = await Repository.writable();
    row = await database.transaction((txn) async {
      if (promote) {
        await txn.update(tableAccounts, {
          'is_active': 0,
        }, where: 'is_active = 1');
        await txn.update(
          tableAccounts,
          {'is_active': 1},
          where: 'id = ?',
          whereArgs: [account!.id],
        );
      }
      return _activeRowFrom(txn, account!.id);
    });
  } else {
    row = (
      id: account.id,
      screenName: account.screenName,
      userId: _numericUserId(account.userId),
      localId: account.localId,
      sessionExpired: account.isSessionExpired,
    );
  }
  _publishActive(row, bumpRevision: false);
});

/// Switches the preferred account. The app then sends every request through it
/// first, falling back to the health logic when it is rate-limited/flagged.
/// Picking the account that is already active is a no-op unless [force] is set
/// (an import has to make sure the database flag agrees even when the in-memory
/// value happens to match).
Future<void> setActiveAccount(String id, {bool force = false}) =>
    _serialized(() => _setActiveAccountLocked(id, force: force));

Future<void> _setActiveAccountLocked(String id, {bool force = false}) async {
  if (!force && activeAccount.value?.id == id) return;

  final database = await Repository.writable();
  final row = await database.transaction((txn) async {
    await txn.update(tableAccounts, {'is_active': 0}, where: 'is_active = 1');
    await txn.update(
      tableAccounts,
      {'is_active': 1},
      where: 'id = ?',
      whereArgs: [id],
    );
    return _activeRowFrom(txn, id);
  });
  // No await between the committed flag and the two publications: listeners of
  // activeAccount must see the new owner when accountsRevision fires.
  _publishActive(row, bumpRevision: true);
}

/// Remembers the account's numeric X id once a request needed it, so the next
/// launch (and the next tab opening) reads it from the database instead of
/// asking X again.
Future<void> setActiveAccountUserId(
  String userId, {
  String? expectedAccountId,
}) => _serialized(() async {
  final active = activeAccount.value;
  if (active == null) return;
  // A profile request can land after the reader switched accounts. Writing the
  // numeric id then would stamp the old login's id onto the new account, which
  // would show an empty Likes tab and mis-map a likes-vault export.
  if (expectedAccountId != null && active.id != expectedAccountId) return;

  final database = await Repository.writable();
  await database.update(
    tableAccounts,
    {'user_id': _numericUserId(userId)},
    where: 'id = ?',
    whereArgs: [active.id],
  );

  // The switch may have landed while the write was in flight; the old id must
  // not overwrite the new login in memory.
  if (activeAccount.value?.id != active.id) return;
  activeAccount.value = ActiveAccount(
    id: active.id,
    screenName: active.screenName,
    userId: _numericUserId(userId),
    localId: active.localId,
    sessionExpired: active.sessionExpired,
  );
});

Future<String> _ensureLocalId(
  DatabaseExecutor database,
  Account account,
) async {
  if (account.localId.isNotEmpty && account.localId != account.id) {
    return account.localId;
  }

  // A row inserted before the column existed, or by a test helper that only
  // supplies the id, gets a real UUID on first use instead of keeping the ct0
  // as its owner key (which would orphan its likes on the next login).
  final localId = const Uuid().v4();
  await database.update(
    tableAccounts,
    {columnLocalId: localId},
    where: 'id = ?',
    whereArgs: [account.id],
  );
  return localId;
}
