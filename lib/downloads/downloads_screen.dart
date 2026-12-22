import 'dart:io';

import 'package:flutter_triple/flutter_triple.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:pref/pref.dart';
import 'package:quax/app/design_tokens.dart';
import 'package:quax/client/active_account_button.dart';
import 'package:quax/constants.dart';
import 'package:quax/downloads/downloads_model.dart';
import 'package:quax/downloads/downloads_tweets_tab.dart';
import 'package:quax/downloads/network_monitor.dart';
import 'package:quax/generated/l10n.dart';
import 'package:quax/library/library_model.dart';
import 'package:quax/library/library_screen.dart';
import 'package:quax/library/library_storage_sheet.dart';
import 'package:quax/ui/app_bars.dart';
import 'package:quax/ui/app_states.dart';
import 'package:quax/ui/errors.dart';
import 'package:quax/utils/downloads.dart';

/// The Download tab: the queue on one side, the hidden library (the gallery
/// where finished clips play) on the other — toggled like the home feed.
class DownloadsTab extends StatefulWidget {
  final BasePrefService prefs;
  final ScrollController scrollController;

  const DownloadsTab({
    super.key,
    required this.prefs,
    required this.scrollController,
  });

  @override
  State<DownloadsTab> createState() => _DownloadsTabState();
}

