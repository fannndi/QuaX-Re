import 'dart:async';

import 'package:better_player_plus/better_player_plus.dart'
    hide VisibilityDetector, VisibilityInfo;
import 'package:material_ui/material_ui.dart';
import 'package:pref/pref.dart';
import 'package:quax/constants.dart';
import 'package:quax/downloads/video_cache.dart';
import 'package:quax/generated/l10n.dart';
import 'package:quax/library/library_model.dart';
import 'package:quax/tweet/_video_controls.dart';
import 'package:quax/tweet/_video_overlays.dart';
import 'package:quax/tweet/video_background_playback.dart';
import 'package:quax/tweet/video_context.dart';
import 'package:quax/tweet/video_controller_pool.dart';
import 'package:quax/tweet/video_metadata.dart';
import 'package:quax/tweet/video_wakelock.dart';
import 'package:quax/utils/downloads.dart';
import 'package:quax/video_feed/video_feed_arguments.dart';
import 'package:quax/utils/image_decode.dart';
import 'package:provider/provider.dart';
import 'package:visibility_detector/visibility_detector.dart';

// The pure models and the app-wide mute state are used across the app while
// this file focuses on the video widget: keep exposing them from here.
export 'package:quax/tweet/video_context.dart';
export 'package:quax/tweet/video_metadata.dart';

/// Disk cache so replaying a finished video, scrolling back to it, or a GIF
/// looping reads from disk instead of re-downloading — the player keeps no
/// back-buffer, so without this a seek to 0 re-fetches from the network.
const _videoCacheConfiguration = BetterPlayerCacheConfiguration(
  useCache: true,
  maxCacheSize: 256 * 1024 * 1024,
  maxCacheFileSize: 50 * 1024 * 1024,
);

class TweetVideo extends StatefulWidget {
  final String username;
  final bool loop;
  final TweetVideoMetadata metadata;
  final bool alwaysPlay;
  final bool disableControls;
  final String? tweetId;
  final int mediaIndex;
  final double? aspectRatioOverride;

  /// Full-screen reel mode: hide the inline player controls, but keep the
  /// wakelock and audio policy of a real video rather than the GIF behaviour.
  final bool immersive;

  /// When set, the poster play button and the fullscreen control open the
  /// vertical video feed seeded with this post.
  final VideoFeedArguments? videoFeedArguments;

  /// Exposes the pooled controller to the reel chrome. The callback is called
  /// after a frame, so attaching or releasing a player during a build can never
  /// make the parent call setState mid-build.
  final ValueChanged<BetterPlayerController?>? onControllerChanged;

  const TweetVideo({
    super.key,
    required this.username,
    required this.loop,
    required this.metadata,
    this.alwaysPlay = false,
    this.disableControls = false,
    this.tweetId,
    this.mediaIndex = 0,
    this.aspectRatioOverride,
    this.immersive = false,
    this.videoFeedArguments,
    this.onControllerChanged,
  });

  // GIFs play on their own, silently and on a loop, all over the timeline.
  bool get keepsScreenAwake => !disableControls;

  @override
  State<StatefulWidget> createState() => _TweetVideoState();
}

class _TweetVideoState extends State<TweetVideo> with WidgetsBindingObserver {
  VideoControllerPool? _pool;
  PooledVideo? _pooled;
  VideoContextState? _videoContext;
  BasePrefService? _prefs;
  late final VideoBackgroundPlaybackPolicy _backgroundPolicy =
      VideoBackgroundPlaybackPolicy(enabled: true);
  Future<PooledVideo>? _acquireFuture;
  int _acquisitionGeneration = 0;
  bool _ownsControllers = false;
  bool _holdsPoolRef = false;
  String? _poolRefKey;
  int? _poolRefToken;

  bool _autoPlay = false;
  bool _userRequestedPlay = false;
  bool _playbackError = false;
  bool _firstFrameRendered = false;
  bool _posterGone = false;
  final Key _visibilityKey = UniqueKey();
  double _lastVisibleFraction = 0.0;
  Timer? _pauseTimer;
  void Function(BetterPlayerEvent)? _onEvent;

