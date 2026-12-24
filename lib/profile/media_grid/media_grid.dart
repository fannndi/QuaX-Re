import 'package:extended_image/extended_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:infinite_scroll_pagination/infinite_scroll_pagination.dart';
import 'package:pref/pref.dart';
import 'package:provider/provider.dart';
import 'package:quax/app/design_tokens.dart';
import 'package:quax/constants.dart';
import 'package:quax/generated/l10n.dart';
import 'package:quax/profile/media_grid/gif_playback_gate.dart';
import 'package:quax/profile/media_grid/media_grid_items/media_grid_item.dart';
import 'package:quax/profile/profile.dart';
import 'package:quax/status.dart';
import 'package:quax/tweet/_video_overlays.dart';
import 'package:quax/ui/app_states.dart';
import 'package:quax/ui/errors.dart';
import 'package:quax/ui/skeletons.dart';
import 'package:quax/utils/paging.dart';
import 'package:visibility_detector/visibility_detector.dart';

class MediaGrid extends StatefulWidget {
  final PagingController<int, MediaGridItem> controller;
  final String firstPageErrorPrefix;
  final String newPageErrorPrefix;
  final String emptyMessage;
  final Future<void> Function()? onRefresh;

  const MediaGrid({
    super.key,
    required this.controller,
    required this.firstPageErrorPrefix,
    required this.newPageErrorPrefix,
    required this.emptyMessage,
    this.onRefresh,
  });

  @override
  State<MediaGrid> createState() => _MediaGridState();
}

class _MediaGridState extends State<MediaGrid>
    with AutomaticKeepAliveClientMixin<MediaGrid> {
  @override
  bool get wantKeepAlive => true;

  final GifPlaybackGate _gifGate = GifPlaybackGate();

  @override
  void dispose() {
    _gifGate.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);

    // listen: false: PrefService is an InheritedNotifier, so the listening
    // variant rebuilds the whole grid on every pref write.
    var columns =
        PrefService.of(
          context,
          listen: false,
        ).get<int>(optionMediaGridColumns) ??
        3;

    return RefreshIndicator(
      onRefresh: widget.onRefresh ?? () async => widget.controller.refresh(),
      child: PagingListener<int, MediaGridItem>(
        controller: widget.controller,
        builder: (context, state, fetchNextPage) =>
            PagedGridView<int, MediaGridItem>(
              state: state,
              fetchNextPage: fetchNextPage,
              padding: const EdgeInsets.all(AppSpace.lg),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisSpacing: AppSpace.xs,
                crossAxisSpacing: AppSpace.xs,
                childAspectRatio: 1,
              ),
              addAutomaticKeepAlives: false,
              builderDelegate: PagedChildBuilderDelegate<MediaGridItem>(
                // Like the tweet feeds: fetch the next page while there is still a
                // screen of tiles left, so a long fling never reaches the end.
                invisibleItemsThreshold: 8,
                firstPageProgressIndicatorBuilder: (context) =>
                    MediaGridSkeleton(columns: columns),
                itemBuilder: (context, item, index) => _MediaGridTile(
                  key: ValueKey(item.identity),
                  item: item,
                  gifGate: _gifGate,
                ),
                firstPageErrorIndicatorBuilder: (context, _) =>
                    FullPageErrorWidget(
                      error: pagingErrorOf(state)?.error,
                      stackTrace: pagingErrorOf(state)?.stackTrace,
                      prefix: widget.firstPageErrorPrefix,
                      onRetry: fetchNextPage,
                    ),
                newPageErrorIndicatorBuilder: (context, _) => FullPageErrorWidget(
                  error: pagingErrorOf(state)?.error,
                  stackTrace: pagingErrorOf(state)?.stackTrace,
                  prefix: widget.newPageErrorPrefix,
                  onRetry: fetchNextPage,
                ),
                noItemsFoundIndicatorBuilder: (context) => AppEmptyState(
                  message: widget.emptyMessage,
                  icon: Icons.photo_library_outlined,
                ),
              ),
            ),
      ),
    );
  }
}

class _MediaGridTile extends StatefulWidget {
  final MediaGridItem item;
  final GifPlaybackGate gifGate;

