part of 'repository.dart';

const String _defaultDatabaseName = 'quax.db';

/// The open database path. A test file points this at a unique name so the
/// concurrently-run database suites do not delete each other's file.
@visibleForTesting
String databaseName = _defaultDatabaseName;

/// Icon written by migrations 16 and 20 for group rows created before v2.15.0.
const String defaultGroupIcon = '{"pack":"custom","key":"rss_feed"}';

const String tableFeedGroupChunk = 'feed_group_chunk';
const String tableFeedGroupCursor = 'feed_group_cursor';

const String tableSavedTweet = 'saved_tweet';
const String tableSavedTweetFolder = 'saved_tweet_folder';
const String tableLikedTweet = 'liked_tweet';
const String tableAccountLike = 'account_like';
const String tableSearchSubscription = 'search_subscription';
const String tableSearchSubscriptionGroupMember =
    'search_subscription_group_member';
const String tableSubscription = 'subscription';
const String tableSubscriptionGroup = 'subscription_group';
const String tableSubscriptionGroupMember = 'subscription_group_member';

const String tableAccounts = 'accounts';

/// Column names shared between the schema and the migrations, so a typo cannot
/// produce a second spelling of the same column. SQLite compares identifiers
/// case-insensitively, so a misspelt name still works until a query uses a
/// different one.
const String columnSavedAt = 'saved_at';
const String columnLikedAt = 'liked_at';
const String columnAccountLocalId = 'account_local_id';
const String columnTweetId = 'tweet_id';
const String columnLocalId = 'local_id';
const String columnLastAuthErrorAt = 'last_auth_error_at';
const String columnAvatarUrl = 'avatar_url';
const String columnDisplayName = 'display_name';
const String columnProfileFetchedAt = 'profile_fetched_at';

/// Creates each index only when its table exists: a restored or partially
/// upgraded database may be missing a table an earlier step should have made.
Future<void> _createIndexesIfTableExists(
  DatabaseExecutor db,
  List<(String, String, String)> specs,
) async {
  for (final (index, table, columns) in specs) {
    final exists = await db.rawQuery(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
      [table],
    );
    if (exists.isEmpty) continue;
    await db.execute('CREATE INDEX IF NOT EXISTS $index ON $table ($columns)');
  }
}

/// Backfills `saved_tweet.user_id` from the stored tweet JSON.
///
/// A restored or hand-edited database can carry JSON that is not a tweet
/// object (a list, a truncated string). One throw here rolls back the whole
/// upgrade and leaves the app unable to start, so a bad row is skipped instead
/// of taking the migration down with it.
@visibleForTesting
Future<void> backfillSavedTweetUserIds(DatabaseExecutor db) async {
  final tweets = await db.query(tableSavedTweet, columns: ['id', 'content']);
  final batch = db.batch();

  for (final tweet in tweets) {
    final content = tweet['content'] as String?;
    if (content == null) continue;

    try {
      final decodedTweet = jsonDecode(content);
      if (decodedTweet is! Map) continue;
      final user = decodedTweet['user'];
      if (user is! Map) continue;
      final userId = user['id_str'] as String?;
      if (userId != null) {
        batch.update(
          tableSavedTweet,
          {'user_id': userId},
          where: 'id = ?',
          whereArgs: [tweet['id']],
        );
      }
    } catch (_) {
      continue;
    }
  }

  await batch.commit();
}

Future<bool> _tableExists(DatabaseExecutor db, String table) async {
  final rows = await db.rawQuery(
    "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?",
    [table],
  );
  return rows.isNotEmpty;
}

/// Gives every account a stable local id. The account row is keyed by the ct0
/// token, which X mints again on every login; likes and other local data must
/// survive that, so they are attached to this id instead.
@visibleForTesting
Future<void> backfillAccountLocalIds(DatabaseExecutor db) async {
  if (!await _tableExists(db, tableAccounts)) return;

  final accounts = await db.query(
    tableAccounts,
    columns: ['id', columnLocalId],
  );
  final uuid = const Uuid();
  final batch = db.batch();

  for (final account in accounts) {
    if (account[columnLocalId] != null) continue;
    batch.update(
      tableAccounts,
      {columnLocalId: uuid.v4()},
      where: 'id = ?',
      whereArgs: [account['id']],
    );
  }

  await batch.commit();
}

/// Moves the local likes that existed before per-account likes onto one owner.
/// The old schema did not record who liked a tweet, so the active account is
/// the least surprising guess; when no account is active the first row wins.
@visibleForTesting
Future<void> backfillAccountLikes(DatabaseExecutor db) async {
  if (!await _tableExists(db, tableAccounts)) return;
  if (!await _tableExists(db, tableLikedTweet)) return;
  if (!await _tableExists(db, tableAccountLike)) return;

  var owner = await db.query(
    tableAccounts,
    columns: [columnLocalId],
    where: 'is_active = 1',
    limit: 1,
  );
  if (owner.isEmpty || owner.first[columnLocalId] == null) {
    owner = await db.query(
      tableAccounts,
      columns: [columnLocalId],
      orderBy: 'rowid',
      limit: 1,
    );
  }
  final localId = owner.isEmpty ? null : owner.first[columnLocalId] as String?;
  if (localId == null) return;

  await db.rawInsert(
    '''
    INSERT OR IGNORE INTO $tableAccountLike
      ($columnAccountLocalId, $columnTweetId, $columnLikedAt)
    SELECT ?, id,
      CASE
        WHEN $columnLikedAt IS NULL
          THEN strftime('%Y-%m-%dT%H:%M:%fZ', 'now')
        WHEN $columnLikedAt LIKE '____-__-__ __:__:__'
          THEN replace($columnLikedAt, ' ', 'T') || '.000Z'
        ELSE $columnLikedAt
      END
    FROM $tableLikedTweet
  ''',
    [localId],
  );
}

/// Rewrites legacy `CURRENT_TIMESTAMP` values ("YYYY-MM-DD HH:MM:SS") into the
/// ISO-8601 UTC form new likes use. The list sorts these strings as text, and
/// a space sorts before "T", so a legacy like would drop below every newer one
/// made the same day.
@visibleForTesting
Future<void> normalizeLikedAtFormats(DatabaseExecutor db) async {
  if (!await _tableExists(db, tableAccountLike)) return;
  await db.execute(
    'UPDATE $tableAccountLike '
    "SET $columnLikedAt = replace($columnLikedAt, ' ', 'T') || '.000Z' "
    "WHERE $columnLikedAt LIKE '____-__-__ __:__:__'",
  );
}
