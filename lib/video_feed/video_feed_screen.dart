import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pref/pref.dart';
import 'package:quax/app/design_tokens.dart';
import 'package:quax/app/theme.dart';
import 'package:quax/catcher/exceptions.dart';
import 'package:quax/client/accounts.dart';
import 'package:quax/constants.dart';
import 'package:quax/generated/l10n.dart';
import 'package:quax/tweet/tweet_context_scope.dart';
import 'package:quax/ui/errors.dart';
import 'package:quax/video_feed/video_feed_arguments.dart';
import 'package:quax/video_feed/video_feed_controls.dart';
import 'package:quax/video_feed/video_feed_item.dart';
import 'package:quax/video_feed/video_feed_model.dart';
import 'package:quax/video_feed/video_feed_page.dart';

/// Route wrapper: the seed tweet comes from the route arguments, so the page
/// can open on the clip the reader actually tapped.
class VideoFeedScreen extends StatelessWidget {
  const VideoFeedScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final arguments = ModalRoute.of(context)?.settings.arguments;
    return _VideoFeedScreen(
      arguments: arguments is VideoFeedArguments ? arguments : null,
    );
  }
}

class _VideoFeedScreen extends StatefulWidget {
  final VideoFeedArguments? arguments;

  const _VideoFeedScreen({this.arguments});

  @override
  State<_VideoFeedScreen> createState() => _VideoFeedScreenState();
}

class _VideoFeedScreenState extends State<_VideoFeedScreen> {
  late final VideoFeedController _feed;
  late final PageController _pageController;
  final Set<String> _revealed = {};
  ThemeData? _reelTheme;
  int _currentIndex = 0;

  @override
  void initState() {
    super.initState();
    final args = widget.arguments;
    final seed = args?.initialTweet == null
        ? null
        : VideoFeedItem.fromTweet(
            args!.initialTweet!,
            preferredMediaIndex: args.initialMediaIndex,
          );
    _feed = VideoFeedController(seed: seed);
    _pageController = PageController();
    accountsRevision.addListener(_onAccountsChanged);
    unawaited(_loadMore());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reelTheme ??= buildAppTheme(
      brightness: Brightness.dark,
      seedColor: AppPalette.graphiteSeed,
      trueBlack: true,
      disableAnimations:
          PrefService.of(
            context,
            listen: false,
          ).get<bool>(optionDisableAnimations) ??
          false,
    );
  }

  @override
  void dispose() {
    accountsRevision.removeListener(_onAccountsChanged);
    _feed.dispose();
    _pageController.dispose();
    super.dispose();
  }

  void _onAccountsChanged() {
    if (!mounted) return;
    unawaited(_refresh());
  }

  Future<void> _loadMore() async {
    if (_feed.loading || !_feed.hasMore) return;
    setState(() {});
    await _feed.loadMore();
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    _feed.refresh();
    _currentIndex = 0;
    if (_pageController.hasClients) _pageController.jumpToPage(0);
    if (mounted) setState(() {});
    await _loadMore();
  }

  void _onPageChanged(int index) {
    setState(() => _currentIndex = index);
    if (index >= _feed.items.length - 2) unawaited(_loadMore());
  }

  @override
  Widget build(BuildContext context) {
    final theme = _reelTheme;
    if (theme == null) return const SizedBox.shrink();

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: Colors.black,
        systemNavigationBarIconBrightness: Brightness.light,
        systemNavigationBarDividerColor: Colors.transparent,
        systemNavigationBarContrastEnforced: false,
      ),
      child: Theme(
        data: theme,
        child: TweetContextScope(
          child: Scaffold(
            backgroundColor: Colors.black,
            body: SizedBox.expand(
              child: Stack(
                children: [
                  Positioned.fill(child: _buildContent(context)),
                  _buildTopGradient(),
                  _buildTopBar(context),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildContent(BuildContext context) {
    final items = _feed.items;
    final l10n = L10n.of(context);

    if (items.isEmpty) {
      if (_feed.loading) return const ReelLoading();
      if (_feed.error != null) {
        return _buildError(context, _feed.error!, _refresh);
      }
      if (_feed.hasMore) {
        return ReelMessage(
          icon: Icons.expand_more,
          message: l10n.video_feed_load_more,
          actionLabel: l10n.video_feed_load_more,
          onAction: _loadMore,
        );
      }
      return ReelMessage(
        icon: Icons.videocam_off_outlined,
        message: l10n.video_feed_empty,
        actionLabel: l10n.refresh,
        onAction: _refresh,
      );
    }

    return PageView.builder(
      controller: _pageController,
      scrollDirection: Axis.vertical,
      itemCount: items.length + 1,
      onPageChanged: _onPageChanged,
      itemBuilder: (context, index) {
        if (index >= items.length) return _buildTailPage(context);

        final item = items[index];
        return VideoFeedPage(
          key: ValueKey(item.key),
          item: item,
          active: index == _currentIndex,
          revealed: _revealed.contains(item.key),
          onReveal: () => setState(() => _revealed.add(item.key)),
        );
      },
    );
  }

  Widget _buildTailPage(BuildContext context) {
    final l10n = L10n.of(context);
    if (_feed.loading) return const ReelLoading();
    if (_feed.error != null) {
      return _buildError(context, _feed.error!, _loadMore);
    }
    if (_feed.hasMore) {
      return ReelMessage(
        icon: Icons.expand_more,
        message: l10n.video_feed_load_more,
        actionLabel: l10n.video_feed_load_more,
        onAction: _loadMore,
      );
    }
    return ReelMessage(
      icon: Icons.check_circle_outline,
      message: l10n.video_feed_end,
      actionLabel: l10n.refresh,
      onAction: _refresh,
    );
  }

  /// Rate limits and dead logins get the same actionable widgets as every
  /// other screen; only unclassified failures fall back to the plain message.
  Widget _buildError(
    BuildContext context,
    Object error,
    Future<void> Function() onRetry,
  ) {
    if (error is NoAccountAvailableException) {
      return NoAccountErrorWidget(onRetry: onRetry);
    }
    if (error is RateLimitedException) {
      return RateLimitErrorWidget(onRetry: onRetry);
    }
    if (error is NoWorkingAccountException) {
      return NoWorkingAccountErrorWidget(onRetry: onRetry);
    }
    return ReelMessage(
      icon: Icons.error_outline,
      message: L10n.of(context).unable_to_load_the_tweets_for_the_feed,
      actionLabel: L10n.of(context).retry,
      onAction: onRetry,
    );
  }

  Widget _buildTopGradient() {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: IgnorePointer(
        child: Container(
          height: 180,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.black.withValues(alpha: 0.8), Colors.transparent],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpace.xs,
          AppSpace.sm,
          AppSpace.sm,
          0,
        ),
        child: Row(
          children: [
            IconButton(
              icon: const Icon(Icons.arrow_back),
              color: Colors.white,
              tooltip: L10n.of(context).back,
              onPressed: () => Navigator.pop(context),
            ),
            const SizedBox(width: AppSpace.xs),
            Text(
              L10n.of(context).videos,
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(color: Colors.white, fontWeight: FontWeight.w600),
            ),
            const Spacer(),
            IconButton(
              icon: const Icon(Icons.refresh),
              color: Colors.white,
              tooltip: L10n.of(context).refresh,
              onPressed: () => unawaited(_refresh()),
            ),
          ],
        ),
      ),
    );
  }
}
