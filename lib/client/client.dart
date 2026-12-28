import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:ui' show Locale;

import 'package:quax/utils/twitter_dates.dart';
import 'package:dart_twitter_api/twitter_api.dart';
import 'package:flutter/foundation.dart';
import 'package:quax/catcher/exceptions.dart';
import 'package:quax/client/account_selector.dart';
import 'package:quax/client/accounts.dart';
import 'package:quax/client/client_regular_account.dart';
import 'package:quax/client/client_unauthenticated.dart';
import 'package:quax/client/headers.dart';
import 'package:quax/client/rate_limit_tracker.dart';
import 'package:quax/client/session_crypto.dart';
import 'package:quax/client/x_web_controller.dart';
import 'package:quax/constants.dart';
import 'package:quax/database/entities.dart';
import 'package:quax/generated/l10n.dart';
import 'package:quax/profile/profile_model.dart';
import 'package:quax/user.dart';
import 'package:quax/utils/iterables.dart';
import 'package:quax/utils/timeline_cache.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';

part 'client_parsing_core.dart';
part 'client_parsing_profiles.dart';
part 'client_parsing_timelines.dart';
part 'client_parsing_isolate.dart';
part 'client_models.dart';
part 'client_transport.dart';
part 'client_account_check.dart';
part 'client_operations.dart';

const Duration _defaultTimeout = Duration(seconds: 30);

/// Key for the in-flight request map. The account identity is part of the key:
/// an identical URI requested after an account switch must never join the
/// previous login's response. The revision catches a re-selection that changes
/// which account is preferred even if the session id is unchanged.
@visibleForTesting
String requestCoalescingKey(
  Uri uri, {
  String? body,
  bool accountScoped = false,
}) =>
    '${activeAccount.value?.id}\u0000${accountsRevision.value}\u0000'
    '${accountScoped ? 'SCOPED' : 'ANY'}\u0000'
    '${body == null ? 'GET' : 'POST'}\u0000$uri\u0000${body ?? ''}';

@visibleForTesting
Future<List<Account>> Function()? debugAccountsReader;

@visibleForTesting
Future<http.Response> Function(
  Uri uri, {
  Map<String, String>? headers,
  required Logger log,
})?
debugGuestFetchOverride;