class _DownloadsTabState extends State<DownloadsTab>
    with
        SingleTickerProviderStateMixin,
        AutomaticKeepAliveClientMixin<DownloadsTab> {
  late final TabController _tabController = TabController(
    length: 3,
    vsync: this,
  );
  late final DownloadsModel _queue = DownloadsModel();
  final Set<String> _selected = {};

  bool get _selectionActive => _selected.isNotEmpty;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _queue.load();
    _tabController.addListener(_clearSelectionOnTabChange);
  }

  void _clearSelectionOnTabChange() {
    if (_tabController.indexIsChanging) return;
    if (_tabController.index != 0 && _selected.isNotEmpty) {
      setState(_selected.clear);
    }
  }

  @override
  void dispose() {
    _tabController.removeListener(_clearSelectionOnTabChange);
    _tabController.dispose();
    super.dispose();
  }

  void _toggleSelection(String fileName) {
    setState(() {
      if (!_selected.remove(fileName)) _selected.add(fileName);
    });
  }

  void _pauseSelected() {
    for (final name in _selected) {
      final item = _queue.itemFor(name);
      // pause() has no status guard; calling it on a finished row turned
      // "Saved the media" back into "Paused".
      if (item?.status == DownloadStatus.queued ||
          item?.status == DownloadStatus.running) {
        _queue.pause(name);
      }
    }
    setState(_selected.clear);
  }

  void _resumeSelected() {
    final resumable = _queue.state
        .where(
          (item) =>
              _selected.contains(item.fileName) &&
              (item.status == DownloadStatus.paused ||
                  item.status == DownloadStatus.error),
        )
        .toList();
    for (final item in resumable) {
      retryDownload(context, item, prefs: widget.prefs);
    }
    setState(_selected.clear);
  }

  void _deleteSelected() {
    final victims = _queue.state
        .where((item) => _selected.contains(item.fileName))
        .toList();
    for (final item in victims) {
      if (item.status == DownloadStatus.running) {
        _queue.cancel(item.fileName);
      } else {
        _queue.remove(item.fileName);
      }
    }
    setState(_selected.clear);
  }

  /// The queue app bar: queue-wide actions normally, selection actions while
  /// entries are selected.
  List<Widget> _buildActions(
    BuildContext context,
    List<DownloadQueueItem> queue,
  ) {
    if (_selectionActive) {
      return [
        IconButton(
          icon: const Icon(Icons.pause_circle_outline),
          tooltip: L10n.of(context).pause,
          onPressed: _pauseSelected,
        ),
        IconButton(
          icon: const Icon(Icons.play_circle_outline),
          tooltip: L10n.of(context).resume,
          onPressed: _resumeSelected,
        ),
        IconButton(
          icon: const Icon(Icons.delete_outline),
          tooltip: L10n.of(context).delete,
          onPressed: _deleteSelected,
        ),
        IconButton(
          icon: const Icon(Icons.close),
          tooltip: L10n.of(context).close,
          onPressed: () => setState(_selected.clear),
        ),
      ];
    }

    final hasActive = queue.any(
      (item) =>
          item.status == DownloadStatus.running ||
          item.status == DownloadStatus.queued,
    );
    final hasResumable = queue.any(
      (item) =>
          item.status == DownloadStatus.paused ||
          item.status == DownloadStatus.error,
    );
    final hasFinished = queue.any((item) => item.status == DownloadStatus.done);

    return [
      if (hasActive)
        IconButton(
          icon: const Icon(Icons.pause_circle_outline),
          tooltip: L10n.of(context).pause_all,
          onPressed: _queue.pauseAll,
        ),
      if (hasResumable)
        IconButton(
          icon: const Icon(Icons.play_circle_outline),
          tooltip: L10n.of(context).resume_all,
          onPressed: () {
            final resumable = queue
                .where(
                  (item) =>
                      item.status == DownloadStatus.paused ||
                      item.status == DownloadStatus.error,
                )
                .toList();
            for (final item in resumable) {
              retryDownload(context, item, prefs: widget.prefs);
            }
          },
        ),
      if (hasFinished)
        IconButton(
          icon: const Icon(Icons.delete_sweep_outlined),
          tooltip: L10n.of(context).delete,
          onPressed: _queue.clearFinished,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    // The Scaffold and the TabBarView sit outside the ScopedBuilder on
    // purpose. DownloadsModel.update() fires ~4x a second while a transfer
    // runs (progress is a read-modify-write of the whole list), and the
    // gallery tab does not depend on the queue at all — it reads LibraryModel
    // and subscribes to the done-listener itself. Leaving it inside meant the
    // whole library grid rebuilt four times a second, exactly while the reader
    // was looking at it.
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leading: _selectionActive
            ? IconButton(
                icon: const Icon(Icons.close),
                tooltip: L10n.of(context).close,
                onPressed: () => setState(_selected.clear),
              )
            : const ActiveAccountButton(),
        title: _selectionActive
            ? Text('${_selected.length}')
            : Text(L10n.of(context).downloads),
        shape: appBarBorder(context),
        actions: [
          ScopedBuilder<DownloadsModel, List<DownloadQueueItem>>(
            store: _queue,
            onError: (_, e) => Center(child: Text(e.toString())),
            onLoading: (_) => const Center(child: CircularProgressIndicator()),
            onState: (_, queue) => Row(
              mainAxisSize: MainAxisSize.min,
              children: _buildActions(context, queue),
            ),
          ),
        ],
        bottom: _selectionActive
            ? null
            : appBarBottom(
                TabBar(
                  controller: _tabController,
                  tabs: [
                    Tab(text: L10n.of(context).queue),
                    Tab(text: L10n.of(context).gallery),
                    Tab(text: L10n.of(context).tweets),
                  ],
                ),
              ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          ScopedBuilder<DownloadsModel, List<DownloadQueueItem>>(
            store: _queue,
            onError: (_, e) => Center(child: Text(e.toString())),
            onLoading: (_) => const Center(child: CircularProgressIndicator()),
            onState: (_, queue) => _QueueList(
              queue: queue,
              prefs: widget.prefs,
              selectedNames: _selected,
              onToggle: _toggleSelection,
            ),
          ),
          _GalleryTab(prefs: widget.prefs),
          DownloadsTweetsTab(prefs: widget.prefs),
        ],
      ),
    );
  }
}

/// Gallery view of the Download tab: the storage mode and gallery visibility
/// on top, the media grid below.
class _GalleryTab extends StatefulWidget {
  final BasePrefService prefs;

  const _GalleryTab({required this.prefs});