  String? _poolKey;

  String? _computePoolKey() {
    if (widget.tweetId == null) return null;
    // Quality and loop are baked into the controller at creation. Including
    // them means a changed setting builds a new player instead of reusing the
    // old one until the pool happens to evict it. The controls mode is part of
    // the key too: a controls-free reel player must never be reused as an
    // inline player (or the other way around).
    final prefs = PrefService.of(context, listen: false);
    final mode = widget.immersive
        ? ':reel'
        : widget.disableControls
        ? ':gif'
        : widget.videoFeedArguments != null
        ? ':inline-feed'
        : '';
    return '${widget.tweetId}:${widget.mediaIndex}:'
        '${prefs.get(optionMediaVideoQuality)}:'
        '${prefs.get(optionMediaDefaultLoop)}$mode';
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final prefs = PrefService.of(context, listen: false);
    if (!identical(prefs, _prefs)) {
      _prefs?.removeKeyListener(
        optionMediaBackgroundPlayback,
        _onBackgroundPlaybackChanged,
      );
      _prefs = prefs;
      prefs.addKeyListener(
        optionMediaBackgroundPlayback,
        _onBackgroundPlaybackChanged,
      );
    }
    final nextKey = _computePoolKey();
    if (nextKey != _poolKey &&
        (_acquireFuture != null || _pooled != null || _holdsPoolRef)) {
      _resetForControllerChange(nextKey);
    } else {
      _poolKey = nextKey;
    }
    _updateBackgroundPolicy();
  }

  void _updateBackgroundPolicy() {
    final prefs = _prefs;
    if (prefs == null) return;
    _backgroundPolicy.setEnabled(
      prefs.get<bool>(optionMediaBackgroundPlayback) ?? true,
      lifecycleState:
          WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed,
      isPlaying: () => _pooled?.isPlaying ?? false,
      pause: () => _pooled?.pause(),
      play: () => _pooled?.controller.play(),
    );
  }

  void _onBackgroundPlaybackChanged() => _updateBackgroundPolicy();

  @override
  void didUpdateWidget(TweetVideo oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextKey = _computePoolKey();
    final identityChanged =
        oldWidget.tweetId != widget.tweetId ||
        oldWidget.mediaIndex != widget.mediaIndex;
    if (identityChanged || nextKey != _poolKey) {
      _resetForControllerChange(nextKey);
    }
  }

