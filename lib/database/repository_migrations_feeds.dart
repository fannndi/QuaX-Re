part of 'repository.dart';

/// Schema versions 17-28: feed chunk/cursor cache tables, search subscriptions,
/// saved-tweet user_id backfill, the accounts table chain, health columns,
/// saved-tweet folders, liked tweets, and removal of the unused search index.
Map<int, List<Migration>> _feedMigrations() => {
      17: [
        // Add some tables to temporarily store feed chunks, used for caching and pagination
        SqlMigration(
          'CREATE TABLE IF NOT EXISTS $tableFeedGroupCursor (id INTEGER PRIMARY KEY, created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP)',
          reverseSql: 'DROP TABLE $tableFeedGroupCursor',
        ),
        SqlMigration(
          'CREATE TABLE IF NOT EXISTS $tableFeedGroupChunk (cursor_id INTEGER NOT NULL, hash VARCHAR NOT NULL, cursor_top VARCHAR, cursor_bottom VARCHAR, response VARCHAR, created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP)',
          reverseSql: 'DROP TABLE $tableFeedGroupChunk',
        ),
      ],
      18: [
        // Add support for saving searches
        SqlMigration(
          'CREATE TABLE IF NOT EXISTS $tableSearchSubscription (id VARCHAR PRIMARY KEY, created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP)',
          reverseSql: 'DROP TABLE $tableSearchSubscription',
        ),
        SqlMigration(
          'CREATE TABLE IF NOT EXISTS $tableSearchSubscriptionGroupMember (group_id VARCHAR, search_id VARCHAR, CONSTRAINT pk_$tableSearchSubscription PRIMARY KEY (group_id, search_id))',
          reverseSql: 'DROP TABLE $tableSearchSubscriptionGroupMember',
        ),
      ],
      19: [
        // Add a new column for saved tweet user IDs, and extract them from all existing records
        SqlMigration(
          'ALTER TABLE $tableSavedTweet ADD COLUMN user_id VARCHAR DEFAULT NULL',
          reverseSql: 'ALTER TABLE $tableSavedTweet DROP COLUMN user_id',
        ),
        Migration(Operation(backfillSavedTweetUserIds)),
      ],
      20: [
        Migration(
          Operation((db) async {
            await db.update(
              tableSubscriptionGroup,
              {'icon': defaultGroupIcon},
              where: "icon IS NULL OR icon = '' OR icon = ?",
              whereArgs: ['rss'],
            );
          }),
        ),
      ],
      21: [
        // create table for storing twitter accounts
        SqlMigration(
          'CREATE TABLE IF NOT EXISTS $tableAccounts (id TEXT PRIMARY KEY, password TEXT, email TEXT, auth_header VARCHAR)',
        ),
      ],
      22: [
        // Add screen_name column and remove password/email columns from accounts table
        SqlMigration(
          'ALTER TABLE $tableAccounts RENAME TO ${tableAccounts}_old',
        ),
        SqlMigration(
          'CREATE TABLE $tableAccounts (id TEXT PRIMARY KEY, auth_header VARCHAR, screen_name VARCHAR DEFAULT NULL)',
        ),
        SqlMigration(
          'INSERT INTO $tableAccounts (id, auth_header) SELECT id, auth_header FROM ${tableAccounts}_old',
        ),
        SqlMigration('DROP TABLE ${tableAccounts}_old'),
      ],
      23: [
        SqlMigration(
          'ALTER TABLE $tableSubscription ADD COLUMN in_feed BOOLEAN DEFAULT 1',
        ),
      ],
      24: [
        // Account not-found health columns for the selection strategy (timestamp as ISO-8601 TEXT).
        // Rate-limit (429) state is tracked in memory per endpoint, not persisted.
        SqlMigration(
          'ALTER TABLE $tableAccounts ADD COLUMN last_not_found_at TEXT DEFAULT NULL',
        ),
        SqlMigration(
          'ALTER TABLE $tableAccounts ADD COLUMN consecutive_not_found INTEGER DEFAULT 0',
        ),
      ],
      25: [
        // Folders for saved posts: a folder table plus a nullable folder_id on saved tweets.
        // A saved post belongs to at most one folder (NULL means "unfiled").
        SqlMigration(
          'CREATE TABLE IF NOT EXISTS $tableSavedTweetFolder (id VARCHAR PRIMARY KEY, name VARCHAR NOT NULL, position INTEGER DEFAULT 0, created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP)',
          reverseSql: 'DROP TABLE $tableSavedTweetFolder',
        ),
        SqlMigration(
          'ALTER TABLE $tableSavedTweet ADD COLUMN folder_id VARCHAR DEFAULT NULL',
          reverseSql: 'ALTER TABLE $tableSavedTweet DROP COLUMN folder_id',
        ),
      ],
      26: [
        // Liked posts: a local-only table mirroring saved_tweet. A "like" never leaves the device.
        SqlMigration(
          'CREATE TABLE IF NOT EXISTS $tableLikedTweet (id VARCHAR PRIMARY KEY, content TEXT NOT NULL, user_id VARCHAR DEFAULT NULL, liked_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP)',
          reverseSql: 'DROP TABLE $tableLikedTweet',
        ),
      ],
      27: [
        // Which account the app should prefer for every request (null = the
        // health-aware selector decides alone). One active account at a time.
        SqlMigration(
          'ALTER TABLE $tableAccounts ADD COLUMN is_active INTEGER DEFAULT 0',
          reverseSql: 'ALTER TABLE $tableAccounts DROP COLUMN is_active',
        ),
      ],
      28: [
        // Local search matched saved and liked posts in Dart, because Android's
        // SQLite ships without FTS5 and an index table would sit unused on the
        // phone. This step only removes the table an earlier build of the
        // feature created.
        Migration(
          Operation((db) async {
            await db.execute('DROP TABLE IF EXISTS tweet_search');
          }),
        ),
      ],
    };
