/// The one browser fingerprint every request to X carries.
///
/// The API headers, the transaction-id derivation page and the login webview
/// all present the same user agent, and the client-hint version is derived
/// from it: a browser never reports a `sec-ch-ua` major version next to a
/// different user agent, and X answers unusual fingerprints with 403s that
/// each cost a header re-derivation.
///
/// This file must stay pure Dart (no Flutter imports): the transaction-id
/// walk is also run by `tool/check_indices.dart` outside Flutter.
const String browserUserAgent =
    'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/123.0.0.0 Mobile Safari/537.36';

final Map<String, String> userAgentHeader = {
  'user-agent': browserUserAgent,
  'Pragma': 'no-cache',
  'Cache-Control': 'no-cache',
  // "If-Modified-Since": "Sat, 1 Jan 2000 00:00:00 GMT",
};
