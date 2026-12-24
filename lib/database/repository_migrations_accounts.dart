part of 'repository.dart';

/// Schema versions 29-34: drop the retired feed-chunk cache, add the numeric
/// user_id to accounts, indexes on the retained tables, a stable local_id plus
/// per-account likes, and finally the liked_at format normalization.
Map<int, List<Migration>> _accountMigrations() => {
      29: [
        // The chunk cache belonged to the subscription-group feeds, which the
        // navbar no longer reaches: nothing writes or reads either table now.
        // migrate() used to full-scan both of them on every launch to prune
        // rows nothing would ever look at again.
        SqlMigration('DROP TABLE IF EXISTS $tableFeedGroupChunk'),
        SqlMigration('DROP TABLE IF EXISTS $tableFeedGroupCursor'),
      ],
      30: [
        // The numeric X user id, filled in at login from the home page (or once
        // from the profile endpoint for accounts added earlier). The Likes
        // endpoint only answers for a numeric userId, never for the ct0 token
        // the row is keyed on.
        SqlMigration(
          'ALTER TABLE $tableAccounts ADD COLUMN user_id VARCHAR DEFAULT NULL',
          reverseSql: 'ALTER TABLE $tableAccounts DROP COLUMN user_id',
        ),
      ],
      31: [
        // Indexes kept on the retained tables so a fresh install matches an
        // upgraded one. accounts.is_active is still read on every account
        // switch (`WHERE is_active = 1`).
        Migration(
          Operation(
            (db) => _createIndexesIfTableExists(db, const [
              (
                'idx_${tableSavedTweet}_$columnSavedAt',
                tableSavedTweet,
                '$columnSavedAt DESC',
              ),
              (
                'idx_${tableLikedTweet}_$columnLikedAt',
                tableLikedTweet,
                '$columnLikedAt DESC',
              ),
              // The group tables are retained for upgrade compatibility only
              // (no screen reads them), but a fresh install must end on the
              // same indexes an upgraded install has.
              (
                'idx_${tableSubscriptionGroupMember}_profile_id',
                tableSubscriptionGroupMember,
                'profile_id',
              ),
              (
                'idx_${tableSubscription}_screen_name',
                tableSubscription,
                'screen_name',
              ),
              // accounts.is_active is still read on every account switch
              // (`WHERE is_active = 1`), so keep its index too.
              ('idx_${tableAccounts}_is_active', tableAccounts, 'is_active'),
            ]),
          ),
        ),
      ],
      32: [
        // A stable per-install account identity, separate from the ct0 token
        // the row is keyed on. Local likes (and future per-account data) are
        // attached to this id, so logging in again does not orphan them.
        SqlMigration(
          'ALTER TABLE $tableAccounts ADD COLUMN $columnLocalId VARCHAR DEFAULT NULL',
          reverseSql: 'ALTER TABLE $tableAccounts DROP COLUMN $columnLocalId',
        ),
        // A 401 is a session problem, not the same signal as a 404. Keeping it
        // in its own column lets the account sheet offer a re-login instead of
        // silently treating the account as a wrong query id.
        SqlMigration(
          'ALTER TABLE $tableAccounts ADD COLUMN $columnLastAuthErrorAt TEXT DEFAULT NULL',
          reverseSql:
              'ALTER TABLE $tableAccounts DROP COLUMN $columnLastAuthErrorAt',
        ),
        // Cached profile fields for the account switcher. Filled once after a
        // login (or lazily from the sheet) so the list works offline after that.
        SqlMigration(
          'ALTER TABLE $tableAccounts ADD COLUMN $columnAvatarUrl TEXT DEFAULT NULL',
          reverseSql: 'ALTER TABLE $tableAccounts DROP COLUMN $columnAvatarUrl',
        ),
        SqlMigration(
          'ALTER TABLE $tableAccounts ADD COLUMN $columnDisplayName TEXT DEFAULT NULL',
          reverseSql:
              'ALTER TABLE $tableAccounts DROP COLUMN $columnDisplayName',
        ),
        SqlMigration(
          'ALTER TABLE $tableAccounts ADD COLUMN $columnProfileFetchedAt TEXT DEFAULT NULL',
          reverseSql:
              'ALTER TABLE $tableAccounts DROP COLUMN $columnProfileFetchedAt',
        ),
        // One row per (account, tweet). The tweet body stays in liked_tweet so
        // two accounts liking the same post share one copy of it.
        SqlMigration(
          'CREATE TABLE IF NOT EXISTS $tableAccountLike ('
          '$columnAccountLocalId VARCHAR NOT NULL, '
          '$columnTweetId VARCHAR NOT NULL, '
          '$columnLikedAt TIMESTAMP DEFAULT CURRENT_TIMESTAMP, '
          'PRIMARY KEY ($columnAccountLocalId, $columnTweetId))',
          reverseSql: 'DROP TABLE $tableAccountLike',
        ),
        Migration(
          Operation((db) async {
            await backfillAccountLocalIds(db);
            await backfillAccountLikes(db);
          }),
        ),
        Migration(
          Operation(
            (db) => _createIndexesIfTableExists(db, const [
              (
                'idx_${tableAccounts}_$columnLocalId',
                tableAccounts,
                columnLocalId,
              ),
              (
                'idx_${tableAccountLike}_account_liked_at',
                tableAccountLike,
                '$columnAccountLocalId, $columnLikedAt DESC',
              ),
            ]),
          ),
        ),
      ],
      33: [
        // `unlikeTweet` finds a like by tweet id alone, which the composite
        // primary key cannot serve: every unlike scanned the table. The
        // covering tail on the account index also lets the likes id-set query
        // read tweet_id without touching the row.
        SqlMigration(
          'DROP INDEX IF EXISTS idx_${tableAccountLike}_account_liked_at',
        ),
        Migration(
          Operation(
            (db) => _createIndexesIfTableExists(db, const [
              (
                'idx_${tableAccountLike}_account_liked_at',
                tableAccountLike,
                '$columnAccountLocalId, $columnLikedAt DESC, $columnTweetId DESC',
              ),
              (
                'idx_${tableAccountLike}_tweet_id',
                tableAccountLike,
                columnTweetId,
              ),
            ]),
          ),
        ),
      ],
      34: [
        Migration(Operation(normalizeLikedAtFormats)),
      ],
    };
