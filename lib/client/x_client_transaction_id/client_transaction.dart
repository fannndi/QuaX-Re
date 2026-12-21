import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:html/dom.dart' as html_dom;
import 'package:html/parser.dart' as html_parser;

import 'package:quax/client/http_client.dart';
import 'package:quax/client/browser_fingerprint.dart';

import 'constants.dart';
import 'cubic_curve.dart';
import 'interpolate.dart';
import 'rotation.dart';
import 'utils.dart';

typedef TransactionReader = Future<String> Function(
  Uri uri, {
  Future<void>? abortTrigger,
});

const _defaultDiscoveryTimeout = Duration(seconds: 30);

class ClientTransaction {
  final List<int> _keyBytes;
  final String _animationKey;
  final String _randomKeyword;
  final int _randomNumber;

  ClientTransaction._({
    required this._keyBytes,
    required this._animationKey,
    required this._randomKeyword,
    required this._randomNumber,
  });

  /// Fetches x.com and initializes the transaction ID generator. [reader] is the
  /// HTTP boundary used for both the page and its imported bundles; production
  /// supplies abortable requests, while fixture tests can replay a build graph.
  /// [deadline] bounds the whole derivation and is forwarded to every read.
  static Future<ClientTransaction> initialize({
    String randomKeyword = defaultKeyword,
    int randomNumber = additionalRandomNumber,
    TransactionReader? reader,
    int maxDepth = 6,
    int requestBudget = 64,
    Duration assetTimeout = const Duration(seconds: 10),
    DateTime? deadline,
  }) async {
    if (maxDepth < 0 || requestBudget < 1) {
      throw ArgumentError('Discovery bounds must allow at least the home page');
    }
    final effectiveDeadline =
        deadline ?? DateTime.now().add(_defaultDiscoveryTimeout);
    final abort = Completer<void>();
    final remaining = effectiveDeadline.difference(DateTime.now());
    final timer = remaining.isNegative
        ? null
        : Timer(remaining, () => _completeAbort(abort));
    if (remaining.isNegative) _completeAbort(abort);

    final TransactionReader read = reader ?? _readProduction;
    Future<String> readRequired(Uri uri) async {
      _checkDeadline(abort);
      try {
        final body = await read(
          uri,
          abortTrigger: abort.future,
        ).timeout(effectiveDeadline.difference(DateTime.now()));
        _checkDeadline(abort);
        return body;
      } on TimeoutException {
        if (!abort.isCompleted) _completeAbort(abort);
        rethrow;
      }
    }

    try {
      final homePageHtml = await readRequired(Uri.https('x.com', '/home'));
      final homePageDoc = html_parser.parse(homePageHtml);

      final discovery = await _findIndicesFileUrl(
        homePageHtml,
        read: read,
        maxDepth: maxDepth,
        requestBudget: requestBudget - 1,
        assetTimeout: assetTimeout,
        abort: abort,
      );
      _checkDeadline(abort);
      if (discovery.requests >= requestBudget - 1) {
        throw Exception(
          'Discovery request budget exhausted before the indices file could be read',
        );
      }
      final indicesText = await readRequired(Uri.parse(discovery.url));

      final (rowIndex, keyBytesIndices) = _getIndices(indicesText);
      final key = _getKey(homePageDoc);
      final keyBytes = _getKeyBytes(key);
      final animationKey = _computeAnimationKey(
        keyBytes: keyBytes,
        rowIndex: rowIndex,
        keyBytesIndices: keyBytesIndices,
        homePageDoc: homePageDoc,
      );

      return ClientTransaction._(
        keyBytes: keyBytes,
        animationKey: animationKey,
        randomKeyword: randomKeyword,
        randomNumber: randomNumber,
      );
    } finally {
      timer?.cancel();
    }
  }

  static Future<String> _readProduction(
    Uri uri, {
    Future<void>? abortTrigger,
  }) async {
    return quaxHttpClient.readWithAbort(
      uri,
      abortTrigger: abortTrigger,
      headers: uri.host == 'x.com' && uri.path == '/home'
          ? {
              'Accept-Language': 'en-US,en;q=0.9',
              'Cache-Control': 'no-cache',
              'Referer': 'https://x.com',
              // The same fingerprint every API request carries: a browser never
              // switches user agents between a page and its own fetches.
              'User-Agent': browserUserAgent,
              'X-Twitter-Active-User': 'yes',
              'X-Twitter-Client-Language': 'en',
            }
          : null,
    );
  }

  static void _checkDeadline(Completer<void> abort) {
    if (abort.isCompleted) {
      throw TimeoutException('Transaction discovery timed out');
    }
  }

  static void _completeAbort(Completer<void> abort) {
    if (abort.isCompleted) return;
    try {
      abort.complete();
    } on StateError {
      // A timeout and a wave cancellation can converge on the same trigger.
    }
  }

