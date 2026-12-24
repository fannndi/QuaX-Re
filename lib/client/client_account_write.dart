part of 'accounts.dart';

List<Account> _identityMatches(
  List<Account> existing,
  String id,
  String? screenName,
  String? userId,
) {
  final numericId = _numericUserId(userId);
  if (numericId != null) {
    final byUser = existing
        .where((candidate) => _numericUserId(candidate.userId) == numericId)
        .toList();
    if (byUser.isNotEmpty) return _singleIdentityMatch(byUser);
    final byId = existing.where((candidate) => candidate.id == id).toList();
    if (byId.isEmpty) return const [];

    for (final candidate in byId) {
      final candidateUserId = _numericUserId(candidate.userId);
      if (candidateUserId != null && candidateUserId != numericId) {
        throw StateError(
          'The session token is already assigned to a different numeric user id',
        );
      }
    }
    return byId;
  }

  final byId = existing.where((candidate) => candidate.id == id).toList();
  if (byId.isNotEmpty) return _singleIdentityMatch(byId);
  final handle = _handleKey(screenName);
  if (handle == null) return const [];
  final byHandle = existing
      .where((candidate) => _handleKey(candidate.screenName) == handle)
      .toList();
  return _singleIdentityMatch(byHandle);
}

List<Account> _singleIdentityMatch(List<Account> matches) {
  if (matches.length > 1) {
    throw StateError('Multiple account rows match the same identity');
  }
  return matches;
}

/// Persists a fresh login and replaces any earlier row for the same numeric
/// user id. Only legacy rows without a numeric id may match by handle. X mints
/// a new ct0 on every login and the row is keyed by that token, so re-adding an
/// account used to leave the old row (and its expired session) behind.
///
/// The stable [Account.localId] is carried over: local likes attached to the
/// old row must survive a re-login.
Future<void> saveLoggedInAccount({
  required String id,
  required String screenName,
  String? userId,
  required String authHeader,
}) => _serialized(() async {
  final encryptedHeader = await _sessionCrypto.encrypt(authHeader);
  final numericId = _numericUserId(userId);
  final database = await Repository.writable();
  final saved = await database.transaction((txn) async {
    final existing = (await txn.query(tableAccounts))
        .map(Account.fromMap)
        .toList();
    final matches = _identityMatches(existing, id, screenName, numericId);
    final existingLocalId = matches
        .map((row) => row.localId)
        .firstWhere((value) => value.isNotEmpty, orElse: () => '');
    if (existingLocalId.isNotEmpty &&
        existing.any(
          (row) => !matches.contains(row) && row.localId == existingLocalId,
        )) {
      throw StateError(
        'The matching account owner is also used by another row',
      );
    }
    final localId = existingLocalId.isNotEmpty
        ? existingLocalId
        : const Uuid().v4();
    final wasActive = matches.any((row) => row.isActive);

    for (final match in matches) {
      await txn.delete(tableAccounts, where: 'id = ?', whereArgs: [match.id]);
    }
    await txn.insert(
      tableAccounts,
      Account(
        id: id,
        screenName: screenName,
        userId: numericId,
        localId: localId,
        isActive: wasActive,
        authHeader: encryptedHeader,
      ).toMap(),
    );
    return wasActive ? _activeRowFrom(txn, id) : null;
  });
  if (saved != null) _publishActive(saved, bumpRevision: true);
});

/// Makes sure some account is active: called after a deletion, so an active
/// flag never lingers on an account that no longer exists.
Future<void> promoteFirstAccountIfNoneActive() => _serialized(() async {
  final accounts = await _readAccounts(decryptHeaders: false);
  if (accounts.isEmpty) {
    if (activeAccount.value != null) _publishActive(null, bumpRevision: true);
    return;
  }
  if (accounts.any((account) => account.isActive)) return;
  await _setActiveAccountLocked(accounts.first.id);
});