  @override
  State<_GalleryTab> createState() => _GalleryTabState();
}

class _GalleryTabState extends State<_GalleryTab> {
  late final LibraryModel _model = LibraryModel(widget.prefs);
  bool _busy = false;
  int _storageRevision = 0;

  @override
  void initState() {
    super.initState();
    widget.prefs.addKeyListener(optionLibraryPath, _onLibraryLocationChanged);
    widget.prefs.addKeyListener(
      optionLibraryStorageMode,
      _onLibraryLocationChanged,
    );
    widget.prefs.addKeyListener(
      optionLibraryVisibleInGallery,
      _onGalleryVisibilityChanged,
    );
  }

  @override
  void dispose() {
    widget.prefs.removeKeyListener(
      optionLibraryPath,
      _onLibraryLocationChanged,
    );
    widget.prefs.removeKeyListener(
      optionLibraryStorageMode,
      _onLibraryLocationChanged,
    );
    widget.prefs.removeKeyListener(
      optionLibraryVisibleInGallery,
      _onGalleryVisibilityChanged,
    );
    super.dispose();
  }

  void _onLibraryLocationChanged() {
    if (!mounted) return;
    setState(() => _storageRevision++);
  }

  void _onGalleryVisibilityChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _toggle(bool value) async {
    if (_busy) return;
    setState(() => _busy = true);

    final ok = await _model.setGalleryVisible(value);
    if (!mounted) return;
    setState(() => _busy = false);

    final l10n = L10n.of(context);
    if (!ok) {
      showSnackBar(context, icon: '🙊', message: l10n.gallery_toggle_failed);
      return;
    }

    setState(() {});
    showSnackBar(
      context,
      icon: value ? '👀' : '🙈',
      message: value ? l10n.gallery_shown : l10n.gallery_hidden,
    );
  }

