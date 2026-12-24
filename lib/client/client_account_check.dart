part of 'client.dart';

/// How one account's session answered a single cheap authenticated read.
enum AccountCheckStatus {
  ok,
  sessionExpired,
  endpointMoved,
  rateLimited,
  blocked,
  noHandle,
  network,
  unknown,
}

class AccountCheckResult {
  const AccountCheckResult(
    this.status, {
    this.statusCode,
    this.elapsed = Duration.zero,
  });

  final AccountCheckStatus status;
  final int? statusCode;
  final Duration elapsed;
}