  void _resetForControllerChange(String? nextKey) {
    _acquisitionGeneration++;
    _releaseCurrentController();
    _poolKey = nextKey;
    _pauseTimer?.cancel();
    _pauseTimer = null;
    setState(() {
      _acquireFuture = null;
      _userRequestedPlay = false;
      _playbackError = false;
      _firstFrameRendered = false;
      _posterGone = false;
      _autoCacheRequested = false;
      _lastVisibleFraction = 0;
    });
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    try {
      _pool = context.read<VideoControllerPool>();
    } on ProviderNotFoundException {
      _pool = null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // GIFs have no play button, so a clip paused by the policy must resume when
    // the reader returns. The policy reads the live preference, not a snapshot.
    _backgroundPolicy.onLifecycleChanged(
      state,
      isPlaying: () => _pooled?.isPlaying ?? false,
      pause: () => _pooled?.pause(),
      play: () => _pooled?.controller.play(),
    );
  }

  // Default variant from [optionMediaVideoQuality]; qualities are sorted highest-first.
  static String _defaultQualityUrl(TweetVideoUrls urls, String quality) {
    final q = urls.qualities;
    if (q.isEmpty) return urls.streamUrl;
    final i = switch (quality) {
      'thumb' => q.length - 1,
      'small' => (q.length * 3) ~/ 4,
      'medium' => q.length ~/ 2,
      _ => 0,
    };
    return q[i.clamp(0, q.length - 1)].url;
  }

  // Map the prefetch pref to the player's buffering. These are targets, not a
  // hard cap (it loads in byte-sized chunks and honours an internal byte budget
  // too), so the buffered amount is only approximate — min == max keeps it close.
  static BetterPlayerBufferingConfiguration _bufferingFor(int prefetchSeconds) {
    if (prefetchSeconds <= 0) {
      // "Unlimited": buffer the whole clip. Large but bounded — enough to cover
      // any realistic clip without leaving the buffer effectively unbounded.
      return const BetterPlayerBufferingConfiguration(
        minBufferMs: 50000,
        maxBufferMs: 600000,
        bufferForPlaybackMs: 2500,
        bufferForPlaybackAfterRebufferMs: 5000,
      );
    }
    final ms = prefetchSeconds * 1000;
    return BetterPlayerBufferingConfiguration(
      minBufferMs: ms,
      maxBufferMs: ms,
      bufferForPlaybackMs: ms < 2500 ? ms : 2500,
      bufferForPlaybackAfterRebufferMs: ms < 5000 ? ms : 5000,
    );
  }

  Future<PooledVideo> _createPooled(
    bool prefLoop,
    bool startMuted,
    String quality,
    int prefetchSeconds,
    bool mixWithOthers,
  ) async {
    // Read the prefs and widget values before any await: the local-library
    // lookup below must not touch context, and a recycled widget may represent a
    // different tweet by the time setup finishes.
    final prefs = PrefService.of(context, listen: false);
    final metadata = widget.metadata;
    final username = widget.username;
    final disableControls = widget.disableControls;
    final hideControls = disableControls || widget.immersive;
    final loop = widget.loop;
    final autoPlay =
        widget.alwaysPlay || widget.immersive || _userRequestedPlay;
    final urls = await metadata.streamUrlsBuilder();
    final streamUrl = _defaultQualityUrl(urls, quality);
    final qualities = urls.qualities;
    final downloadUrl = urls.downloadUrl;

    // A clip downloaded earlier plays from the hidden library, and one fetched
    // by the auto-cache plays from the cache: same file, no network, works
    // offline (the tweet itself carries its thumbnail).
    final library = LibraryModel(prefs);
    final localPath =
        await library.localPathForAny([
          ...metadata.sourceUrls,
          ?downloadUrl,
          streamUrl,
        ]) ??
        await VideoCache().localPathFor(downloadUrl ?? streamUrl);

    final controlsConfiguration = hideControls
        ? const BetterPlayerControlsConfiguration(showControls: false)
        : BetterPlayerControlsConfiguration(
            playerTheme: BetterPlayerTheme.custom,
            customControlsBuilder:
                (controller, onControlsVisibilityChanged, config) =>
                    QuaxControls(
                      controller: controller,
                      username: username,
                      qualities: qualities,
                      downloadUrl: downloadUrl,
                      videoFeedArguments: widget.videoFeedArguments,
                      tweetId: widget.tweetId,
                    ),
          );

    final configuration = BetterPlayerConfiguration(
      aspectRatio: metadata.aspectRatio,
      fit: BoxFit.contain,
      autoPlay: autoPlay,
      looping: loop || prefLoop,
      // The pool owns the controller's lifetime, not the widget.
      autoDispose: false,
      // The app owns lifecycle: its own visibility detector drives play/pause and
      // the single-audio policy. Letting the library also handle lifecycle makes
      // the two fight (auto-resume that bypasses pauseOthers). Background-off is
      // enforced by pausing on app background in didChangeAppLifecycleState.
      handleLifecycle: false,
      // GIFs may let the screen sleep; a real video keeps it awake while playing.
      allowedScreenSleep: disableControls,
      autoDetectFullscreenDeviceOrientation: true,
      autoDetectFullscreenAspectRatio: true,
      controlsConfiguration: controlsConfiguration,
      // The player's own error UI is suppressed; errors surface via events and
      // the widget's own retry affordance.
      errorBuilder: (context, error) => const SizedBox.shrink(),
    );

    final controller = BetterPlayerController(configuration);
    try {
      final dataSource = localPath != null
          ? BetterPlayerDataSource.file(localPath)
          : BetterPlayerDataSource.network(
              streamUrl,
              cacheConfiguration: _videoCacheConfiguration,
              bufferingConfiguration: _bufferingFor(prefetchSeconds),
            );
      await controller.setupDataSource(dataSource);
      // Silent looping GIFs must never grab audio focus and pause other apps.
      controller.setMixWithOthers(mixWithOthers: disableControls || mixWithOthers);
      await controller.setVolume(startMuted ? 0.0 : 1.0);

      return PooledVideo(
        controller: controller,
        downloadUrl: downloadUrl,
        qualities: qualities,
        pausableByPolicy: !disableControls,
      );
    } catch (_) {
      // setupDataSource throws on offline/403/decoder failures; without this
      // the half-built native player stayed allocated forever.
      try {
        controller.dispose(forceDispose: true);
      } catch (_) {}
      rethrow;
    }
  }

  Future<PooledVideo> _acquire(bool prefLoop) async {
    final prefs = PrefService.of(context, listen: false);
    final startMuted = context.read<VideoContextState>().isMuted;
    final quality = prefs.get(optionMediaVideoQuality);
    final prefetchSeconds =
        prefs.get<int>(optionMediaVideoPrefetchSeconds) ?? 0;
    final mixWithOthers =
        prefs.get<bool>(optionMediaAllowBackgroundPlayOtherApps) ?? false;
    create() => _createPooled(
      prefLoop,
      startMuted,
      quality,
      prefetchSeconds,
      mixWithOthers,
    );

    final generation = _acquisitionGeneration;
    final key = _poolKey;
    final pool = _pool;
    PooledVideo pooled;
    if (key == null || pool == null) {
      _ownsControllers = true;
      try {
        pooled = await create();
      } catch (_) {
        if (generation == _acquisitionGeneration) _ownsControllers = false;
        rethrow;
      }
    } else {
      // Claim the ref before awaiting: a recycled widget can release it while
      // the native player is still being built.
      _holdsPoolRef = true;
      _poolRefKey = key;
      _poolRefToken = generation;
      try {
        pooled = await pool.acquire(key, create);
      } on Object {
        if (generation == _acquisitionGeneration) {
          _releasePoolRef(key, pool, generation);
          pool.discard(key);
        }
        rethrow;
      }
    }

    if (!mounted || generation != _acquisitionGeneration || key != _poolKey) {
      if (key == null || pool == null) {
        await pooled.dispose();
      } else {
        // This widget never attaches the controller, so no visibility or
        // dispose path would stop a freshly built player. Pause it and drop
        // the entry when nobody else holds it instead of leaving it running
        // off-screen in the cache.
        pooled.pause();
        _releasePoolRef(key, pool, generation);
        pool.invalidate(key);
      }
      return pooled;
    }

    _pooled = pooled;
    _attachListeners(pooled);
    _reconcileAttachedController(pooled);
    _notifyControllerChanged(pooled.controller);
    return pooled;
  }

  void _notifyControllerChanged(BetterPlayerController? controller) {
    final callback = widget.onControllerChanged;
    if (callback == null) return;
    // The callback can arrive while a child is being built or disposed (a
    // pooled controller attaches during the first frame). Deferring the call
    // keeps the reel's setState out of that build.
    WidgetsBinding.instance.addPostFrameCallback((_) => callback(controller));
  }

  void _releasePoolRef(String key, VideoControllerPool pool, int token) {
    if (!_holdsPoolRef || _poolRefKey != key || _poolRefToken != token) return;
    pool.release(key);
    _holdsPoolRef = false;
    _poolRefKey = null;
    _poolRefToken = null;
  }

  void _releaseCurrentController({bool discard = false}) {
    _detachListeners();
    final key = _poolKey;
    final pool = _pool;
    if (key != null && pool != null) {
      _releasePoolRef(key, pool, _poolRefToken ?? _acquisitionGeneration);
      pool.markHidden(key, this);
      if (discard) pool.discard(key);
    } else if (_ownsControllers) {
      _pooled?.pause();
      unawaited(_pooled?.dispose() ?? Future<void>.value());
    }
    _pooled = null;
    _ownsControllers = false;
    _notifyControllerChanged(null);
  }

  void _reconcileAttachedController(PooledVideo pooled) {
    _updateBackgroundPolicy();
    // A pooled controller may already be playing when a second tile attaches.
    // No new play event will arrive to enforce the single-audio policy or take
    // the wakelock, so reconcile both here.
    if (pooled.isPlaying) {
      _pool?.pauseOthers(pooled);
      if (widget.keepsScreenAwake) VideoWakelock.acquire(this);
    }
  }

  void _attachListeners(PooledVideo pooled) {
    final controller = pooled.controller;
    final model = context.read<VideoContextState>();
    if (!identical(model, _videoContext)) {
      _videoContext?.removeListener(_onMuteChanged);
      _videoContext = model;
      _videoContext!.addListener(_onMuteChanged);
    }
    controller.setVolume(model.isMuted ? 0.0 : 1.0);

    // A reused pooled controller is already initialized — skip the poster fade.
    if (controller.isVideoInitialized() ?? false) {
      _firstFrameRendered = true;
      _posterGone = true;
    }

    _onEvent = (event) {
      if (!mounted) return;
      switch (event.betterPlayerEventType) {
        case BetterPlayerEventType.initialized:
          if (!_firstFrameRendered) setState(() => _firstFrameRendered = true);
          break;
        case BetterPlayerEventType.play:
          if (_playbackError) setState(() => _playbackError = false);
          _onMuteChanged();
          _pool?.pauseOthers(pooled);
          if (widget.keepsScreenAwake) VideoWakelock.acquire(this);
          break;
        case BetterPlayerEventType.pause:
        case BetterPlayerEventType.finished:
          VideoWakelock.release(this);
          break;
        case BetterPlayerEventType.hideFullscreen:
          // Leaving fullscreen, the player disables the wakelock itself even
          // though playback goes on inline, so put it back once it has.
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => VideoWakelock.reapply(),
          );
          break;
        case BetterPlayerEventType.setVolume:
          final volume = event.parameters?['volume'] as double?;
          if (volume != null) model.setIsMuted(volume);
          break;
        case BetterPlayerEventType.exception:
          // Never recreate the player on error. Under hardware-decoder pressure
          // (a grid of GIFs) a codec init fails with NO_MEMORY; recreating spawns
          // another decoder and floods the heap with exceptions until the process
          // OOM-crashes. A GIF that fails just shows its poster; a video shows the
          // retry affordance. The player already retries recoverable errors itself.
          VideoWakelock.release(this);
          if (!widget.disableControls && !_firstFrameRendered) {
            setState(() => _playbackError = true);
          }
          break;
        default:
          break;
      }
    };
    controller.addEventsListener(_onEvent!);
  }