  Future<void> _manage() async {
    await showLibraryStorageSheet(context, widget.prefs);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final configured = _model.isConfigured;
    final hidden = _model.isHidden;
    final visible = _model.galleryVisible;
    final path = _model.libraryPath;
    final l10n = L10n.of(context);

    return Column(
      children: [
        Card(
          margin: const EdgeInsets.fromLTRB(
            AppSpace.lg,
            AppSpace.sm,
            AppSpace.lg,
            AppSpace.xs,
          ),
          child: hidden
              ? Row(
                  children: [
                    Expanded(
                      child: SwitchListTile(
                        value: false,
                        onChanged: null,
                        secondary: const Icon(Icons.shield_outlined),
                        title: Text(l10n.show_in_gallery),
                        subtitle: Text(
                          l10n.library_hidden_gallery_note,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.tune),
                      tooltip: l10n.library_storage_manage,
                      onPressed: _manage,
                    ),
                  ],
                )
              : Row(
                  children: [
                    Expanded(
                      child: SwitchListTile(
                        value: visible,
                        onChanged: configured && !_busy ? _toggle : null,
                        secondary: Icon(
                          visible
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                        ),
                        title: Text(l10n.show_in_gallery),
                        subtitle: Text(
                          configured ? path : l10n.not_set,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.tune),
                      tooltip: l10n.library_storage_manage,
                      onPressed: _manage,
                    ),
                  ],
                ),
        ),
        Expanded(
          child: LibraryScreen(
            key: ValueKey(_storageRevision),
            prefs: widget.prefs,
          ),
        ),
      ],
    );
  }
}

class _QueueList extends StatelessWidget {
  final List<DownloadQueueItem> queue;
  final BasePrefService prefs;
  final Set<String> selectedNames;
  final void Function(String fileName) onToggle;

  const _QueueList({
    required this.queue,
    required this.prefs,
    required this.selectedNames,
    required this.onToggle,
  });

  bool get selectionActive => selectedNames.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    if (queue.isEmpty) {
      return AppEmptyState(
        message: L10n.of(context).downloads_empty,
        icon: Icons.download_for_offline_outlined,
      );
    }

    return ReorderableListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 8),
      buildDefaultDragHandles: false,
      itemCount: queue.length,
      onReorderItem: (oldIndex, newIndex) =>
          DownloadsModel().moveItem(oldIndex, newIndex),
      itemBuilder: (context, index) {
        final item = queue[index];
        final scheme = Theme.of(context).colorScheme;
        final selected = selectedNames.contains(item.fileName);

        return Dismissible(
          key: ValueKey('queue-${item.fileName}'),
          direction: DismissDirection.endToStart,
          background: Container(
            alignment: Alignment.centerRight,
            padding: const EdgeInsets.only(right: 28),
            margin: const EdgeInsets.fromLTRB(
              AppSpace.lg,
              AppSpace.xs,
              AppSpace.lg,
              AppSpace.xs,
            ),
            decoration: BoxDecoration(
              color: scheme.errorContainer,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Icon(Icons.delete_outline, color: scheme.onErrorContainer),
          ),
          onDismissed: (_) {
            if (item.status == DownloadStatus.running) {
              DownloadsModel().cancel(item.fileName);
            } else {
              DownloadsModel().remove(item.fileName);
            }
          },
          child: GestureDetector(
            onTap: selectionActive ? () => onToggle(item.fileName) : null,
            onLongPress: () => onToggle(item.fileName),
            child: Stack(
              children: [
                switch (item.status) {
                  DownloadStatus.queued => ValueListenableBuilder<bool?>(
                    valueListenable: NetworkMonitor().metered,
                    builder: (context, metered, _) => _QueuedCard(
                      item: item,
                      dragIndex: index,
                      waitingForWifi:
                          (prefs.get<bool>(optionDownloadWifiOnly) ?? false) &&
                          metered == true,
                    ),
                  ),
                  DownloadStatus.running => _RunningCard(item: item),
                  DownloadStatus.paused => _PausedCard(
                    item: item,
                    prefs: prefs,
                  ),
                  DownloadStatus.error => _ErrorCard(item: item, prefs: prefs),
                  DownloadStatus.done => _DoneCard(item: item, prefs: prefs),
                },
                if (selected)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: Container(
                        margin: const EdgeInsets.fromLTRB(
                          AppSpace.lg,
                          AppSpace.xs,
                          AppSpace.lg,
                          AppSpace.xs,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.primary.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                    ),
                  ),
                if (selected)
                  Positioned(
                    top: 14,
                    right: 18,
                    child: Icon(
                      Icons.check_circle,
                      color: scheme.primary,
                      size: 20,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _TypeAvatar extends StatelessWidget {
  final DownloadQueueItem item;
  final Color? color;

  const _TypeAvatar({required this.item, this.color});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      width: AppSize.avatar,
      height: AppSize.avatar,
      decoration: BoxDecoration(
        color: (color ?? theme.colorScheme.primary).withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Icon(
        item.isVideo ? Icons.smart_display_outlined : Icons.image_outlined,
        color: color ?? theme.colorScheme.primary,
      ),
    );
  }
}

/// Waiting its turn in the one-at-a-time queue. The drag handle lets the
/// reader put it anywhere in the waiting order.
class _QueuedCard extends StatelessWidget {
  final DownloadQueueItem item;
  final int? dragIndex;
  final bool waitingForWifi;

  const _QueuedCard({
    required this.item,
    this.dragIndex,
    this.waitingForWifi = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.fromLTRB(
        AppSpace.lg,
        AppSpace.xs,
        AppSpace.lg,
        AppSpace.xs,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpace.lg,
          AppSpace.md,
          AppSpace.sm,
          AppSpace.md,
        ),
        child: Row(
          children: [
            if (dragIndex != null)
              ReorderableDelayedDragStartListener(
                index: dragIndex!,
                child: Icon(
                  Icons.drag_indicator,
                  size: 20,
                  color: theme.colorScheme.outline,
                ),
              ),
            _TypeAvatar(item: item, color: theme.colorScheme.tertiary),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.fileName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    waitingForWifi
                        ? L10n.of(context).waiting_for_wifi
                        : L10n.of(context).queue,
                    style: theme.textTheme.labelSmall,
                  ),
                ],
              ),
            ),
            IconButton(
              icon: const Icon(Icons.close),
              tooltip: L10n.of(context).cancel,
              onPressed: () => DownloadsModel().cancel(item.fileName),
            ),
          ],
        ),
      ),
    );
  }
}

class _RunningCard extends StatelessWidget {
  final DownloadQueueItem item;

  const _RunningCard({required this.item});

  String get _details {
    final parts = <String>[];
    if (item.totalBytes != null && item.totalBytes! > 0) {
      parts.add(
        '${(item.receivedBytes / item.totalBytes! * 100).clamp(0, 100).toStringAsFixed(0)}%',
      );
    }
    parts.add(
      item.totalMb == null
          ? '${item.receivedMb.toStringAsFixed(1)} MB'
          : '${item.receivedMb.toStringAsFixed(1)} / ${item.totalMb!.toStringAsFixed(1)} MB',
    );
    if (item.speedMbPerSec > 0.05) {
      parts.add('${item.speedMbPerSec.toStringAsFixed(1)} MB/s');
    }
    return parts.join(' \u00b7 ');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fraction = item.totalBytes == null || item.totalBytes == 0
        ? null
        : (item.receivedBytes / item.totalBytes!).clamp(0.0, 1.0);

    return Card(
      margin: const EdgeInsets.fromLTRB(
        AppSpace.lg,
        AppSpace.xs,
        AppSpace.lg,
        AppSpace.xs,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpace.lg,
          AppSpace.md,
          AppSpace.sm,
          AppSpace.md,
        ),
        child: Row(
          children: [
            _TypeAvatar(item: item),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.fileName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: fraction,
                      minHeight: 6,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(_details, style: theme.textTheme.labelSmall),
                ],
              ),
            ),
            IconButton(
              icon: const Icon(Icons.pause),
              tooltip: L10n.of(context).pause,
              onPressed: () => DownloadsModel().pause(item.fileName),
            ),
            IconButton(
              icon: const Icon(Icons.close),
              tooltip: L10n.of(context).cancel,
              onPressed: () => DownloadsModel().cancel(item.fileName),
            ),
          ],
        ),
      ),
    );
  }
}

