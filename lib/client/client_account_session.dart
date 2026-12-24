part of 'accounts.dart';

/// Cookie names a login header carries that X may rotate in a response.
/// `auth_token` usually survives until a re-login, but `ct0` (the csrf token)
/// is rotated by the web client, and a stale one is what turns a working
/// session into a 401.
const sessionCookieNames = ['ct0', 'auth_token', 'att', 'gt', 'guest_id'];

/// The session cookies one response set, parsed from its combined `set-cookie`
/// header. Empty values (a cookie being deleted) are ignored: a cleared cookie
/// must never overwrite a working session. Pure so the parsing is testable
/// without a socket or a Keystore.
Map<String, String> rotatedSessionCookies(Map<String, String> responseHeaders) {
  final raw = responseHeaders['set-cookie'];
  if (raw == null || raw.isEmpty) return const {};
  final rotated = <String, String>{};
  for (final name in sessionCookieNames) {
    final match = RegExp(
      '(?:^|[,;\\s])${RegExp.escape(name)}=([^;,]*)',
    ).firstMatch(raw);
    final value = match?.group(1)?.trim();
    if (value != null && value.isNotEmpty) rotated[name] = value;
  }
  return rotated;
}

/// Applies [rotated] cookies to a stored auth header. The csrf header always
/// mirrors `ct0`, and untouched cookie order is preserved so an unchanged
/// header stays equal and the compare-and-swap write is skipped.
@visibleForTesting
Map<String, String> mergeSessionCookies(
  Map<String, String> header,
  Map<String, String> rotated,
) {
  final merged = Map<String, String>.from(header);
  if (rotated.isEmpty) return merged;

  final raw = header['Cookie'] ?? header['cookie'] ?? '';
  final cookies = <String, String>{};
  for (final part in raw.split(';')) {
    final index = part.indexOf('=');
    if (index <= 0) continue;
    cookies[part.substring(0, index).trim()] = part.substring(index + 1).trim();
  }
  cookies.addAll(rotated);
  merged.remove('cookie');
  merged['Cookie'] = cookies.entries
      .map((entry) => '${entry.key}=${entry.value}')
      .join('; ');
  final csrf = cookies['ct0'];
  if (csrf != null && csrf.isNotEmpty) merged['x-csrf-token'] = csrf;
  return merged;
}

bool _sameHeader(Map<String, String> a, Map<String, String> b) =>
    a.length == b.length && a.entries.every((entry) => b[entry.key] == entry.value);

/// Merges cookies X rotated in a response into the stored session.
///
/// Compare-and-swap on the ciphertext: responses arrive out of order, and a
/// slow 200 must never overwrite the session a newer login just stored.
/// Returns the merged plaintext header when the row changed, null otherwise
/// (nothing rotated, or the write lost the race). Best effort like every
/// health write: a failure here must not fail the request that carried it.
Future<Map<String, String>?> refreshAccountSession(
  String id,
  Map<String, String> rotated,
) async {
  if (rotated.isEmpty) return null;
  try {
    final database = await Repository.writable();
    final rows = await database.query(
      tableAccounts,
      columns: ['auth_header'],
      where: 'id = ?',
      whereArgs: [id],
    );
    if (rows.isEmpty) return null;
    final stored = rows.first['auth_header'];
    if (stored is! String) return null;

    final decoded = json.decode(await _sessionCrypto.decryptStored(stored));
    if (decoded is! Map) return null;
    final header = <String, String>{};
    for (final entry in decoded.entries) {
      if (entry.key is String && entry.value is String) {
        header[entry.key as String] = entry.value as String;
      }
    }

    final merged = mergeSessionCookies(header, rotated);
    if (_sameHeader(merged, header)) return null;

    final changed = await database.update(
      tableAccounts,
      {'auth_header': await _sessionCrypto.encrypt(json.encode(merged))},
      where: 'id = ? AND auth_header = ?',
      whereArgs: [id, stored],
    );
    return changed > 0 ? merged : null;
  } catch (_) {
    return null;
  }
}
