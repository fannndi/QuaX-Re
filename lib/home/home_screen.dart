import 'package:material_ui/material_ui.dart';
import 'package:pref/pref.dart';
import 'package:quax/app/design_tokens.dart';
import 'package:provider/provider.dart';
import 'package:quax/constants.dart';
import 'package:quax/downloads/downloads_badge.dart';
import 'package:quax/downloads/downloads_screen.dart';
import 'package:quax/generated/l10n.dart';
import 'package:quax/group/feed_refresh_controller.dart';
import 'package:quax/home/_feed.dart';
import 'package:quax/home/home_events.dart';
import 'package:quax/likes/likes_screen.dart';

typedef NavigationTitleBuilder = String Function(BuildContext context);

class NavigationPage {
  final String id;
  final NavigationTitleBuilder titleBuilder;
  final Widget icon;
  final Widget selectedIcon;

  NavigationPage(this.id, this.titleBuilder, this.icon, this.selectedIcon);
}

/// The fork's whole navigation: Download, Home (For You / Following) and Like,
/// with Home centered like a home button. Settings and search live in the
/// screen app bars — the app stays three tabs wide.
final List<NavigationPage> defaultHomePages = [
  NavigationPage(
    'downloads',
    (c) => L10n.of(c).downloads,
    const DownloadsNavBadge(child: Icon(Icons.download_outlined)),
    const DownloadsNavBadge(child: Icon(Icons.download)),
  ),
  NavigationPage(
    'feed',
    (c) => L10n.of(c).home,
    const Icon(Icons.home_outlined),
    const Icon(Icons.home),
  ),
  NavigationPage(
    'likes',
    (c) => L10n.of(c).likes,
    const Icon(Icons.favorite_border_outlined),
    const Icon(Icons.favorite),
  ),
];

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    // Only the navigation-label toggle is watched (below, by key); listening
    // to the whole PrefService here rebuilt the whole home tab on every pref
    // write anywhere in the app.
    return _HomeScreen(prefs: PrefService.of(context, listen: false));
  }
}

class _HomeScreen extends StatefulWidget {
  final BasePrefService prefs;

  const _HomeScreen({required this.prefs});

  @override
  State<_HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<_HomeScreen> {
  // The starting nav tab is fixed; the For You / Following sub-tab is still
  // remembered in optionHomeDefaultFeedTab by _feed.dart.
  late final int _initialPage = defaultHomePages.indexWhere(
    (page) => page.id == 'feed',
  );

  @override
  Widget build(BuildContext context) {
    return ScaffoldWithBottomNavigation(
      pages: defaultHomePages,
      prefs: widget.prefs,
      initialPage: _initialPage,
      builder: (scrollControllers) {
        return List.generate(defaultHomePages.length, (index) {
          switch (defaultHomePages[index].id) {
            case 'feed':
              return FeedScreen(scrollController: scrollControllers[index]!);
            case 'downloads':
              return DownloadsTab(
                prefs: widget.prefs,
                scrollController: scrollControllers[index]!,
              );
            case 'likes':
              return LikesScreen(scrollController: scrollControllers[index]!);
            default:
              return const SizedBox.shrink();
          }
        });
      },
    );
  }
}

class ScaffoldWithBottomNavigation extends StatefulWidget {
  final List<NavigationPage> pages;
  final BasePrefService prefs;
  final int initialPage;
  final List<Widget> Function(Map<int, ScrollController> scrollControllers)
  builder;

  const ScaffoldWithBottomNavigation({
    super.key,
    required this.pages,
    required this.prefs,
    required this.initialPage,
    required this.builder,
  });

