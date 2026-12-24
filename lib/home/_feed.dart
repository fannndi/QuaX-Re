import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:pref/pref.dart';
import 'package:provider/provider.dart';
import 'package:quax/client/active_account_button.dart';
import 'package:quax/client/accounts.dart';
import 'package:quax/constants.dart';
import 'package:quax/home/_following.dart';
import 'package:quax/home/_for_you.dart';
import 'package:quax/home/home_events.dart';
import 'package:quax/home/home_feed_filter.dart';
import 'package:quax/tweet/paginated_tweet_list.dart';
import 'package:quax/generated/l10n.dart';
import 'package:quax/group/_feed_shell.dart';
import 'package:quax/group/feed_refresh_controller.dart';
import 'package:quax/search/search.dart';
import 'package:quax/ui/app_bars.dart';
import 'package:quax/ui/errors.dart';

typedef FeedTabTitleBuilder = String Function(BuildContext context);

enum FeedTab { foryou, following }

class FeedTabOption {
  final FeedTab id;
  final FeedTabTitleBuilder titleBuilder;

  FeedTabOption(this.id, this.titleBuilder);
}

final List<FeedTabOption> feedTabs = [
  FeedTabOption(FeedTab.foryou, (c) => L10n.of(c).foryou),
  FeedTabOption(FeedTab.following, (c) => L10n.of(c).following),
];

FeedTab feedTabFromId(String? id) => FeedTab.values.firstWhere(
  (e) => e.name == id,
  orElse: () => FeedTab.foryou,
);

/// The two home feed controllers and the account-switch reset they share.
class HomeFeeds {
  final TweetFeedController forYou = TweetFeedController();
  final TweetFeedController following = TweetFeedController(
    mergeOnRefresh: true,
  );

  /// Switching the active account speaks for a different timeline: drop both
  /// feeds instead of merging the new first page on top of the previous
  /// login's posts.
  void resetForAccountSwitch() => _resetBoth();

  /// Home filter preferences changed: reload both timelines with the new rules.
  void resetForFilterChange() => _resetBoth();

  void _resetBoth() {
    forYou.reset();
    following.reset();
  }

  void dispose() {
    following.dispose();
    forYou.dispose();
  }
}

class FeedScreen extends StatefulWidget {
  final ScrollController scrollController;

  const FeedScreen({super.key, required this.scrollController});

  @override
  State<FeedScreen> createState() => _FeedScreenState();
}