  /// Generates the x-client-transaction-id for the given HTTP method and path.
  String generateTransactionId(String method, String path) {
    final timeNow =
        (DateTime.now().millisecondsSinceEpoch - 1682924400 * 1000) ~/ 1000;
    final timeNowBytes = List.generate(4, (i) => (timeNow >> (i * 8)) & 0xFF);

    final hashInput = '$method!$path!$timeNow$_randomKeyword$_animationKey';
    final hashBytes = sha256.convert(utf8.encode(hashInput)).bytes;

    final randomNum = Random().nextInt(256);
    final bytesArr = [
      ..._keyBytes,
      ...timeNowBytes,
      ...hashBytes.take(16),
      _randomNumber,
    ];
    final out = Uint8List(bytesArr.length + 1);
    out[0] = randomNum;
    for (int i = 0; i < bytesArr.length; i++) {
      out[i + 1] = bytesArr[i] ^ randomNum;
    }

    return base64.encode(out).replaceAll('=', '');
  }

  // --- Private helpers (static, mirroring Python class methods) ---

  static (int, List<int>) _getIndices(String indicesFileText) {
    final indices = indicesRegex
        .allMatches(indicesFileText)
        .map((m) => int.parse(m.group(2)!))
        .toList();
    if (indices.isEmpty) throw Exception("Couldn't get KEY_BYTE indices");
    return (indices[0], indices.sublist(1));
  }

  static String _getKey(html_dom.Document doc) {
    final element = doc.querySelector("meta[name='twitter-site-verification']");
    if (element == null) {
      throw Exception(
        "Couldn't get [twitter-site-verification] key from the page source",
      );
    }
    return element.attributes['content']!;
  }

  static List<int> _getKeyBytes(String key) => base64.decode(key).toList();

  /// The URL of the file holding the animation indices.
  ///
  /// Legacy pages name `ondemand.s.<hash>a.js` directly. Named x-web references
  /// (`sign.o-*.js`) remain the fast path. Hashed builds expose no filename, so
  /// discovery follows static imports at most two levels deep and recognizes
  /// lazy `import(path).then(module => module.default())` candidates by their
  /// signing content. Each asset is inspected the moment its own body arrives,
  /// not after its whole wave settles — the current build hides the signing
  /// chunk behind `startup-dynamic` next to a multi-megabyte vendor bundle, and
  /// waiting out that wave blew the derivation deadline on slow connections.
  /// The walk stays bounded: static depth, imported-asset count, request
  /// budget, per-asset timeout and the overall deadline.
  static Future<({String url, int requests})> _findIndicesFileUrl(
    String html, {
    required TransactionReader read,
    required int maxDepth,
    required int requestBudget,
    required Duration assetTimeout,
    required Completer<void> abort,
  }) async {
    final legacy = onDemandFileRegex.firstMatch(html);
    if (legacy != null) {
      final fileIndex = legacy.group(1)!;
      final hashMatch = RegExp(',${RegExp.escape(fileIndex)}:"([0-9a-f]+)"')
          .firstMatch(html);
      if (hashMatch == null) {
        throw Exception("Couldn't find ondemand file hash");
      }
      return (
        url: onDemandFileUrlTemplate.replaceAll(
          '{filename}',
          hashMatch.group(1)!,
        ),
        requests: 0,
      );
    }

    final entries = xWebEntryScriptRegex
        .allMatches(html)
        .map((match) => Uri.parse(match.group(0)!))
        .toSet();
    if (entries.isEmpty) {
      throw Exception("Couldn't find the x-web entry script");
    }

    final waveAbort = Completer<void>();
    final deadlineLink = abort.future.asStream().listen((_) {
      _completeAbort(waveAbort);
    });
    final pending = <Uri, Future<({Uri uri, String? body})>>{};
    // Static-import depth per URI (page entries are level 0); doubles as the
    // cycle guard for static following.
    final depthOf = <String, int>{
      for (final entry in entries) entry.toString(): 0,
    };
    // Bodies scanned without a hit, kept so a URI that later turns out to be a
    // signing candidate (modulepreload, or first seen as a static import) is
    // content-checked without a second fetch.
    final bodies = <String, String>{};
    // URIs reached through a lazy default import: the hashed build gives them
    // no filename, so the signing indices are recognized by content.
    final signingCandidates = <String>{};
    var requests = 0;
    var importedAssets = 0;
    var signingFetches = 0;

    ({String url, int requests})? enqueue(
      Uri uri,
      int depth, {
      required bool signing,
    }) {
      final key = uri.toString();
      if (uri.scheme != 'https' && uri.scheme != 'http') {
        return null;
      }
      if (signing) {
        signingCandidates.add(key);
        // An already-scanned URI is content-checked here, not re-fetched.
        final cached = bodies[key];
        if (cached != null) {
          return indicesRegex.allMatches(cached).length >= 2
              ? (url: key, requests: requests)
              : null;
        }
        // Not filtered by [depthOf]: a modulepreload link may reference the
        // signing chunk before any body names it.
        if (pending.containsKey(uri) ||
            signingFetches >= maxImportedAssets ||
            requests >= requestBudget) {
          return null;
        }
        signingFetches++;
        requests++;
        pending[uri] = _readAsset(uri, read, assetTimeout, waveAbort.future);
        return null;
      }
      if (depthOf.containsKey(key) ||
          pending.containsKey(uri) ||
          importedAssets >= maxImportedAssets ||
          requests >= requestBudget) {
        return null;
      }
      depthOf[key] = depth;
      importedAssets++;
      requests++;
      pending[uri] = _readAsset(uri, read, assetTimeout, waveAbort.future);
      return null;
    }

    // Returns the indices URL when this body settles discovery, otherwise
    // schedules the body's imports (as their own asset reads) and returns null.
    ({String url, int requests})? process(Uri uri, String body) {
      final key = uri.toString();
      bodies[key] = body;

      final named = indicesFileRegex.firstMatch(body);
      if (named != null) {
        return (url: uri.resolve(named.group(0)!).toString(), requests: requests);
      }

      if (signingCandidates.contains(key)) {
        return indicesRegex.allMatches(body).length >= 2
            ? (url: key, requests: requests)
            : null;
      }

      final depth = depthOf[key] ?? 0;
      if (depth < maxStaticImportDepth && depth + 1 < maxDepth) {
        for (final match in staticImportRegex.allMatches(body)) {
          final found = enqueue(
            uri.resolve(match.group(2)!),
            depth + 1,
            signing: false,
          );
          if (found != null) return found;
        }
      }
      if (depth + 1 < maxDepth) {
        for (final match in defaultImportRegex.allMatches(body)) {
          final found = enqueue(
            uri.resolve(match.group(2)!),
            depth + 1,
            signing: true,
          );
          if (found != null) return found;
        }
      }
      return null;
    }

    try {
      for (final entry in entries) {
        requests++;
        pending[entry] = _readAsset(entry, read, assetTimeout, waveAbort.future);
      }
      while (pending.isNotEmpty) {
        final result = await Future.any(pending.values);
        _checkDeadline(abort);
        pending.remove(result.uri);
        final body = result.body;
        if (body == null) continue;
        final found = process(result.uri, body);
        if (found != null) {
          return found;
        }
      }
    } finally {
      // Cancelling the wave also aborts the HTTP reads left in flight.
      if (pending.isNotEmpty) _completeAbort(waveAbort);
      await deadlineLink.cancel();
    }

    throw Exception("Couldn't find ondemand file index");
  }