  const _MediaGridTile({super.key, required this.item, required this.gifGate});

  @override
  State<_MediaGridTile> createState() => _MediaGridTileState();
}

class _MediaGridTileState extends State<_MediaGridTile> {
  bool _showMedia = false;
  bool _revealed = false;

  @override
  void initState() {
    super.initState();

    final hidden =
        widget.item.possiblySensitive &&
        context.read<TweetContextState>().hideSensitive;
    var disableAutoload =
        PrefService.of(
          context,
          listen: false,
        ).get<bool>(optionMediaDisableAutoload) ??
        false;
    if (disableAutoload && !hidden) {
      cachedImageExists(widget.item.thumbnailUrl).then((value) {
        if (mounted) {
          setState(() {
            _showMedia = value;
          });
        }
      });
    } else {
      _showMedia = !disableAutoload;
    }
  }

  String _getMediaTypeLabel(BuildContext context, MediaGridItem item) {
    final l10n = L10n.of(context);
    return switch (item) {
      GifGridItem() => l10n.media,
      PhotoGridItem() => l10n.photos.toLowerCase(),
      VideoGridItem() => l10n.videos.toLowerCase(),
    };
  }

  void _openTweet() {
    Navigator.pushNamed(
      context,
      routeStatus,
      arguments: StatusScreenArguments(
        id: widget.item.tweetId,
        username: widget.item.username,
        tweetOpened: true,
        initialMediaIndex: widget.item.mediaIndex,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final hideSensitive = context.watch<TweetContextState>().hideSensitive;

    Widget body;
    if (item.possiblySensitive && hideSensitive && !_revealed) {
      body = Semantics(
        button: true,
        label: L10n.of(context).possibly_sensitive_tweet,
        child: InkWell(
          onTap: () => setState(() => _revealed = true),
          child: ColoredBox(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.visibility_off_outlined, size: 20),
                  const SizedBox(height: 2),
                  Flexible(
                    child: Text(
                      L10n.of(context).possibly_sensitive,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    } else if (_showMedia) {
      body = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _openTweet,
        child: item is GifGridItem
            ? _GifGridCell(item: item, gate: widget.gifGate)
            : item.toWidget(context),
      );
    } else {
      body = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _showMedia = true),
        child: Container(
          color: Colors.black26,
          alignment: Alignment.center,
          padding: const EdgeInsets.all(8),
          child: Text(
            L10n.of(context).tap_to_show_getMediaType_item_type(
              _getMediaTypeLabel(context, item),
            ),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    return ClipRRect(borderRadius: AppRadius.smAll, child: body);
  }
}

/// A grid GIF cell that animates only while the shared [GifPlaybackGate] grants
/// it one of the limited playback slots; otherwise it shows a static thumbnail.
class _GifGridCell extends StatefulWidget {
  final GifGridItem item;
  final GifPlaybackGate gate;

  const _GifGridCell({required this.item, required this.gate});

  @override
  State<_GifGridCell> createState() => _GifGridCellState();
}

class _GifGridCellState extends State<_GifGridCell> {
  final Key _visibilityKey = UniqueKey();

  @override
  void initState() {
    super.initState();
    widget.gate.addListener(_onGrantsChanged);
  }

  void _onGrantsChanged() {
    if (!mounted) return;
    // The gate can notify from another cell's dispose(), i.e. while the tree is
    // locked during the build/finalize phase — calling setState() then throws.
    // Defer the rebuild to after the frame in that case.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  @override
  void dispose() {
    widget.gate.removeListener(_onGrantsChanged);
    widget.gate.forget(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return VisibilityDetector(
      key: _visibilityKey,
      onVisibilityChanged: (info) =>
          widget.gate.report(this, info.visibleFraction),
      child: widget.gate.isGranted(this)
          ? widget.item.toWidget(context)
          : Stack(
              fit: StackFit.expand,
              children: [
                ExtendedImage.network(
                  widget.item.thumbnailUrl,
                  cache: true,
                  cacheWidth: gridThumbnailCacheWidth(context),
                  fit: BoxFit.cover,
                ),
                const Positioned(left: 6, bottom: 6, child: GifBadge()),
              ],
            ),
    );
  }
}