class _FeedScreenState extends State<FeedScreen>
    with SingleTickerProviderStateMixin {
  final HomeFeeds _feeds = HomeFeeds();
  TabController? _tabController;
  FeedRefreshController? _refreshController;
  BasePrefService? _filterPrefs;
  Timer? _filterReloadTimer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    try {
      _refreshController = context.read<FeedRefreshController>();
    } on ProviderNotFoundException {
      _refreshController = null;
    }
    _attachHomeFilterPrefs(PrefService.of(context, listen: false));
  }

  void _attachHomeFilterPrefs(BasePrefService prefs) {
    if (identical(prefs, _filterPrefs)) return;
    _detachHomeFilterPrefs();
    _filterPrefs = prefs;
    for (final key in homeFeedFilterPrefKeys) {
      prefs.addKeyListener(key, _onHomeFilterChanged);
    }
  }

  void _detachHomeFilterPrefs() {
    final prefs = _filterPrefs;
    if (prefs == null) return;
    for (final key in homeFeedFilterPrefKeys) {
      prefs.removeKeyListener(key, _onHomeFilterChanged);
    }
    _filterPrefs = null;
  }

  void _onHomeFilterChanged() {
    _filterReloadTimer?.cancel();
    _filterReloadTimer = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      _feeds.resetForFilterChange();
    });
  }

  @override
  void initState() {
    super.initState();
    accountsRevision.addListener(_onAccountsChanged);
    // Coming back to the Home tab after a while refreshes the active feed once,
    // keeping the return just as fresh as a resume.
    homeFeedSelected.addListener(_onHomeSelected);
  }

  DateTime _lastAutoRefreshAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Refreshes the visible feed through the same RefreshIndicator path as the
  /// app-bar button and pull-to-refresh, so a scrolled list holds new posts
  /// behind the pill instead of being replaced in place.
  void _refreshActiveFeed() {
    final controller = _tabController;
    if (controller == null) return;
    final id = feedTabs[controller.index].id.name;
    final refresh = _refreshController;
    if (refresh == null) {
      (controller.index == 0 ? _feeds.forYou : _feeds.following).softRefresh();
      return;
    }
    refresh.activeFeedId = id;
    unawaited(refresh.refresh());
  }

  void _onHomeSelected() {
    if (DateTime.now().difference(_lastAutoRefreshAt) <
        const Duration(minutes: 1)) {
      return;
    }
    _lastAutoRefreshAt = DateTime.now();

    final controller = _tabController;
    if (controller == null) return;
    final feed = controller.index == 0 ? _feeds.forYou : _feeds.following;
    if (feed.hasItems) {
      _refreshActiveFeed();
    }
  }

  void _onAccountsChanged() {
    _feeds.resetForAccountSwitch();

    if (!mounted) return;
    // Recreating the feed widgets drops their local state too: the held-back
    // "new posts" page, the scroll-restore flag and the scroll offset belong
    // to the account that is gone.
    setState(() {});

    final handle = activeAccount.value?.handle;
    if (handle != null) {
      showSnackBar(
        context,
        icon: '👤',
        message: L10n.of(context).account_switched(handle),
      );
    }
  }

  @override
  void dispose() {
    accountsRevision.removeListener(_onAccountsChanged);
    homeFeedSelected.removeListener(_onHomeSelected);
    _filterReloadTimer?.cancel();
    _detachHomeFilterPrefs();
    _tabController?.dispose();
    _feeds.dispose();
    super.dispose();
  }

  TabController _createTabController(BasePrefService prefs) {
    final stored = feedTabFromId(prefs.get<String>(optionHomeDefaultFeedTab));
    final initialIndex = feedTabs
        .indexWhere((e) => e.id == stored)
        .clamp(0, feedTabs.length - 1);
    final controller = TabController(
      length: feedTabs.length,
      vsync: this,
      initialIndex: initialIndex,
    );
    controller.addListener(() {
      if (!controller.indexIsChanging) {
        // Straight to SharedPreferences: the tab already moved, and set()
        // notifies PrefService (an InheritedNotifier), rebuilding the whole
        // three-tab PageView and every visible card on each switch.
        final id = feedTabs[controller.index].id.name;
        if (prefs is PrefServiceShared) {
          prefs.sharedPreferences.setString(
            '${prefs.prefix}$optionHomeDefaultFeedTab',
            id,
          );
        } else {
          prefs.set<String>(optionHomeDefaultFeedTab, id);
        }
        _refreshController?.activeFeedId = id;
      }
    });
    _refreshController?.activeFeedId = feedTabs[initialIndex].id.name;
    return controller;
  }

  @override
  Widget build(BuildContext context) {
    final BasePrefService prefs = PrefService.of(context);
    final tabController = _tabController ??= _createTabController(prefs);
    _refreshController?.activeFeedId = feedTabs[tabController.index].id.name;

    return GroupFeedShell(
      scrollController: widget.scrollController,
      leading: const ActiveAccountButton(),
      titleBuilder: (context) => Text(L10n.of(context).home),
      bottom: appBarBottom(
        AppTabsRow(
          tabBar: TabBar(
            controller: tabController,
            tabs: feedTabs
                .map((e) => Tab(text: e.titleBuilder(context)))
                .toList(),
            onTap: (index) {
              // Tapping the already-active tab refreshes that feed (X-style).
              if (index != tabController.index ||
                  tabController.indexIsChanging) {
                return;
              }
              _refreshActiveFeed();
            },
          ),
          actions: [
            IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: L10n.of(context).refresh,
              onPressed: () async =>
                  await context.read<FeedRefreshController>().refresh(),
            ),
          ],
        ),
      ),
      actionsBuilder: (context) {
        // Home feeds are read-only: every secondary door (search, settings)
        // lives in this app bar. The account itself is the leading avatar.
        return [
          IconButton(
            icon: const Icon(Icons.smart_display_outlined),
            tooltip: L10n.of(context).videos,
            onPressed: () => Navigator.pushNamed(context, routeVideos),
          ),
          IconButton(
            icon: const Icon(Icons.search),
            tooltip: L10n.of(context).search,
            onPressed: () => Navigator.pushNamed(
              context,
              routeSearch,
              arguments: SearchArguments(0),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: L10n.of(context).settings,
            onPressed: () => Navigator.pushNamed(context, routeSettings),
          ),
        ];
      },
      bodyBuilder: (context) {
        // Keyed by the account revision: on a switch the feed widgets (and
        // their scroll offset, pill and restore flags) are built fresh for the
        // new login instead of carrying the previous account's reading state.
        final revision = accountsRevision.value;
        final accountId = activeAccount.value?.id;
        return TabBarView(
          controller: tabController,
          children: [
            ForYouTweets(
              _feeds.forYou,
              key: ValueKey('foryou.$revision'),
              accountId: accountId,
            ),
            FollowingTweets(
              _feeds.following,
              key: ValueKey('following.$revision'),
              accountId: accountId,
            ),
          ],
        );
      },
    );
  }
}