  @override
  State<ScaffoldWithBottomNavigation> createState() =>
      _ScaffoldWithBottomNavigationState();
}

class _ScaffoldWithBottomNavigationState
    extends State<ScaffoldWithBottomNavigation> {
  late PageController _pageController;
  late int _currentPage;
  final Map<int, ScrollController> _scrollControllers = {};
  final FeedRefreshController _feedRefreshController = FeedRefreshController();
  bool _showLabels = false;

  void _onShowLabelsChanged() {
    if (!mounted) return;
    setState(
      () => _showLabels =
          widget.prefs.get<bool>(optionShowNavigationLabels) ?? false,
    );
  }

  @override
  void initState() {
    super.initState();
    _currentPage = widget.initialPage;
    _pageController = PageController(initialPage: widget.initialPage);
    _showLabels = widget.prefs.get<bool>(optionShowNavigationLabels) ?? false;
    widget.prefs.addKeyListener(
      optionShowNavigationLabels,
      _onShowLabelsChanged,
    );
    for (int i = 0; i < widget.pages.length; i++) {
      _scrollControllers[i] = ScrollController();
    }
  }

  @override
  void didUpdateWidget(covariant ScaffoldWithBottomNavigation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.prefs != widget.prefs) {
      oldWidget.prefs.removeKeyListener(
        optionShowNavigationLabels,
        _onShowLabelsChanged,
      );
      widget.prefs.addKeyListener(
        optionShowNavigationLabels,
        _onShowLabelsChanged,
      );
      _showLabels =
          widget.prefs.get<bool>(optionShowNavigationLabels) ?? false;
    }
    if (widget.pages.length != oldWidget.pages.length) {
      // Dispose controllers that are no longer needed.
      _scrollControllers.keys
          .where((k) => k >= widget.pages.length)
          .toList()
          .forEach((k) {
            _scrollControllers[k]?.dispose();
            _scrollControllers.remove(k);
          });
      // Create controllers for new pages.
      for (int i = 0; i < widget.pages.length; i++) {
        if (!_scrollControllers.containsKey(i)) {
          _scrollControllers[i] = ScrollController();
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final showLabels = _showLabels;
    return Scaffold(
      body: Provider<FeedRefreshController>.value(
        value: _feedRefreshController,
        child: PageView(
          controller: _pageController,
          onPageChanged: (page) {
            setState(() {
              _currentPage = page;
            });
            if (widget.pages[page].id == 'feed') {
              homeFeedSelected.value++;
            }
          },
          children: widget.builder(_scrollControllers),
        ),
      ),
      bottomNavigationBar: Theme(
        data: Theme.of(context).copyWith(
          navigationBarTheme: Theme.of(context).navigationBarTheme
              .copyWith(height: showLabels ? 76 : AppSize.navBar),
        ),
        child: NavigationBar(
          selectedIndex: _currentPage,
          labelBehavior: showLabels
              ? NavigationDestinationLabelBehavior.alwaysShow
              : NavigationDestinationLabelBehavior.alwaysHide,
          // No backgroundColor/indicatorColor/shadowColor/height overrides: the
          // theme already defines a real Material 3 nav bar (surface background,
          // a surfaceContainerHighest pill, 64dp). Overriding all four to
          // transparent made the bar paint nothing and left the selected tab with
          // no visual indicator at all — the only cue was the icon glyph swap.
          destinations: widget.pages
              .map(
                (page) => NavigationDestination(
                  icon: page.icon,
                  selectedIcon: page.selectedIcon,
                  label: page.titleBuilder(context),
                ),
              )
              .toList(),
          onDestinationSelected: (index) async {
            if (index == _currentPage) {
              final tappedId = widget.pages[index].id;
              if (tappedId == "feed" || tappedId == "likes") {
                final scrollController = _scrollControllers[_currentPage];
                // A tab whose list is not mounted (the Like tab showing another
                // sub-tab) has nothing to scroll back up.
                if (scrollController != null && scrollController.hasClients) {
                  await scrollController.animateTo(
                    0,
                    duration: const Duration(seconds: 1),
                    curve: Curves.easeInOut,
                  );
                }
                // ...and the list itself. The outer NestedScrollView controller
                // above only collapses the app bar; the feed's own list keeps the
                // reader's position, which made "tap Home to go to top" do half
                // its job. FeedRefreshController is the seam the body registered
                // its real scroll-to-top on. Only Home has that seam: the Like
                // tab owns its own controller, and calling this from there
                // scrolled the hidden Home feed instead.
                if (tappedId == "feed") _feedRefreshController.scrollToTop();
              }
            }
            _pageController.jumpToPage(index);
          },
        ),
      ),
    );
  }

  @override
  void dispose() {
    widget.prefs.removeKeyListener(
      optionShowNavigationLabels,
      _onShowLabelsChanged,
    );
    _pageController.dispose();
    for (final controller in _scrollControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }
}
