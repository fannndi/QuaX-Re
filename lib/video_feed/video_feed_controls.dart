import 'dart:async';

import 'package:better_player_plus/better_player_plus.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quax/app/design_tokens.dart';
import 'package:quax/generated/l10n.dart';
import 'package:quax/tweet/_video_controls.dart' show videoValueOf;
import 'package:quax/tweet/video_metadata.dart' show formatVideoDuration;

/// The circular action shown in the video feed's right rail.
class ReelActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool compact;

  const ReelActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.onPressed,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final size = compact ? 40.0 : 44.0;
    return Padding(
      padding: EdgeInsets.only(bottom: compact ? AppSpace.xs : AppSpace.sm),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            onPressed: onPressed,
            tooltip: tooltip,
            icon: Icon(icon, size: compact ? 22 : 24),
            color: Colors.white,
            style: IconButton.styleFrom(
              backgroundColor: Colors.black.withValues(alpha: 0.45),
              foregroundColor: Colors.white,
              shape: const CircleBorder(),
              padding: EdgeInsets.zero,
              minimumSize: Size(size, size),
              fixedSize: Size(size, size),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
          if (!compact && label.isNotEmpty) ...[
            const SizedBox(height: AppSpace.xxs),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A scrub bar over the black canvas: a buffered track, the played portion and
/// YouTube-style elapsed/remaining labels. The controller's progress events
/// arrive a few times a second, which is enough and keeps the page from
/// rebuilding on every player tick.
class ReelProgressBar extends StatefulWidget {
  final BetterPlayerController? controller;

  const ReelProgressBar({super.key, required this.controller});

  @override
  State<ReelProgressBar> createState() => _ReelProgressBarState();
}

class _ReelProgressBarState extends State<ReelProgressBar> {
  void Function(BetterPlayerEvent)? _listener;
  BetterPlayerController? _attached;

  @override
  void initState() {
    super.initState();
    _attach();
  }

  @override
  void didUpdateWidget(ReelProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _detach();
      _attach();
    }
  }

  void _attach() {
    final controller = widget.controller;
    if (controller == null) return;
    _attached = controller;
    _listener = (_) {
      if (mounted) setState(() {});
    };
    controller.addEventsListener(_listener!);
  }

  void _detach() {
    final listener = _listener;
    final controller = _attached;
    if (listener != null && controller != null) {
      controller.removeEventsListener(listener);
    }
    _listener = null;
    _attached = null;
  }

  @override
  void dispose() {
    _detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    if (controller == null) {
      return const SizedBox(height: AppSpace.lg);
    }

    final value = videoValueOf(controller);
    final duration = value.duration ?? Duration.zero;
    final total = duration.inMilliseconds;
    final position = value.position > duration ? duration : value.position;
    final played = total <= 0
        ? 0.0
        : (position.inMilliseconds / total).clamp(0.0, 1.0);
    final bufferedEnd =
        value.buffered.isEmpty ? Duration.zero : value.buffered.last.end;
    final buffered = total <= 0
        ? 0.0
        : (bufferedEnd.inMilliseconds / total).clamp(0.0, 1.0);
    final labels = reelTimeLabels(position, duration);
    final labelStyle = Theme.of(context).textTheme.labelSmall?.copyWith(
      color: Colors.white70,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        void seek(double dx) {
          if (total <= 0 || constraints.maxWidth <= 0) return;
          final fraction = (dx / constraints.maxWidth).clamp(0.0, 1.0);
          controller.seekTo(duration * fraction);
        }

        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (labels != null) ...[
              Row(
                children: [
                  Text(labels.elapsed, style: labelStyle),
                  const Spacer(),
                  Text(labels.remaining, style: labelStyle),
                ],
              ),
              const SizedBox(height: AppSpace.xxs),
            ],
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (details) => seek(details.localPosition.dx),
              onHorizontalDragUpdate: (details) =>
                  seek(details.localPosition.dx),
              child: SizedBox(
                height: AppSpace.xl,
                child: Center(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(AppSpace.xxs),
                    child: SizedBox(
                      height: AppSpace.xs,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          const ColoredBox(color: Colors.white24),
                          FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: buffered,
                            child: const ColoredBox(color: Colors.white38),
                          ),
                          FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: played,
                            child: const ColoredBox(color: Colors.white),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Elapsed and remaining labels for the reel scrubber, YouTube style.
/// Returns null while the duration is unknown so the row stays hidden.
({String elapsed, String remaining})? reelTimeLabels(
  Duration position,
  Duration duration,
) {
  if (duration <= Duration.zero) return null;
  final clamped = position > duration
      ? duration
      : (position < Duration.zero ? Duration.zero : position);
  String label(Duration value) {
    final text = formatVideoDuration(value.inMilliseconds);
    return text.isEmpty ? '0:00' : text;
  }

  return (
    elapsed: label(clamped),
    remaining: '-${label(duration - clamped)}',
  );
}

/// Tap to pause/play and hold to play at 2x.
///
/// The pointer events deliberately use [Listener], not a [GestureDetector]:
/// the inline player's controls already win the tap/double-tap arena, and the
/// reference fix for long-press speed had to stop competing with them. A
/// Listener sees the pointer regardless of the arena; moving past the slop
/// cancels the hold before it engages, so the PageView still scrolls normally.
class ReelGestureLayer extends StatefulWidget {
  final BetterPlayerController? controller;
  final ValueChanged<bool> onTapFeedback;
  final ValueChanged<bool> onHoldingChanged;

  const ReelGestureLayer({
    super.key,
    required this.controller,
    required this.onTapFeedback,
    required this.onHoldingChanged,
  });

  @override
  State<ReelGestureLayer> createState() => _ReelGestureLayerState();
}

class _ReelGestureLayerState extends State<ReelGestureLayer> {
  static const _holdDelay = Duration(milliseconds: 350);
  static const _moveSlop = 24.0;

  Timer? _holdTimer;
  Offset? _downPosition;
  bool _moved = false;
  bool _holding = false;

  @override
  void didUpdateWidget(ReelGestureLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _cancelHoldTimer();
      if (_holding) {
        oldWidget.controller?.setSpeed(1.0);
        _holding = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) widget.onHoldingChanged(false);
        });
      }
    }
  }

  void _onPointerDown(PointerDownEvent event) {
    if (event.buttons != kPrimaryButton) return;
    _cancelHoldTimer();
    _downPosition = event.position;
    _moved = false;
    _holdTimer = Timer(_holdDelay, _engage);
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_holding) return;
    final origin = _downPosition;
    if (origin == null) return;
    if ((event.position - origin).distance > _moveSlop) {
      _moved = true;
      _cancelHoldTimer();
    }
  }

  void _engage() {
    _holdTimer = null;
    if (!mounted) return;
    final controller = widget.controller;
    if (controller == null) return;
    controller.setSpeed(2.0);
    _holding = true;
    widget.onHoldingChanged(true);
  }

  void _onPointerUp(PointerUpEvent _) {
    final wasHolding = _holding;
    final wasMoved = _moved;
    _cancelHoldTimer();

    if (wasHolding) {
      _releaseHold();
      return;
    }
    if (!wasMoved) _togglePlayback();
  }

  void _onPointerCancel(PointerCancelEvent _) {
    _cancelHoldTimer();
    if (_holding) _releaseHold();
  }

  void _releaseHold() {
    final controller = widget.controller;
    controller?.setSpeed(1.0);
    _holding = false;
    widget.onHoldingChanged(false);
  }

  void _cancelHoldTimer() {
    _holdTimer?.cancel();
    _holdTimer = null;
    _downPosition = null;
  }

  void _togglePlayback() {
    final controller = widget.controller;
    if (controller == null) return;
    final wasPlaying = controller.isPlaying() ?? false;
    if (wasPlaying) {
      controller.pause();
    } else {
      controller.play();
    }
    widget.onTapFeedback(!wasPlaying);
  }

  @override
  void dispose() {
    _cancelHoldTimer();
    if (_holding) {
      widget.controller?.setSpeed(1.0);
      _holding = false;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerUp,
      onPointerCancel: _onPointerCancel,
      child: const SizedBox.expand(),
    );
  }
}

/// The black warning shown instead of a sensitive clip, until the reader opts
/// into this one page. The preference itself is not changed here.
class ReelSensitiveGate extends StatelessWidget {
  final VoidCallback onReveal;

  const ReelSensitiveGate({super.key, required this.onReveal});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 64,
                  height: 64,
                  decoration: const BoxDecoration(
                    color: Colors.white10,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.visibility_off_outlined,
                    color: Colors.white70,
                    size: 28,
                  ),
                ),
                const SizedBox(height: AppSpace.lg),
                Text(
                  L10n.of(context).possibly_sensitive,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge?.copyWith(
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: AppSpace.sm),
                Text(
                  L10n.of(context).possibly_sensitive_tweet,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: Colors.white70,
                  ),
                ),
                const SizedBox(height: AppSpace.xl),
                TextButton(
                  onPressed: onReveal,
                  child: Text(L10n.of(context).yes_please),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class ReelLoading extends StatelessWidget {
  const ReelLoading({super.key});

  @override
  Widget build(BuildContext context) {
    return const ColoredBox(
      color: Colors.black,
      child: Center(child: CircularProgressIndicator()),
    );
  }
}

class ReelMessage extends StatelessWidget {
  final IconData icon;
  final String message;
  final String actionLabel;
  final Future<void> Function() onAction;

  const ReelMessage({
    super.key,
    required this.icon,
    required this.message,
    required this.actionLabel,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ColoredBox(
      color: Colors.black,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, color: Colors.white54, size: 44),
                const SizedBox(height: AppSpace.lg),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: AppSpace.xl),
                TextButton(
                  onPressed: () => unawaited(onAction()),
                  child: Text(actionLabel),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
