part of 'repository.dart';

/// Schema versions 9-16: subscription groups get UUIDs, the "All" dummy group,
/// the verified column, and a color/default-icon backfill.
Map<int, List<Migration>> _subscriptionMigrations() => {
      9: [
        SqlMigration(
          'ALTER TABLE $tableSubscriptionGroup ADD COLUMN uuid VARCHAR NULL',
        ),
        SqlMigration(
          'ALTER TABLE $tableSubscriptionGroupMember ADD COLUMN group_uuid VARCHAR NULL',
        ),
        // Generate a UUID for each existing subscription group
        Migration(
          Operation((db) async {
            var uuid = const Uuid();

            // Update the existing subscription group and all of its members with the new ID
            var groups = await db.query(tableSubscriptionGroup);
            for (var group in groups) {
              var oldId = group['id'];
              var newId = uuid.v4();

              // Awaited: the next step inserts `SELECT uuid, ...`, so an update
              // still in flight would materialise NULL ids for these groups.
              await db.update(
                tableSubscriptionGroup,
                {'uuid': newId},
                where: 'id = ?',
                whereArgs: [oldId],
              );

              await db.update(
                tableSubscriptionGroupMember,
                {'group_uuid': newId},
                where: 'group_id = ?',
                whereArgs: [oldId],
              );
            }
          }),
        ),
        // Replace the old ID fields with the new ones
        SqlMigration(
          'ALTER TABLE $tableSubscriptionGroup RENAME TO ${tableSubscriptionGroup}_old',
        ),
        SqlMigration(
          'CREATE TABLE $tableSubscriptionGroup (id VARCHAR PRIMARY KEY, name VARCHAR NOT NULL, icon VARCHAR NOT NULL, created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP)',
        ),
        SqlMigration(
          'INSERT INTO $tableSubscriptionGroup (id, name, icon, created_at) SELECT uuid, name, icon, created_at FROM ${tableSubscriptionGroup}_old',
        ),

        SqlMigration(
          'ALTER TABLE $tableSubscriptionGroupMember RENAME TO ${tableSubscriptionGroupMember}_old',
        ),
        SqlMigration(
          'CREATE TABLE $tableSubscriptionGroupMember (group_id VARCHAR, profile_id VARCHAR, CONSTRAINT pk_$tableSubscriptionGroupMember PRIMARY KEY (group_id, profile_id))',
        ),
        SqlMigration(
          'INSERT INTO $tableSubscriptionGroupMember (group_id, profile_id) SELECT group_uuid, profile_id FROM ${tableSubscriptionGroupMember}_old',
        ),
      ],
      10: [
        // Drop the old subscription group tables now that we've replaced the IDs
        SqlMigration('DROP TABLE ${tableSubscriptionGroup}_old'),
        SqlMigration('DROP TABLE ${tableSubscriptionGroupMember}_old'),
      ],
      11: [
        // Add columns for the subscription group settings
        SqlMigration(
          'ALTER TABLE $tableSubscriptionGroup ADD COLUMN include_replies BOOLEAN DEFAULT true',
        ),
        SqlMigration(
          'ALTER TABLE $tableSubscriptionGroup ADD COLUMN include_retweets BOOLEAN DEFAULT true',
        ),
      ],
      12: [
        // Insert a dummy record for the "All" subscription group
        Migration(
          Operation((db) async {
            await db.insert(tableSubscriptionGroup, {
              'id': '-1',
              'name': 'All',
              'icon': 'rss_feed',
            }, conflictAlgorithm: ConflictAlgorithm.replace);
          }),
          reverse: Operation((db) async {
            await db.delete(
              tableSubscriptionGroup,
              where: 'id = ?',
              whereArgs: ['-1'],
            );
          }),
        ),
      ],
      13: [
        // Duplicate migration 12, as some people had deleted the "All" group when it displayed twice in the groups list
        Migration(
          Operation((db) async {
            await db.insert(tableSubscriptionGroup, {
              'id': '-1',
              'name': 'All',
              'icon': 'rss_feed',
            }, conflictAlgorithm: ConflictAlgorithm.replace);
          }),
          reverse: Operation((db) async {
            await db.delete(
              tableSubscriptionGroup,
              where: 'id = ?',
              whereArgs: ['-1'],
            );
          }),
        ),
      ],
      14: [
        // Add a "verified" column to the subscriptions table
        SqlMigration(
          'ALTER TABLE $tableSubscription ADD COLUMN verified BOOLEAN DEFAULT 0',
          reverseSql: 'ALTER TABLE $tableSubscription DROP COLUMN verified',
        ),
      ],
      15: [
        // Re-apply migration 14 in a different way, as it looks like it didn't apply for some people
        SqlMigration(
          'ALTER TABLE $tableSubscription RENAME TO ${tableSubscription}_old',
        ),
        SqlMigration(
          'CREATE TABLE $tableSubscription (id VARCHAR PRIMARY KEY, screen_name VARCHAR, name VARCHAR, profile_image_url_https VARCHAR, verified BOOLEAN DEFAULT 0, created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP)',
        ),
        SqlMigration(
          'INSERT INTO $tableSubscription (id, screen_name, name, profile_image_url_https, created_at) SELECT id, screen_name, name, profile_image_url_https, created_at FROM ${tableSubscription}_old',
        ),
        SqlMigration('DROP TABLE ${tableSubscription}_old'),
      ],
      16: [
        // Add a "color" column to the subscription groups table, and set a default icon for existing groups
        SqlMigration(
          'ALTER TABLE $tableSubscriptionGroup ADD COLUMN color INT DEFAULT NULL',
          reverseSql: 'ALTER TABLE $tableSubscriptionGroup DROP COLUMN color',
        ),

        Migration(
          Operation((db) async {
            await db.update(
              tableSubscriptionGroup,
              {'icon': defaultGroupIcon},
              where: "icon IS NULL OR icon = '' OR icon = ?",
              whereArgs: ['rss_feed'],
            );
          }),
        ),
      ],
    };
