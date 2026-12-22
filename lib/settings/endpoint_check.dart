import 'package:material_ui/material_ui.dart';
import 'package:quax/catcher/exceptions.dart';
import 'package:quax/client/accounts.dart';
import 'package:quax/client/client.dart';
import 'package:quax/client/endpoint_probe.dart';
import 'package:quax/generated/l10n.dart';

/// Runs every registered read once, in-app, against the active session: the
/// only way to tell a rotated queryId (404), a dead session (401) and a bad
/// signature (403) apart for the operations that need a login.
class EndpointCheckScreen extends StatefulWidget {
  const EndpointCheckScreen({super.key});

  @override
  State<EndpointCheckScreen> createState() => _EndpointCheckScreenState();
}

enum _Outcome {
  pending,
  running,
  ok,
  moved,
  sessionExpired,
  rateLimited,
  blocked,
  network,
  unknown,
}

class _RowState {
  _Outcome outcome = _Outcome.pending;
  String detail = '';
  int? elapsedMs;
}

class _EndpointCheckScreenState extends State<EndpointCheckScreen> {
  Map<String, EndpointProbeCase> _cases = const {};
  final Map<String, _RowState> _rows = {};
  String? _fatal;
  String? _handle;
  bool _running = false;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  Future<void> _prepare() async {
    final account = await getActiveAccount();
    if (!mounted) return;
    final screenName = account?.screenName;
    if (account == null || screenName == null || screenName.isEmpty) {
      setState(() => _fatal = L10n.current.endpoint_check_needs_account);
      return;
    }

    var userId = account.userId;
    if (userId == null) {
      try {
        final profile = await Twitter.getProfileByScreenName(screenName);
        final id = profile.user.idStr;
        if (id != null && id.isNotEmpty) {
          userId = id;
          await setActiveAccountUserId(id, expectedAccountId: account.id);
        }
      } on Object {
        // The profile read is one of the checks itself; without an id the
        // user-scoped operations are left out instead of failing every row.
      }
    }
    if (!mounted) return;

    final cases = endpointProbeCases(screenName: screenName, userId: userId);
    setState(() {
      _handle = screenName;
      _cases = cases;
      _rows
        ..clear()
        ..addEntries(cases.keys.map((key) => MapEntry(key, _RowState())));
    });
  }

  Future<void> _runAll() async {
    if (_running || _cases.isEmpty) return;
    setState(() => _running = true);

    for (final entry in _cases.entries.toList()) {
      if (!mounted) return;
      setState(() => _rows[entry.key]!.outcome = _Outcome.running);
      final started = DateTime.now();
      _Outcome outcome;
      String detail;
      try {
        final result = await entry.value.run();
        outcome = _Outcome.ok;
        detail = result.summary;
      } on Object catch (error) {
        outcome = _classify(error);
        detail = _describe(error);
      }
      final elapsed = DateTime.now().difference(started).inMilliseconds;
      if (!mounted) return;
      setState(() {
        final row = _rows[entry.key]!;
        row.outcome = outcome;
        row.detail = detail;
        row.elapsedMs = elapsed;
      });
      // Space the requests out: a burst of GraphQL reads is what a script does.
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    if (mounted) setState(() => _running = false);
  }

  _Outcome _classify(Object error) {
    if (error is RateLimitedException) return _Outcome.rateLimited;
    if (error is NoWorkingAccountException) return _Outcome.sessionExpired;
    if (error is NoAccountAvailableException) {
      return _outcomeForStatus(error.statusCode);
    }
    if (error is HttpException) return _outcomeForStatus(error.statusCode);
    return _Outcome.network;
  }

  _Outcome _outcomeForStatus(int? status) => switch (status) {
    401 => _Outcome.sessionExpired,
    403 => _Outcome.blocked,
    404 => _Outcome.moved,
    429 => _Outcome.rateLimited,
    null => _Outcome.network,
    _ => _Outcome.unknown,
  };

  String _describe(Object error) {
    final text = error.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    return text.length <= 160 ? text : '${text.substring(0, 157)}...';
  }

  String _label(L10n l10n, _Outcome outcome) => switch (outcome) {
    _Outcome.pending => l10n.check_pending,
    _Outcome.running => l10n.check_running,
    _Outcome.ok => l10n.check_ok,
    _Outcome.moved => l10n.check_endpoint_moved,
    _Outcome.sessionExpired => l10n.check_session_expired,
    _Outcome.rateLimited => l10n.check_rate_limited,
    _Outcome.blocked => l10n.check_blocked,
    _Outcome.network => l10n.check_network,
    _Outcome.unknown => l10n.check_unknown,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    final fatal = _fatal;

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.endpoint_checks),
        actions: [
          IconButton(
            icon: _running
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.play_arrow),
            tooltip: l10n.endpoint_check_run,
            onPressed: _running || fatal != null || _cases.isEmpty
                ? null
                : _runAll,
          ),
        ],
      ),
      body: fatal != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(fatal, textAlign: TextAlign.center),
              ),
            )
          : ListView(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.endpoint_checks_description,
                        style: theme.textTheme.bodyMedium,
                      ),
                      if (_handle != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            '@$_handle',
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                    ],
                  ),
                ),
                for (final entry in _cases.entries)
                  _rowTile(l10n, entry.key, _rows[entry.key] ?? _RowState()),
              ],
            ),
    );
  }

  Widget _rowTile(L10n l10n, String operation, _RowState row) {
    final scheme = Theme.of(context).colorScheme;
    final failed =
        row.outcome != _Outcome.pending &&
        row.outcome != _Outcome.running &&
        row.outcome != _Outcome.ok;
    return ListTile(
      dense: true,
      title: Text(operation),
      subtitle: row.detail.isEmpty
          ? null
          : Text(row.detail, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (row.elapsedMs != null)
            Text(
              '${row.elapsedMs} ms',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          const SizedBox(width: 8),
          Text(
            _label(l10n, row.outcome),
            style: TextStyle(
              fontSize: 12,
              color: failed ? scheme.error : scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