/// Held by the user: the partial file is intact, resuming goes back through
/// the queue and continues with a Range request.
class _PausedCard extends StatelessWidget {
  final DownloadQueueItem item;
  final BasePrefService prefs;

  const _PausedCard({required this.item, required this.prefs});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.fromLTRB(
        AppSpace.lg,
        AppSpace.xs,
        AppSpace.lg,
        AppSpace.xs,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpace.lg,
          AppSpace.md,
          AppSpace.sm,
          AppSpace.md,
        ),
        child: Row(
          children: [
            _TypeAvatar(item: item, color: theme.colorScheme.tertiary),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.fileName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${item.heldForWifi ? L10n.of(context).waiting_for_wifi : L10n.of(context).paused}'
                    '${item.totalMb == null ? '' : ' \u00b7 ${item.receivedMb.toStringAsFixed(1)} MB'}',
                    style: theme.textTheme.labelSmall,
                  ),
                ],
              ),
            ),
            IconButton(
              icon: const Icon(Icons.play_arrow),
              tooltip: L10n.of(context).resume,
              onPressed: () => retryDownload(context, item, prefs: prefs),
            ),
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: L10n.of(context).delete,
              onPressed: () => DownloadsModel().remove(item.fileName),
            ),
          ],
        ),
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  final DownloadQueueItem item;
  final BasePrefService prefs;

  const _ErrorCard({required this.item, required this.prefs});

  String _message(BuildContext context) {
    final l10n = L10n.of(context);
    final error = item.error;
    if (error == null || error.isEmpty) return l10n.download_failed;
    if (error == 'interrupted') return l10n.download_interrupted;
    if (error == 'no_space') return l10n.download_no_space;
    if (error == 'incomplete') return l10n.download_incomplete;
    if (error == 'save_unavailable') return l10n.download_save_unavailable;
    if (error == 'timeout') return l10n.download_timed_out;
    if (error.startsWith('HTTP ')) return l10n.download_server_error;
    // Never surface a raw SocketException/TimeoutException in the queue.
    return l10n.download_failed;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final message = _message(context);

    return Card(
      margin: const EdgeInsets.fromLTRB(
        AppSpace.lg,
        AppSpace.xs,
        AppSpace.lg,
        AppSpace.xs,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpace.lg,
          AppSpace.md,
          AppSpace.sm,
          AppSpace.md,
        ),
        child: Row(
          children: [
            _TypeAvatar(item: item, color: theme.colorScheme.error),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.fileName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    message,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: L10n.of(context).retry,
              onPressed: () => retryDownload(context, item, prefs: prefs),
            ),
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: L10n.of(context).delete,
              onPressed: () => DownloadsModel().remove(item.fileName),
            ),
          ],
        ),
      ),
    );
  }
}