  void _onMuteChanged() {
    final muted = _videoContext?.isMuted ?? true;
    _pooled?.controller.setVolume(muted ? 0.0 : 1.0);
  }

  void _detachListeners() {
    VideoWakelock.release(this);
    _videoContext?.removeListener(_onMuteChanged);
    _videoContext = null;
    if (_onEvent != null) {
      _pooled?.controller.removeEventsListener(_onEvent!);
      _onEvent = null;
    }
  }

  void _onVisibilityChanged(VisibilityInfo info, PooledVideo pooled) {
    if (!mounted || !identical(pooled, _pooled)) return;
    final key = _poolKey;
    final wasVisible = _lastVisibleFraction >= 0.5;
    final isVisible = info.visibleFraction >= 0.5;
    _lastVisibleFraction = info.visibleFraction;

    if (isVisible) {
      _maybeAutoCache();
      if (key != null) _pool?.markVisible(key, this);
      _pauseTimer?.cancel();
      _pauseTimer = null;
      if (_autoPlay && !wasVisible && !pooled.isPlaying) {
        pooled.controller.play();
      }
    } else {
      // Not only when it was previously visible: a GIF autoplays as soon as
      // its data source is ready, which happens in the cacheExtent before the
      // tile is ever on screen. Without this it decodes and downloads forever.
      if (key != null) _pool?.markHidden(key, this);
      _pauseTimer ??= Timer(const Duration(milliseconds: 100), () {
        _pauseTimer = null;
        if (key != null && (_pool?.anyVisible(key) ?? false)) return;
        if (mounted && !pooled.controller.isFullScreen) {
          pooled.controller.pause();
        }
      });
    }
  }

