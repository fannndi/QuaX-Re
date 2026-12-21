import 'dart:async';
import 'dart:math' as math;

import 'package:better_player_plus/better_player_plus.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as path;
import 'package:pref/pref.dart';
import 'package:provider/provider.dart';
import 'package:quax/app/design_tokens.dart';
import 'package:quax/constants.dart';
import 'package:quax/downloads/saved_tweets.dart';
import 'package:quax/generated/l10n.dart';
import 'package:quax/likes/like_actions.dart';
import 'package:quax/likes/liked_tweet_model.dart';
import 'package:quax/profile/profile.dart';
import 'package:quax/status.dart';
import 'package:quax/tweet/_video.dart';
import 'package:quax/tweet/media_actions.dart';
import 'package:quax/tweet/video_download_sheet.dart';
import 'package:quax/ui/errors.dart';
import 'package:quax/user.dart';
import 'package:quax/utils/downloads.dart';
import 'package:quax/utils/image_decode.dart';
import 'package:quax/video_feed/video_feed_controls.dart';
import 'package:quax/video_feed/video_feed_item.dart';
import 'package:share_plus/share_plus.dart';

final NumberFormat _compactNumberFormat = NumberFormat.compact(locale: 'en');

String _compactCount(int? value) =>
    value == null || value <= 0 ? '' : _compactNumberFormat.format(value);

class VideoFeedPage extends StatefulWidget {
  final VideoFeedItem item;
  final bool active;
  final bool revealed;
  final VoidCallback onReveal;

  const VideoFeedPage({
    super.key,
    required this.item,
    required this.active,
    required this.revealed,
    required this.onReveal,
  });

  @override
  State<VideoFeedPage> createState() => _VideoFeedPageState();
}

class _VideoFeedPageState extends State<VideoFeedPage> {
  BetterPlayerController? _controller;
  Timer? _feedbackTimer;
  bool _showFeedback = false;
  bool _feedbackPlaying = false;
  bool _holding2x = false;
  bool _likeBusy = false;

