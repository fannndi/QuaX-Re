part of 'repository.dart';

/// Schema versions 2-8: the `following` table is renamed/rebuilt to become
/// `subscription`, with its group tables following along. Versions 2-5 still
/// reference the old literal names; the rename happens in v6.
Map<int, List<Migration>> _earlyMigrations() => {
      2: [
        SqlMigration(
          'CREATE TABLE IF NOT EXISTS following (id INTEGER PRIMARY KEY, screen_name VARCHAR, name VARCHAR, profile_image_url_https VARCHAR, created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP)',
        ),
      ],
      3: [
        SqlMigration(
          'CREATE TABLE IF NOT EXISTS following_group (id INTEGER PRIMARY KEY, name VARCHAR NOT NULL, icon VARCHAR NOT NULL, created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP)',
        ),
        SqlMigration(
          'CREATE TABLE IF NOT EXISTS following_group_profile (group_id INTEGER, profile_id INTEGER)',
        ),
      ],
      4: [
        // Change the following table's "id" field to be a VARCHAR
        SqlMigration('ALTER TABLE following RENAME TO following_old'),
        SqlMigration(
          'CREATE TABLE following (id VARCHAR PRIMARY KEY, screen_name VARCHAR, name VARCHAR, profile_image_url_https VARCHAR, created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP)',
        ),
        SqlMigration(
          'INSERT INTO following (id, screen_name, name, profile_image_url_https, created_at) SELECT id, screen_name, name, profile_image_url_https, created_at FROM following_old',
        ),
        SqlMigration('DROP TABLE following_old'),
      ],
      5: [
        // Change the following_group_profile table's "profile_id" field to be a VARCHAR to match the referenced table
        SqlMigration(
          'ALTER TABLE following_group_profile RENAME TO following_group_profile_old',
        ),
        SqlMigration(
          'CREATE TABLE following_group_profile (group_id INTEGER, profile_id VARCHAR)',
        ),
        SqlMigration(
          'INSERT INTO following_group_profile (group_id, profile_id) SELECT group_id, profile_id FROM following_group_profile_old',
        ),
        SqlMigration('DROP TABLE following_group_profile_old'),
      ],
      6: [
        // Rename the old following tables to match the names in the UI
        SqlMigration('ALTER TABLE following RENAME TO $tableSubscription'),
        SqlMigration(
          'ALTER TABLE following_group RENAME TO $tableSubscriptionGroup',
        ),
        SqlMigration(
          'ALTER TABLE following_group_profile RENAME TO $tableSubscriptionGroupMember',
        ),
      ],
      7: [
        // Add the table for saved tweets
        SqlMigration(
          'CREATE TABLE IF NOT EXISTS $tableSavedTweet (id VARCHAR PRIMARY KEY, content TEXT NOT NULL, saved_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP)',
          reverseSql: 'DROP TABLE $tableSavedTweet',
        ),
      ],
      8: [
        // Add a primary key to the $tableSubscriptionGroupMember table to prevent duplicates
        SqlMigration(
          'ALTER TABLE $tableSubscriptionGroupMember RENAME TO ${tableSubscriptionGroupMember}_old',
        ),
        SqlMigration(
          'CREATE TABLE $tableSubscriptionGroupMember (group_id INTEGER, profile_id VARCHAR, CONSTRAINT pk_$tableSubscriptionGroupMember PRIMARY KEY (group_id, profile_id))',
        ),
        SqlMigration(
          'INSERT OR IGNORE INTO $tableSubscriptionGroupMember (group_id, profile_id) SELECT DISTINCT group_id, profile_id FROM ${tableSubscriptionGroupMember}_old',
        ),
        SqlMigration('DROP TABLE ${tableSubscriptionGroupMember}_old'),
      ],
    };