  bool _autoCacheRequested = false;

  /// Auto-caching: the first time a short video scrolls into view, quietly
  /// fetch it into the video cache so a later play or download starts from
  /// disk. The settings gate the feature (and Wi-Fi-only); the duration gate
  /// keeps it to clips under five minutes.
  void _maybeAutoCache() {
    if (_autoCacheRequested) return;
    _autoCacheRequested = true;

    if (!VideoCache.isEligibleDuration(widget.metadata.durationMillis)) return;
    final prefs = PrefService.of(context, listen: false);
    if (!(prefs.get<bool>(optionAutoCacheVideos) ?? false)) return;

    unawaited(
      cacheVideoAhead(urls: widget.metadata.streamUrlsBuilder, prefs: prefs),
    );
  }

  Future<void> _restartVideo() async {
    _acquisitionGeneration++;
    _releaseCurrentController(discard: true);

    setState(() {
      _pooled = null;
      _acquireFuture = null;
      _playbackError = false;
      _firstFrameRendered = false;
      _posterGone = false;
      _autoCacheRequested = false;
    });
  }

  /// Poster/thumbnail images are drawn at card width, and there are three of
  /// them per tile (the poster, the play-button cover and the loading cover):
  /// decoding the source resolution for each wastes memory in every feed.
  int get _posterCacheWidth =>
      decodeWidthFor(context, MediaQuery.sizeOf(context).width - 32);