class _DoneCard extends StatelessWidget {
  final DownloadQueueItem item;
  final BasePrefService prefs;

  const _DoneCard({required this.item, required this.prefs});

  Future<void> _open(BuildContext context) async {
    final libraryModel = LibraryModel(prefs);
    final legacyPath = item.savedPath;
    if (legacyPath?.startsWith('content://') == true) {
      final ok = await libraryModel.openSavedMedia(uri: legacyPath);
      if (!ok && context.mounted) {
        showSnackBar(
          context,
          icon: '🙊',
          message: L10n.of(context).oops_something_went_wrong,
        );
      }
      return;
    }
    if (legacyPath?.startsWith('/document/') == true) {
      if (context.mounted) {
        showSnackBar(
          context,
          icon: '🙊',
          message: L10n.of(context).download_save_unavailable,
        );
      }
      return;
    }
    if (item.savedUri != null && item.savedUri!.isNotEmpty) {
      final ok = await libraryModel.openSavedMedia(uri: item.savedUri);
      if (!ok && context.mounted) {
        showSnackBar(
          context,
          icon: '🙊',
          message: L10n.of(context).oops_something_went_wrong,
        );
      }
      return;
    }
    final libraryPath = prefs.get<String>(optionLibraryPath);
    if (libraryPath == null || libraryPath.isEmpty) return;

    // A duplicate name is saved with a timestamp suffix; opening
    // libraryPath/fileName then showed the previous file with that name. After
    // a library move the saved path can be stale, so fall back to the current
    // root before giving up.
    var path = item.savedPath;
    if (path == null || !await File(path).exists()) {
      path = p.join(libraryPath, item.fileName);
    }
    final ok = await libraryModel.openExternally(path);
    if (!ok && context.mounted) {
      showSnackBar(
        context,
        icon: '🙊',
        message: L10n.of(context).oops_something_went_wrong,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.fromLTRB(
        AppSpace.lg,
        AppSpace.xs,
        AppSpace.lg,
        AppSpace.xs,
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _open(context),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpace.lg,
            AppSpace.md,
            AppSpace.sm,
            AppSpace.md,
          ),
          child: Row(
            children: [
              Container(
                width: AppSize.avatar,
                height: AppSize.avatar,
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHigh,
                  borderRadius: AppRadius.mdAll,
                ),
                child: Icon(
                  Icons.check,
                  color: theme.colorScheme.onSurface,
                  size: AppSize.icon,
                ),
              ),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      L10n.of(context).successfully_saved_the_media,
                      style: theme.textTheme.labelSmall,
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.delete_outline),
                tooltip: L10n.of(context).delete,
                onPressed: () => DownloadsModel().remove(item.fileName),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
