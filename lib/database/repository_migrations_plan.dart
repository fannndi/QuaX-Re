part of 'repository.dart';

/// Assembles the full migration plan (versions 2-34) from the per-era parts,
/// then `migrate()` opens the database with it.
MigrationPlan _migrationPlan() => MigrationPlan({
  ..._earlyMigrations(),
  ..._subscriptionMigrations(),
  ..._feedMigrations(),
  ..._accountMigrations(),
});