  static Future<({Uri uri, String? body})> _readAsset(
    Uri uri,
    TransactionReader read,
    Duration timeout,
    Future<void> waveAbort,
  ) async {
    final abort = Completer<void>();
    final timer = Timer(timeout, () => _completeAbort(abort));
    final subscription = waveAbort.asStream().listen((_) {
      _completeAbort(abort);
    });
    try {
      return (
        uri: uri,
        body: await read(uri, abortTrigger: abort.future).timeout(timeout),
      );
    } catch (_) {
      // The trigger above cancels production HTTP work; fixture readers may
      // simply ignore it, so the future timeout still bounds discovery.
      return (uri: uri, body: null);
    } finally {
      timer.cancel();
      await subscription.cancel();
    }
  }

  /// The 2-D frame array the animation key is derived from.
  ///
  /// Every index and parse here reads markup X owns and reshapes whenever they
  /// deploy, so each one is validated and a mismatch throws a descriptive
  /// [Exception] instead of a [RangeError]/[FormatException]. The caller
  /// (`TwitterHeaders`) already catches and backs off on a derivation failure —
  /// a readable message is what makes a 5-minute header outage diagnosable
  /// instead of a mystery.
  static List<List<int>> _get2dArray(
    List<int> keyBytes,
    html_dom.Document doc,
  ) {
    if (keyBytes.length < 6) {
      throw Exception(
        'site verification key is too short to index (${keyBytes.length} bytes)',
      );
    }

    // The frames are read from the body only, matching the original algorithm:
    // the page also carries a <style id="loading-x-anim-css"> in the head, and
    // a document-wide selector would let keyBytes[5] % length land on it — a
    // frame with no path, failing derivation on about one response in six (the
    // verification key rotates per response).
    final body = doc.querySelector('body');
    if (body == null) {
      throw Exception('the home page has no body to read animation frames from');
    }
    final frames = body.querySelectorAll('[id^="loading-x-anim"]');
    if (frames.isEmpty) {
      throw Exception('no loading-x-anim frames in the home page markup');
    }

    final frame = frames[keyBytes[5] % frames.length];
    final svg = frame.children.isEmpty ? null : frame.children[0];
    final paths = svg?.querySelectorAll('path') ?? const <html_dom.Element>[];
    final pathElement = paths.length > 1 ? paths[1] : null;
    final d = pathElement?.attributes['d'];
    if (d == null || d.length <= 9) {
      throw Exception('the loading animation frame carries no readable path');
    }

    return d
        .substring(9)
        .split('C')
        .map((segment) {
          final cleaned = segment.replaceAll(RegExp(r'[^\d]+'), ' ').trim();
          if (cleaned.isEmpty) return <int>[];
          // tryParse, not parse: a decimal or a negative coordinate (X's paths
          // do use them) would otherwise make the whole derivation fatal.
          return cleaned
              .split(RegExp(r'\s+'))
              .where((s) => s.isNotEmpty)
              .map(int.tryParse)
              .whereType<int>()
              .toList();
        })
        .where((row) => row.isNotEmpty)
        .toList();
  }

