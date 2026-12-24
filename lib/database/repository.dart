import 'dart:convert';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:logging/logging.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_migration_plan/migration/sql.dart';
import 'package:sqflite_migration_plan/sqflite_migration_plan.dart';
import 'package:uuid/uuid.dart';

part 'repository_constants.dart';
part 'repository_migrations_early.dart';
part 'repository_migrations_subscription.dart';
part 'repository_migrations_feeds.dart';
part 'repository_migrations_accounts.dart';
part 'repository_migrations_plan.dart';

/// The only SQLite access point. All schema changes go through
/// `sqflite_migration_plan` migrations; the plan version (34) is pinned by the
/// test `Should end at the newest schema version`.
class Repository {
  static final log = Logger('Repository');

  /// One query on a read-only connection, closed as soon as it answers.
  ///
  /// Prefer this over [readOnly]: opening a fresh handle per call is what
  /// `singleInstance: false` buys (a read-only handle must never hand back the
  /// writable one sqflite keeps for the same path), and nothing closed them —
  /// `getAccounts()` asks on every API request, so they accumulated for the
  /// life of the process. The connection is closed in a `finally`, so a query
  /// that throws does not leak one either.
  static Future<T> read<T>(Future<T> Function(Database db) query) async {
    final db = await openDatabase(
      databaseName,
      readOnly: true,
      singleInstance: false,
    );
    try {
      return await query(db);
    } finally {
      await db.close();
    }
  }

  /// A read-only handle the **caller owns and must close**. Tests use it when
  /// they need the connection itself (a version, a PRAGMA) rather than a
  /// result; app code wants [read].
  static Future<Database> readOnly() async {
    return openDatabase(databaseName, readOnly: true, singleInstance: false);
  }

  static Future<Database> writable() async {
    return openDatabase(databaseName);
  }

  Future<bool> migrate() async {
    final plan = _migrationPlan();
    await openDatabase(
      databaseName,
      version: 34,
      onUpgrade: plan.call,
      onCreate: plan.call,
      // The plan's reverse SQL drops columns and tables. On Android versions
      // whose SQLite predates DROP COLUMN it throws inside the version
      // transaction and the database can never be opened again; where it does
      // work, the next upgrade re-runs the backfills and reattributes likes.
      // Refuse before touching anything.
      onDowngrade: (db, from, to) async {
        throw StateError(
          'Database downgrade from $from to $to is not supported',
        );
      },
    );

    log.info('Finished migrating database');

    return true;
  }
}
