import 'dart:async';
import 'dart:io';

import 'package:extended_image/extended_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pref/pref.dart';
import 'package:quax/app/design_tokens.dart';
import 'package:quax/constants.dart';
import 'package:quax/downloads/downloads_model.dart';
import 'package:quax/downloads/saved_tweets.dart';
import 'package:quax/generated/l10n.dart';
import 'package:quax/library/library_model.dart';
import 'package:quax/library/library_presence.dart';
import 'package:quax/status.dart';
import 'package:quax/user.dart';
import 'package:quax/utils/storage_report.dart';

/// Downloads grouped by the post they came from. The queue keeps only bounded
/// history; this tab reads the library ledgers, so a file stays listed for as
/// long as it exists on disk.
class DownloadsTweetsTab extends StatefulWidget {
  const DownloadsTweetsTab({super.key, required this.prefs});

  final BasePrefService prefs;

  @override
  State<DownloadsTweetsTab> createState() => _DownloadsTweetsTabState();
}

class _DownloadsTweetsTabState extends State<DownloadsTweetsTab>
    with AutomaticKeepAliveClientMixin {
  static const _queueListenerKey = 'downloads-tweets-tab';

  late final LibraryModel _library = LibraryModel(widget.prefs);
  final DownloadsModel _queue = DownloadsModel();

  List<SavedMediaGroup>? _groups;
  bool _reloading = false;
  bool _reloadAgain = false;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _queue.addDoneListener(_queueListenerKey, _reload);
    LibraryPresence.revision.addListener(_reload);
    _reload();
  }

  @override
  void dispose() {
    _queue.removeDoneListener(_queueListenerKey);
    LibraryPresence.revision.removeListener(_reload);
    super.dispose();
  }

  Future<void> _reload() async {
    if (_reloading) {
      _reloadAgain = true;
      return;
    }
    _reloading = true;
    try {
      do {
        _reloadAgain = false;
        await _library.refresh();
        final groups = await _readGroups();
        if (mounted) setState(() => _groups = groups);
      } while (_reloadAgain);
    } finally {
      _reloading = false;
      if (_reloadAgain) unawaited(_reload());
    }
  }

  Future<List<SavedMediaGroup>> _readGroups() async {
    final root = _library.libraryPath;
    if (root.isEmpty) return const [];
    final media = await _library.localMediaMapping();
    final refs = await SavedTweetIndex(root).load();
    return groupSavedMedia(
      mediaUrls: media,
      refs: refs,
      entries: _library.state,
    );
  }

  void _openTweet(SavedMediaGroup group) {
    final id = group.tweetId;
    if (id == null) return;
    Navigator.of(context).pushNamed(
      routeStatus,
      arguments: StatusScreenArguments(
        id: id,
        username: group.username,
        tweetOpened: true,
      ),
    );
  }

  Future<void> _delete(SavedMediaItem item) async {
    final l10n = L10n.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.delete_saved_media_title),
        content: Text(l10n.delete_saved_media_body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    await _library.deleteEntry(item.entry);
    final root = _library.libraryPath;
    if (root.isNotEmpty) await SavedTweetIndex(root).removeUrls([item.url]);
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final groups = _groups;
    if (groups == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (groups.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.xl),
          child: Text(
            L10n.of(context).downloaded_posts_empty,
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _reload,
      child: ListView.builder(
        padding: const EdgeInsets.symmetric(vertical: AppSpace.sm),
        itemCount: groups.length,
        itemBuilder: (context, index) => _buildCard(context, groups[index]),
      ),
    );
  }

  Widget _buildCard(BuildContext context, SavedMediaGroup group) {
    final theme = Theme.of(context);
    final tweetId = group.tweetId;
    final username = group.username;
    final total = group.items.fold<int>(
      0,
      (sum, item) => sum + item.entry.size,
    );
    final title = username == null
        ? group.items.first.entry.name
        : '@$username';
    final subtitle = tweetId == null
        ? formatBytes(total)
        : '#$tweetId · ${formatBytes(total)}';

    return Column(
      children: [
        InkWell(
          onTap: tweetId == null ? null : () => _openTweet(group),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpace.lg,
              AppSpace.sm,
              AppSpace.lg,
              AppSpace.sm,
            ),
            child: Row(
              children: [
                UserAvatar(uri: null, size: 36),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: AppSpace.xxs),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (tweetId != null)
                  Icon(
                    Icons.chevron_right,
                    size: AppSize.icon,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg),
          child: Wrap(
            spacing: AppSpace.xs,
            runSpacing: AppSpace.xs,
            children: [
              for (final item in group.items) _buildMediaTile(context, item),
            ],
          ),
        ),
        const SizedBox(height: AppSpace.sm),
        Divider(height: 1, color: theme.colorScheme.outlineVariant),
      ],
    );
  }

  Widget _buildMediaTile(BuildContext context, SavedMediaItem item) {
    return SizedBox(
      width: 96,
      height: 96,
      child: Stack(
        children: [
          Positioned.fill(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.sm),
              child: _buildPreview(context, item.entry),
            ),
          ),
          Positioned(
            top: AppSpace.xxs,
            right: AppSpace.xxs,
            child: Material(
              color: Colors.black54,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () => _delete(item),
                child: const Padding(
                  padding: EdgeInsets.all(AppSpace.xs),
                  child: Icon(Icons.close, size: 16, color: Colors.white),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPreview(BuildContext context, LibraryEntry entry) {
    if (!entry.isVideo) {
      return ExtendedImage.file(entry.file, fit: BoxFit.cover, cacheWidth: 192);
    }
    return FutureBuilder<String?>(
      future: _library.thumbnailFor(entry),
      builder: (context, snapshot) {
        final thumbPath = snapshot.data;
        if (thumbPath == null) {
          return ColoredBox(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: const Center(child: Icon(Icons.play_circle_outline)),
          );
        }
        return ExtendedImage.file(
          File(thumbPath),
          fit: BoxFit.cover,
          cacheWidth: 192,
        );
      },
    );
  }
}
