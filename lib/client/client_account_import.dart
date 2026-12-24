part of 'accounts.dart';

class AccountImportResult {
  final int imported;
  final int replaced;
  final int kept;

  const AccountImportResult({
    required this.imported,
    required this.replaced,
    required this.kept,
  });

  int get total => imported + replaced + kept;

  /// Accounts the restore actually wrote: new rows plus rows whose session was
  /// replaced. A kept row is unchanged, so it must not read as "restored".
  int get restored => imported + replaced;
}

/// Merges accounts read from a vault into the database.
///
/// An account that already exists keeps its current session unless
/// [replaceExisting] is true. Its stable local id is always preserved, so the
/// likes saved while it was logged in stay attached. The backup's preferred
/// account becomes active afterwards, which resets the feeds on an explicit
/// restore.
Future<AccountImportResult> importAccounts(
  List<Account> accounts, {
  bool replaceExisting = false,
}) => _serialized(() async {
  final unique = <String, Account>{};
  for (final account in accounts) {
    final handle = _handleKey(account.screenName);
    if (handle == null) continue;
    final numericId = _numericUserId(account.userId);
    final key = numericId == null ? 'h:$handle' : 'u:$numericId';
    final previous = unique[key];
    if (previous != null) {
      if (_handleKey(previous.screenName) != handle ||
          previous.localId != account.localId ||
          previous.id != account.id) {
        throw StateError(
          'The backup contains conflicting rows for one account identity',
        );
      }
      continue;
    }
    unique[key] = account;
  }
  if (unique.isEmpty) {
    return const AccountImportResult(imported: 0, replaced: 0, kept: 0);
  }

  var imported = 0;
  var replaced = 0;
  var kept = 0;
  final database = await Repository.writable();
  final preferred = await database.transaction((txn) async {
    final existing = (await txn.query(tableAccounts))
        .map(Account.fromMap)
        .toList();
    final usedLocalIds = existing.map((row) => row.localId).toSet();

    for (final account in unique.values) {
      final numericId = _numericUserId(account.userId);
      final matches = _identityMatches(
        existing,
        account.id,
        account.screenName,
        numericId,
      );
      if (matches.isNotEmpty) {
        final match = matches.single;
        if (!replaceExisting) {
          kept++;
          continue;
        }
        var localId = match.localId;
        if (localId.isEmpty || localId == match.id) localId = const Uuid().v4();
        if (existing.any(
          (row) => row.id != match.id && row.localId == localId,
        )) {
          throw StateError(
            'The matching account owner is also used by another row',
          );
        }
        await txn.delete(tableAccounts, where: 'id = ?', whereArgs: [match.id]);
        await txn.insert(
          tableAccounts,
          Account(
            id: account.id,
            authHeader: await _sessionCrypto.encrypt(
              account.authHeader.toString(),
            ),
            screenName: account.screenName,
            userId: numericId ?? match.userId,
            localId: localId,
            isActive: match.isActive,
          ).toMap(),
        );
        existing.remove(match);
        existing.add(
          Account(
            id: account.id,
            authHeader: '',
            screenName: account.screenName,
            userId: numericId ?? match.userId,
            localId: localId,
            isActive: match.isActive,
          ),
        );
        replaced++;
        continue;
      }

      var localId = account.localId;
      if (localId.isEmpty || usedLocalIds.contains(localId)) {
        localId = const Uuid().v4();
      }
      usedLocalIds.add(localId);
      await txn.insert(
        tableAccounts,
        Account(
          id: account.id,
          authHeader: await _sessionCrypto.encrypt(
            account.authHeader.toString(),
          ),
          screenName: account.screenName,
          userId: numericId,
          localId: localId,
        ).toMap(),
      );
      existing.add(
        Account(
          id: account.id,
          authHeader: '',
          screenName: account.screenName,
          userId: numericId,
          localId: localId,
        ),
      );
      imported++;
    }

    final selected = unique.values.firstWhere(
      (account) => account.isActive,
      orElse: () => unique.values.first,
    );
    final numericId = _numericUserId(selected.userId);
    List<Account> candidates;
    if (numericId != null) {
      candidates = existing
          .where((account) => _numericUserId(account.userId) == numericId)
          .toList();
    } else {
      candidates = existing
          .where(
            (account) =>
                account.id == selected.id ||
                _handleKey(account.screenName) ==
                    _handleKey(selected.screenName),
          )
          .toList();
    }
    if (candidates.length > 1) {
      throw StateError('The restored preferred account is ambiguous');
    }
    final target = candidates.firstOrNull;
    if (target == null) return null;
    await txn.update(tableAccounts, {'is_active': 0}, where: 'is_active = 1');
    await txn.update(
      tableAccounts,
      {'is_active': 1},
      where: 'id = ?',
      whereArgs: [target.id],
    );
    return _activeRowFrom(txn, target.id);
  });
  _publishActive(preferred, bumpRevision: true);
  return AccountImportResult(
    imported: imported,
    replaced: replaced,
    kept: kept,
  );
});