/// Removes an account together with the local likes owned by it. The owner is
/// read in the same transaction as the deletes, so a concurrent re-login cannot
/// move the row between those two steps.
Future<void> deleteAccountAndLocalLikes(String id) => _serialized(() async {
  final database = await Repository.writable();
  final (wasActive, next) = await database.transaction((txn) async {
    final rows = await txn.query(
      tableAccounts,
      columns: [columnLocalId, 'is_active'],
      where: 'id = ?',
      whereArgs: [id],
    );
    final localId = rows.isEmpty ? null : rows.first[columnLocalId] as String?;
    final active = rows.isNotEmpty && rows.first['is_active'] == 1;
    if (localId != null) {
      await txn.delete(
        tableAccountLike,
        where: '$columnAccountLocalId = ?',
        whereArgs: [localId],
      );
    }
    await txn.delete(tableAccounts, where: 'id = ?', whereArgs: [id]);
    await txn.rawDelete('''
          DELETE FROM $tableLikedTweet
          WHERE id NOT IN (SELECT DISTINCT $columnTweetId FROM $tableAccountLike)
        ''');
    if (!active) return (false, null);
    final replacement = (await txn.query(
      tableAccounts,
      orderBy: 'screen_name COLLATE NOCASE',
      limit: 1,
    )).firstOrNull;
    if (replacement == null) return (true, null);
    await txn.update(tableAccounts, {'is_active': 0}, where: 'is_active = 1');
    await txn.update(
      tableAccounts,
      {'is_active': 1},
      where: 'id = ?',
      whereArgs: [replacement['id']],
    );
    return (true, await _activeRowFrom(txn, replacement['id'] as String));
  });
  if (wasActive) _publishActive(next, bumpRevision: true);
});

/// Records a 401 for this account. A session that X has revoked should not be
/// retried on every request, and the account sheet needs to tell the reader
/// which login needs a fresh sign-in.
Future<void> recordAuthFailure(String id) async {
  final database = await Repository.writable();
  await database.update(
    tableAccounts,
    {columnLastAuthErrorAt: DateTime.now().toIso8601String()},
    where: 'id = ?',
    whereArgs: [id],
  );

  final active = activeAccount.value;
  if (active == null || active.id != id || active.sessionExpired) return;
  activeAccount.value = ActiveAccount(
    id: active.id,
    screenName: active.screenName,
    userId: active.userId,
    localId: active.localId,
    sessionExpired: true,
  );
}

/// Clears the not-found flags after a successful response. When
/// [requestStartedAt] is supplied, the session failure is cleared only if it
/// predates that request; an older in-flight 200 must not erase a newer 401.
/// Returns whether the account row matched the session-clear condition.
Future<bool> recordAccountSuccess(
  String id, {
  DateTime? requestStartedAt,
}) async {
  try {
    return await _recordAccountSuccess(id, requestStartedAt: requestStartedAt);
  } catch (_) {
    // Health writes are best-effort. A failed write did not clear the row, and
    // existing callers fire this Future without awaiting its error.
    return false;
  }
}

Future<bool> _recordAccountSuccess(
  String id, {
  required DateTime? requestStartedAt,
}) async {
  final database = await Repository.writable();
  final bool cleared;
  if (requestStartedAt == null) {
    final changed = await database.update(
      tableAccounts,
      {
        'consecutive_not_found': 0,
        'last_not_found_at': null,
        columnLastAuthErrorAt: null,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    cleared = changed > 0;
  } else {
    await database.update(
      tableAccounts,
      {'consecutive_not_found': 0, 'last_not_found_at': null},
      where: 'id = ?',
      whereArgs: [id],
    );
    final changed = await database.update(
      tableAccounts,
      {columnLastAuthErrorAt: null},
      where:
          'id = ? AND '
          '($columnLastAuthErrorAt IS NULL OR $columnLastAuthErrorAt <= ?)',
      whereArgs: [id, requestStartedAt.toIso8601String()],
    );
    cleared = changed > 0;
  }

  if (!cleared) return false;
  final active = activeAccount.value;
  if (active == null || active.id != id || !active.sessionExpired) return true;
  activeAccount.value = ActiveAccount(
    id: active.id,
    screenName: active.screenName,
    userId: active.userId,
    localId: active.localId,
    sessionExpired: false,
  );
  return true;
}

/// Caches the profile fields the account switcher draws. Called once after a
/// login, and lazily for accounts that predate the columns.
Future<void> updateAccountProfile(
  String id, {
  required String? displayName,
  required String? avatarUrl,
}) async {
  final database = await Repository.writable();
  await database.update(
    tableAccounts,
    {
      columnDisplayName: displayName,
      columnAvatarUrl: avatarUrl,
      columnProfileFetchedAt: DateTime.now().toIso8601String(),
    },
    where: 'id = ?',
    whereArgs: [id],
  );
}