  Widget _buildVideo(PooledVideo pooled) {
    final video = BetterPlayer(controller: pooled.controller);

    if (_posterGone) {
      return video;
    }

    // Poster + spinner over the video, fading out on the first frame so there's
    // no flash on the swap.
    return Stack(
      fit: StackFit.expand,
      children: [
        video,
        IgnorePointer(
          child: AnimatedOpacity(
            opacity: _firstFrameRendered ? 0.0 : 1.0,
            duration: const Duration(milliseconds: 200),
            onEnd: () {
              if (_firstFrameRendered && !_posterGone) {
                setState(() => _posterGone = true);
              }
            },
            child: Stack(
              fit: StackFit.expand,
              alignment: Alignment.center,
              children: [
                if (widget.metadata.imageUrl != null)
                  Image.network(
                    widget.metadata.imageUrl!,
                    fit: BoxFit.cover,
                    cacheWidth: _posterCacheWidth,
                  ),
                if (!widget.disableControls)
                  const Center(child: CircularProgressIndicator()),
                // A GIF shown static (still buffering, or no decoder available)
                // gets a "GIF" label; it fades out with the poster once it plays.
                if (widget.disableControls)
                  const Positioned(left: 6, bottom: 6, child: GifBadge()),
              ],
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    // listen: false. PrefService is an InheritedNotifier, so the listening
    // variant rebuilds this widget on *every* pref write — including the
    // scroll-position writes that deliberately bypass PrefService.set() so they
    // would not notify (see paginated_tweet_list.dart). Every TweetVideo on
    // screen rebuilt for a setting none of them reads per frame.
    final prefs = PrefService.of(context, listen: false);
    final prefLoop = prefs.get(optionMediaDefaultLoop);
    final prefAutoPlay = prefs.get(optionMediaDefaultAutoPlay);
    final videoAspectRatio =
        widget.aspectRatioOverride ?? widget.metadata.aspectRatio;

    final key = _poolKey;
    final alreadyCached = key != null && (_pool?.contains(key) ?? false);
    final feedArguments = widget.videoFeedArguments;

    void openVideo() {
      if (feedArguments == null) {
        setState(() => _userRequestedPlay = true);
        return;
      }
      // The reel takes over playback. Pause the inline player first so the
      // route transition cannot overlap two audio streams.
      _pooled?.pause();
      Navigator.pushNamed(context, routeVideos, arguments: feedArguments);
    }

    if (!prefAutoPlay &&
        !widget.alwaysPlay &&
        !widget.immersive &&
        !_userRequestedPlay &&
        !alreadyCached) {
      return GestureDetector(
        onTap: openVideo,
        child: AspectRatio(
          aspectRatio: videoAspectRatio,
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (widget.metadata.imageUrl != null)
                Positioned.fill(
                  child: Image.network(
                    widget.metadata.imageUrl!,
                    fit: BoxFit.cover,
                    cacheWidth: _posterCacheWidth,
                  ),
                ),
              FritterCenterPlayButton(
                backgroundColor: Colors.black54,
                iconColor: Colors.white,
                show: true,
                isPlaying: false,
                isFinished: false,
                onPressed: openVideo,
              ),
            ],
          ),
        ),
      );
    }

    // A GIF (alwaysPlay) has no play button, so returning to the viewport must
    // resume it even when the reader has autoplay off.
    _autoPlay = prefAutoPlay || widget.alwaysPlay || widget.immersive;
    _acquireFuture ??= _acquire(prefLoop);

    return FutureBuilder(
      future: _acquireFuture,
      builder: (context, snapshot) {
        final hasError = snapshot.hasError || _playbackError;
        final isLoading = snapshot.connectionState == ConnectionState.waiting;
        final pooled = _pooled ?? (key != null ? _pool?.peek(key) : null);
        final hasVideo = pooled != null;

        if (isLoading && !hasVideo) {
          return AspectRatio(
            aspectRatio: videoAspectRatio,
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (widget.metadata.imageUrl != null)
                  Positioned.fill(
                    child: Image.network(
                      widget.metadata.imageUrl!,
                      fit: BoxFit.cover,
                      cacheWidth: _posterCacheWidth,
                    ),
                  ),
                const CircularProgressIndicator(),
              ],
            ),
          );
        }

        if (hasError && !_firstFrameRendered) {
          return AspectRatio(
            aspectRatio: videoAspectRatio,
            // FittedBox so the error block scales down instead of overflowing in
            // short/narrow video areas (a wide clip in the feed, a grid cell...).
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.error_outline,
                        color: Colors.white,
                        size: 48,
                      ),
                      const SizedBox(height: 12),
                      Text(L10n.of(context).failed_to_load_video),
                      const SizedBox(height: 12),
                      ElevatedButton(
                        onPressed: _restartVideo,
                        child: Text(L10n.of(context).restart_video_player),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }

        return AspectRatio(
          aspectRatio: videoAspectRatio,
          child: hasVideo
              ? VisibilityDetector(
                  key: _visibilityKey,
                  onVisibilityChanged: (info) =>
                      _onVisibilityChanged(info, pooled),
                  child: _buildVideo(pooled),
                )
              : const SizedBox.shrink(),
        );
      },
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _acquisitionGeneration++;
    _prefs?.removeKeyListener(
      optionMediaBackgroundPlayback,
      _onBackgroundPlaybackChanged,
    );
    _pauseTimer?.cancel();
    _detachListeners();
    final key = _poolKey;
    if (key != null) _pool?.markHidden(key, this);
    // Keep the *controller* alive across the fullscreen route — the pool owns
    // it and the fullscreen player is using it. The pool ref is a different
    // thing: this widget is gone, so it must give the ref back no matter what,
    // or the entry's refCount never reaches zero and can never be evicted
    // (~35 MB of native decoder per leaked ref, until the process dies).
    final fullscreen = _pooled?.controller.isFullScreen ?? false;
    if (!fullscreen && _ownsControllers) {
      _pooled?.dispose();
    } else if (key != null && _holdsPoolRef) {
      // A fast fling can dispose this widget before the debounced pause timer
      // fires; releasing the pool ref alone leaves the player running off-screen.
      if (!fullscreen && !(_pool?.anyVisible(key) ?? false)) {
        _pooled?.pause();
      }
      _pool?.release(key);
      _holdsPoolRef = false;
    }
    _notifyControllerChanged(null);
    super.dispose();
  }
}