  static double _solve(
    double value,
    double minVal,
    double maxVal,
    bool rounding,
  ) {
    final result = value * (maxVal - minVal) / 255.0 + minVal;
    return rounding ? result.floor().toDouble() : roundTo2(result);
  }

  static String _animate(List<int> frames, double targetTime) {
    final fromColor = [
      frames[0].toDouble(),
      frames[1].toDouble(),
      frames[2].toDouble(),
      1.0,
    ];
    final toColor = [
      frames[3].toDouble(),
      frames[4].toDouble(),
      frames[5].toDouble(),
      1.0,
    ];
    final fromRotation = [0.0];
    final toRotation = [_solve(frames[6].toDouble(), 60.0, 360.0, true)];

    final framesTail = frames.sublist(7);
    final curves = framesTail
        .asMap()
        .entries
        .map((e) => _solve(e.value.toDouble(), isOdd(e.key), 1.0, false))
        .toList();

    final cubic = Cubic(curves);
    final val = cubic.getValue(targetTime);

    var color = interpolate(fromColor, toColor, val);
    color = color.map((v) => v.clamp(0.0, 255.0)).toList();

    final rotation = interpolate(fromRotation, toRotation, val);
    final matrix = convertRotationToMatrix(rotation[0]);

    final strArr = <String>[];
    for (int i = 0; i < color.length - 1; i++) {
      strArr.add(color[i].round().toRadixString(16));
    }
    for (final value in matrix) {
      double rounded = roundTo2(value);
      if (rounded < 0) rounded = -rounded;
      final hexValue = floatToHex(rounded);
      if (hexValue.startsWith('.')) {
        strArr.add('0$hexValue'.toLowerCase());
      } else if (hexValue.isNotEmpty) {
        strArr.add(hexValue);
      } else {
        strArr.add('0');
      }
    }
    strArr.addAll(['0', '0']);

    return strArr.join().replaceAll(RegExp(r'[.\-]'), '');
  }

  static String _computeAnimationKey({
    required List<int> keyBytes,
    required int rowIndex,
    required List<int> keyBytesIndices,
    required html_dom.Document homePageDoc,
  }) {
    // rowIndex and the indices come from a regex over a chunk X owns, and the
    // capture allows two digits — so an index up to 99 against a key that may
    // be shorter. Validate rather than RangeError.
    if (rowIndex < 0 || rowIndex >= keyBytes.length) {
      throw Exception(
        'animation key row index $rowIndex is outside the ${keyBytes.length}-byte key',
      );
    }
    if (keyBytesIndices.any((i) => i < 0 || i >= keyBytes.length)) {
      throw Exception(
        'animation key indices are outside the ${keyBytes.length}-byte key',
      );
    }
    if (keyBytesIndices.isEmpty) {
      throw Exception(
        'no animation key indices were found in the script chunk',
      );
    }

    const totalTime = 4096;
    final frameRowIndex = keyBytes[rowIndex] % 16;
    // The fold starts at 1, so an empty list would silently yield a wrong key
    // rather than an error — guarded above.
    final frameTimeProduct = keyBytesIndices.fold<int>(
      1,
      (acc, idx) => acc * (keyBytes[idx] % 16),
    );
    final frameTime = jsRound(frameTimeProduct / 10.0) * 10;

    final arr = _get2dArray(keyBytes, homePageDoc);
    if (frameRowIndex >= arr.length) {
      throw Exception(
        'the animation frame row $frameRowIndex is missing (only ${arr.length} rows)',
      );
    }
    final frameRow = arr[frameRowIndex];
    final targetTime = frameTime / totalTime;
    return _animate(frameRow, targetTime.toDouble());
  }
}