  @override
  void didUpdateWidget(VideoFeedPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.key != widget.item.key) {
      _controller = null;
      _resetTransientState();
    } else if (oldWidget.active && !widget.active) {
      _controller = null;
      _resetTransientState();
    }
  }

  void _resetTransientState() {
    _feedbackTimer?.cancel();
    _feedbackTimer = null;
    _showFeedback = false;
    _holding2x = false;
  }

  void _onControllerChanged(BetterPlayerController? controller) {
    if (!mounted || identical(_controller, controller)) return;
    setState(() => _controller = controller);
  }

  void _onTapFeedback(bool playing) {
    _feedbackTimer?.cancel();
    setState(() {
      _showFeedback = true;
      _feedbackPlaying = playing;
    });
    _feedbackTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted) setState(() => _showFeedback = false);
    });
  }

  void _onHoldingChanged(bool holding) {
    if (!mounted || _holding2x == holding) return;
    setState(() => _holding2x = holding);
  }

  Future<void> _runWithPausedPlayback(Future<void> Function() action) async {
    final controller = _controller;
    final wasPlaying = controller?.isPlaying() ?? false;
    if (wasPlaying) controller?.pause();
    try {
      await action();
    } finally {
      if (mounted &&
          wasPlaying &&
          (_controller?.isVideoInitialized() ?? false) &&
          !(_controller?.isPlaying() ?? false)) {
        _controller?.play();
      }
    }
  }

  Future<void> _openPost() {
    return _runWithPausedPlayback(() async {
      await Navigator.pushNamed(
        context,
        routeStatus,
        arguments: StatusScreenArguments(
          id: widget.item.tweetId,
          username: widget.item.username,
          tweetOpened: true,
          initialTweet: widget.item.tweet,
        ),
      );
    });
  }

  Future<void> _openProfile() {
    final user = widget.item.tweet.user;
    if (user?.idStr == null || user?.screenName == null) {
      return Future<void>.value();
    }
    return _runWithPausedPlayback(() async {
      await Navigator.pushNamed(
        context,
        routeProfile,
        arguments: ProfileScreenArguments(user!.idStr, user.screenName, null),
      );
    });
  }

  Future<void> _share() {
    final user = widget.item.tweet.user?.screenName;
    if (user == null) return Future<void>.value();
    return _runWithPausedPlayback(() async {
      await SharePlus.instance.share(
        ShareParams(text: '$shareLinkBase/$user/status/${widget.item.tweetId}'),
      );
    });
  }

  Future<void> _download() async {
    final uri = downloadableMediaUri(widget.item.media, tweetMedia: true);
    if (uri == null) {
      if (mounted) {
        showSnackBar(
          context,
          icon: '⬇️',
          message: L10n.of(context).download_media_no_url,
        );
      }
      return;
    }

    final prefs = PrefService.of(context, listen: false);
    final fileName = '${widget.item.username}-${path.basename(uri.path)}';
    await _runWithPausedPlayback(() async {
      final choice = await showVideoDownloadSheet(
        context,
        defaultFileName: fileName,
        qualities: downloadOptionsForMedia(widget.item.media),
        fallbackUrl: uri.toString(),
      );
      if (choice == null || !mounted) return;
      await downloadUriToPickedFile(
        context,
        Uri.parse(choice.url),
        choice.fileName,
        prefs: prefs,
        savedContext: SavedMediaContext(
          tweetId: widget.item.tweetId,
          username: widget.item.username,
        ),
      );
    });
  }

  Future<void> _toggleLike(LikedTweetModel model, bool isLiked) async {
    if (_likeBusy) return;
    setState(() => _likeBusy = true);
    try {
      await persistLocalLike(
        context,
        widget.item.tweet,
        model,
        isLiked: isLiked,
      );
    } catch (error) {
      if (mounted) {
        showSnackBar(
          context,
          icon: '⚠️',
          message: '${L10n.of(context).oops_something_went_wrong}\n$error',
        );
      }
    } finally {
      if (mounted) setState(() => _likeBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Consumer<TweetContextState>(
      builder: (context, model, _) {
        final sensitive =
            model.hideSensitive &&
            (widget.item.tweet.possiblySensitive ?? false) &&
            !widget.revealed;
        if (sensitive) {
          return ReelSensitiveGate(onReveal: widget.onReveal);
        }
        return _buildReel(context);
      },
    );
  }

  Widget _buildReel(BuildContext context) {
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          _buildVideo(context),
          if (widget.active)
            ReelGestureLayer(
              controller: _controller,
              onTapFeedback: _onTapFeedback,
              onHoldingChanged: _onHoldingChanged,
            ),
          _buildBottomScrim(context),
          _buildBottomOverlay(context),
          if (_holding2x) _buildSpeedBadge(context),
          if (_showFeedback) _buildTapFeedback(),
        ],
      ),
    );
  }

  Widget _buildVideo(BuildContext context) {
    if (!widget.active) return _buildPoster(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final size = _containSize(
          constraints.biggest,
          widget.item.metadata.aspectRatio,
        );
        return Center(
          child: SizedBox(
            width: size.width,
            height: size.height,
            child: TweetVideo(
              key: ValueKey('reel:${widget.item.key}'),
              metadata: widget.item.metadata,
              loop: true,
              username: widget.item.username,
              alwaysPlay: true,
              immersive: true,
              tweetId: widget.item.tweetId,
              mediaIndex: widget.item.mediaIndex,
              aspectRatioOverride: widget.item.metadata.aspectRatio,
              onControllerChanged: _onControllerChanged,
            ),
          ),
        );
      },
    );
  }

  Widget _buildPoster(BuildContext context) {
    final imageUrl = widget.item.metadata.imageUrl;
    if (imageUrl == null) return const ColoredBox(color: Colors.black);

    return LayoutBuilder(
      builder: (context, constraints) {
        final size = _containSize(
          constraints.biggest,
          widget.item.metadata.aspectRatio,
        );
        return Center(
          child: SizedBox(
            width: size.width,
            height: size.height,
            child: Image.network(
              imageUrl,
              fit: BoxFit.contain,
              cacheWidth: decodeWidthFor(
                context,
                MediaQuery.sizeOf(context).width,
              ),
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
        );
      },
    );
  }

  Size _containSize(Size screen, double ratio) {
    final safeRatio = ratio.isFinite && ratio > 0 ? ratio : 1.0;
    final width = math.min(screen.width, screen.height * safeRatio);
    return Size(width, width / safeRatio);
  }

  Widget _buildBottomScrim(BuildContext context) {
    final height = MediaQuery.sizeOf(context).height * 0.55;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      height: height,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.transparent,
                Colors.black.withValues(alpha: 0.85),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBottomOverlay(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).height < 600;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpace.lg,
            0,
            AppSpace.lg,
            AppSpace.sm,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(child: _buildCaption(context, compact)),
                  const SizedBox(width: AppSpace.md),
                  _buildActionRail(context, compact),
                ],
              ),
              const SizedBox(height: AppSpace.sm),
              ReelProgressBar(controller: _controller),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCaption(BuildContext context, bool compact) {
    final theme = Theme.of(context);
    final user = widget.item.tweet.user;
    final name = user?.name ?? widget.item.username;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _openProfile,
          child: Row(
            children: [
              UserAvatar(
                uri: user?.profileImageUrlHttps,
                size: compact ? 28 : 32,
              ),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (user?.verified ?? false) ...[
                          const SizedBox(width: AppSpace.xs),
                          const Icon(
                            Icons.verified,
                            size: 14,
                            color: Colors.white70,
                          ),
                        ],
                      ],
                    ),
                    Text(
                      widget.item.handle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: Colors.white70,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (widget.item.caption.isNotEmpty) ...[
          const SizedBox(height: AppSpace.sm),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _openPost,
            child: Text(
              widget.item.caption,
              maxLines: compact ? 2 : 3,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: Colors.white,
                height: 1.35,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildActionRail(BuildContext context, bool compact) {
    final tweet = widget.item.tweet;
    final l10n = L10n.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Consumer<LikedTweetModel>(
          builder: (context, likedModel, _) {
            final liked = likedModel.isLiked(widget.item.tweetId);
            return ReelActionButton(
              icon: liked ? Icons.favorite : Icons.favorite_border,
              label: _compactCount(tweet.favoriteCount),
              tooltip: l10n.video_feed_like,
              compact: compact,
              onPressed: _likeBusy
                  ? null
                  : () => _toggleLike(likedModel, liked),
            );
          },
        ),
        ReelActionButton(
          icon: Icons.mode_comment_outlined,
          label: _compactCount(tweet.replyCount),
          tooltip: l10n.video_feed_comments,
          compact: compact,
          onPressed: _openPost,
        ),
        ReelActionButton(
          icon: Icons.share,
          label: '',
          tooltip: l10n.share,
          compact: compact,
          onPressed: _share,
        ),
        ReelActionButton(
          icon: Icons.download,
          label: '',
          tooltip: l10n.download,
          compact: compact,
          onPressed: _download,
        ),
        Consumer<VideoContextState>(
          builder: (context, model, _) {
            final muted = model.isMuted;
            return ReelActionButton(
              icon: muted ? Icons.volume_off : Icons.volume_up,
              label: '',
              tooltip: muted ? l10n.unmute_video : l10n.mute_video,
              compact: compact,
              onPressed: () => model.setMuted(!muted),
            );
          },
        ),
      ],
    );
  }

  Widget _buildSpeedBadge(BuildContext context) {
    return Positioned.fill(
      child: IgnorePointer(
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpace.md,
              vertical: AppSpace.xs,
            ),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.7),
              borderRadius: AppRadius.smAll,
            ),
            child: Text(
              L10n.of(context).video_feed_2x,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTapFeedback() {
    return Positioned.fill(
      child: IgnorePointer(
        child: Center(
          child: Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.45),
              shape: BoxShape.circle,
            ),
            child: Icon(
              _feedbackPlaying ? Icons.pause : Icons.play_arrow,
              color: Colors.white,
              size: 34,
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _feedbackTimer?.cancel();
    super.dispose();
  }
}
