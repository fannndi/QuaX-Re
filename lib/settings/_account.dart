import 'package:material_ui/material_ui.dart';
import 'package:pref/pref.dart';
import 'package:quax/client/account_tile.dart';
import 'package:quax/client/accounts.dart';
import 'package:quax/client/client.dart';
import 'package:quax/client/login_webview.dart';
import 'package:quax/constants.dart';
import 'package:quax/database/entities.dart';
import 'package:quax/generated/l10n.dart';
import 'package:quax/profile/_likes.dart';
import 'package:quax/profile/profile.dart';
import 'package:quax/settings/account_backup.dart';
import 'package:quax/ui/errors.dart';

/// The accounts screen: add an account, delete one (swipe), pick the one the
/// app talks to — and jump into your own profile or your likes.
class SettingsAccountFragment extends StatefulWidget {
  const SettingsAccountFragment({super.key});

  @override
  State<SettingsAccountFragment> createState() => _SettingsAccountFragment();
}

class _SettingsAccountFragment extends State<SettingsAccountFragment> {
  late Future<List<Account>> _accountsFuture;
  bool _openingLikes = false;
  final Set<String> _checking = {};

  @override
  void initState() {
    super.initState();
    _accountsFuture = getAccounts();
  }

  void _reloadAccounts() {
    if (!mounted) return;
    setState(() => _accountsFuture = getAccounts());
  }

  Future<void> _activate(Account account) async {
    await setActiveAccount(account.id);
    _reloadAccounts();
  }

  Future<void> _relogin() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const TwitterLoginWebview()),
    );
    _reloadAccounts();
  }

  void _openProfile(Account account) {
    final screenName = account.screenName;
    if (screenName == null) return;
    Navigator.pushNamed(
      context,
      routeProfile,
      arguments: ProfileScreenArguments.fromScreenName(screenName, 0),
    );
  }

  /// One authenticated read as this very account, so a dead session, a rotated
  /// queryId and a rate limit are reported as what they are instead of all
  /// looking like "account broken".
  Future<void> _check(Account account) async {
    if (_checking.contains(account.id)) return;
    setState(() => _checking.add(account.id));
    final result = await Twitter.checkAccount(account);
    if (!mounted) return;
    setState(() => _checking.remove(account.id));
    _reloadAccounts();
    final l10n = L10n.of(context);
    final (icon, message) = switch (result.status) {
      AccountCheckStatus.ok => ('✅', l10n.account_check_ok),
      AccountCheckStatus.sessionExpired => (
        '🔒',
        l10n.account_check_session_expired,
      ),
      AccountCheckStatus.endpointMoved => (
        '🧭',
        l10n.account_check_endpoint_moved,
      ),
      AccountCheckStatus.rateLimited => ('⏳', l10n.account_check_rate_limited),
      AccountCheckStatus.blocked => ('🚫', l10n.account_check_blocked),
      AccountCheckStatus.network => ('📡', l10n.account_check_network),
      AccountCheckStatus.noHandle => ('❓', l10n.account_check_no_handle),
      AccountCheckStatus.unknown => ('❓', l10n.account_check_unknown),
    };
    showSnackBar(context, icon: icon, message: message);
  }

  /// Opens the X likes timeline of the active account (private data: X answers
  /// this only for the requesting account itself).
  Future<void> _openMyLikes() async {
    if (_openingLikes) return;
    setState(() => _openingLikes = true);
    try {
      final active = await getActiveAccount();
      final screenName = active?.screenName;
      if (screenName == null || !mounted) return;

      final profile = await Twitter.getProfileByScreenName(screenName);
      if (!mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ProfileLikesScreen(user: profile.user),
        ),
      );
    } catch (_) {
      if (mounted) {
        showSnackBar(
          context,
          icon: '🙊',
          message: L10n.of(context).oops_something_went_wrong,
        );
      }
    } finally {
      if (mounted) setState(() => _openingLikes = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(L10n.current.account),
        actions: [
          IconButton(
            icon: _openingLikes
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.favorite_border),
            tooltip: L10n.current.favorites,
            onPressed: _openingLikes ? null : _openMyLikes,
          ),
          IconButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const TwitterLoginWebview()),
            ),
            icon: const Icon(Icons.add),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: FutureBuilder(
              future: _accountsFuture,
              builder: (BuildContext listContext, AsyncSnapshot snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const LinearProgressIndicator();
                }

                if (snapshot.hasError) {
                  return Center(
                    child: TextButton(
                      onPressed: _reloadAccounts,
                      child: Text(L10n.of(context).retry),
                    ),
                  );
                }

                final List<Account> data = snapshot.data ?? const <Account>[];
                if (data.isEmpty) {
                  return const SizedBox.shrink();
                }

                return ListView.builder(
                  padding: const EdgeInsets.all(16),
                  itemCount: data.length,
                  itemBuilder: (BuildContext itemContext, int index) {
                    final account = data[index];
                    return Dismissible(
                      key: ValueKey(account.id),
                      confirmDismiss: (DismissDirection direction) async {
                        return await showDialog<bool>(
                              context: context,
                              builder: (dialogContext) => AlertDialog(
                                title: Text(
                                  L10n.of(dialogContext).are_you_sure,
                                ),
                                content: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(L10n.of(dialogContext).delete),
                                    const SizedBox(height: 8),
                                    Text(
                                      L10n.of(dialogContext)
                                          .account_delete_local_likes,
                                    ),
                                  ],
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.pop(dialogContext, false),
                                    child: Text(L10n.of(dialogContext).cancel),
                                  ),
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.pop(dialogContext, true),
                                    child: Text(L10n.of(dialogContext).delete),
                                  ),
                                ],
                              ),
                            ) ??
                            false;
                      },
                      onDismissed: (DismissDirection direction) async {
                        await deleteAccountAndLocalLikes(account.id);
                        if (context.mounted) {
                          await PrefService.of(
                            context,
                            listen: false,
                          ).set<bool>(optionAccountVaultDirty, true);
                        }
                        _reloadAccounts();
                      },
                      child: Card(
                        child: AccountTile(
                          key: ValueKey(account.id),
                          account: account,
                          onTap: account.isActive
                              ? null
                              : () => _activate(account),
                          onRelogin: _relogin,
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: _checking.contains(account.id)
                                    ? const SizedBox(
                                        width: 20,
                                        height: 20,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      )
                                    : const Icon(
                                        Icons.health_and_safety_outlined,
                                      ),
                                tooltip: L10n.of(context).account_check,
                                onPressed: _checking.contains(account.id)
                                    ? null
                                    : () => _check(account),
                              ),
                              IconButton(
                                icon: const Icon(Icons.person_outline),
                                onPressed: () => _openProfile(account),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.lock_outline),
            title: Text(L10n.of(context).account_backup),
            subtitle: Text(
              L10n.of(context).account_backup_description,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const AccountBackupScreen()),
            ),
          ),
        ],
      ),
    );
  }
}
