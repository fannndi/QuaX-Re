import 'dart:async';
import 'dart:io';

import 'package:extended_image/extended_image.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pref/pref.dart';
import 'package:quax/app/design_tokens.dart';
import 'package:quax/constants.dart';
import 'package:quax/downloads/video_cache.dart';
import 'package:quax/generated/l10n.dart';
import 'package:quax/library/library_model.dart';
import 'package:quax/library/library_storage_sheet.dart';
import 'package:quax/settings/endpoint_check.dart';
import 'package:quax/utils/crash_log.dart';
import 'package:quax/utils/storage_report.dart';
import 'package:quax/utils/timeline_cache.dart';

/// The whole Settings experience on one page — privacy, appearance,
/// downloads & media, cache, about. The account manager is deliberately not
/// here: switching accounts lives in the home app bar's account sheet.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  PackageInfo _packageInfo = PackageInfo(
    appName: '',
    packageName: '',
    version: '',
    buildNumber: '',
  );

  @override
  void initState() {
    super.initState();
    Future.microtask(() async {
      final info = await PackageInfo.fromPlatform();
      if (mounted) setState(() => _packageInfo = info);
    });
  }

  List<DropdownMenuItem<String>> _qualityItems() => [
    DropdownMenuItem(value: 'thumb', child: Text(L10n.current.quality_low)),
    DropdownMenuItem(value: 'small', child: Text(L10n.current.quality_medium)),
    DropdownMenuItem(value: 'medium', child: Text(L10n.current.quality_high)),
    DropdownMenuItem(value: 'large', child: Text(L10n.current.quality_maximum)),
  ];

  @override
  Widget build(BuildContext context) {
    // The page itself does not need to rebuild on every preference write;
    // the tiles that do are wrapped in a listening Builder below.
    final prefs = PrefService.of(context, listen: false);
    final appVersion = 'v${_packageInfo.version}+${_packageInfo.buildNumber}';

    return Scaffold(
      appBar: AppBar(title: Text(L10n.of(context).settings)),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          8,
          16,
          16 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          _SettingsSection(
            title: L10n.of(context).general,
            tiles: [
              PrefSwitch(
                title: Text(L10n.of(context).disable_screenshots),
                subtitle: Text(L10n.of(context).disable_screenshots_hint),
                pref: optionDisableScreenshots,
              ),
              PrefSwitch(
                title: Text(
                  L10n.of(context).option_open_links_in_embedded_browser_label,
                ),
                subtitle: Text(
                  L10n.of(context)
                      .option_open_links_in_embedded_browser_description,
                ),
                pref: optionOpenLinksInEmbeddedBrowser,
              ),
            ],
          ),
          _SettingsSection(
            title: L10n.of(context).theme,
            tiles: [
              PrefDropdown(
                fullWidth: false,
                underline: const SizedBox.shrink(),
                icon: const Icon(Icons.expand_more, size: 18),
                isDense: true,
                style: Theme.of(context).textTheme.bodyMedium,
                title: Text(L10n.of(context).theme_mode),
                pref: optionThemeMode,
                items: [
                  DropdownMenuItem(
                    value: 'system',
                    child: Text(L10n.of(context).system),
                  ),
                  DropdownMenuItem(
                    value: 'light',
                    child: Text(L10n.of(context).light),
                  ),
                  DropdownMenuItem(
                    value: 'dark',
                    child: Text(L10n.of(context).dark),
                  ),
                ],
              ),
              PrefSwitch(
                title: Text(L10n.of(context).true_black),
                pref: optionThemeTrueBlack,
                subtitle: Text(
                  L10n.of(context).use_true_black_for_the_dark_mode_theme,
                ),
              ),
              PrefSwitch(
                title: Text(L10n.of(context).show_navigation_labels),
                pref: optionShowNavigationLabels,
              ),
            ],
          ),
          _SettingsSection(
            title: L10n.of(context).media,
            tiles: [
              _LibraryFolderTile(prefs: prefs),
              PrefSwitch(
                pref: optionDownloadWifiOnly,
                title: Text(L10n.of(context).download_wifi_only),
                subtitle: Text(
                  L10n.of(context).download_wifi_only_description,
                ),
              ),
              PrefDropdown(
                fullWidth: false,
                underline: const SizedBox.shrink(),
                icon: const Icon(Icons.expand_more, size: 18),
                isDense: true,
                style: Theme.of(context).textTheme.bodyMedium,
                title: Text(L10n.of(context).video_quality),
                subtitle: Text(L10n.of(context).video_quality_description),
                pref: optionMediaVideoQuality,
                items: _qualityItems(),
              ),
              PrefDropdown(
                fullWidth: false,
                underline: const SizedBox.shrink(),
                icon: const Icon(Icons.expand_more, size: 18),
                isDense: true,
                style: Theme.of(context).textTheme.bodyMedium,
                title: Text(L10n.of(context).image_quality),
                subtitle: Text(
                  L10n.of(context).save_bandwidth_using_smaller_images,
                ),
                pref: optionImageQuality,
                items: _qualityItems(),
              ),
              PrefDropdown(
                fullWidth: false,
                underline: const SizedBox.shrink(),
                icon: const Icon(Icons.expand_more, size: 18),
                isDense: true,
                style: Theme.of(context).textTheme.bodyMedium,
                title: Text(L10n.of(context).media_grid_columns),
                subtitle: Text(L10n.of(context).media_grid_columns_description),
                pref: optionMediaGridColumns,
                items: [
                  for (var count in [1, 2, 3, 4, 5])
                    DropdownMenuItem(value: count, child: Text('$count')),
                ],
              ),
              PrefSwitch(
                pref: optionMediaDisableAutoload,
                title: Text(L10n.of(context).load_media_manually),
                subtitle: Text(
                  L10n.of(context).load_media_manually_description,
                ),
              ),
              PrefSwitch(
                pref: optionMediaDefaultMute,
                title: Text(L10n.of(context).mute_videos),
                subtitle: Text(L10n.of(context).mute_video_description),
              ),
              PrefSwitch(
                pref: optionMediaDefaultLoop,
                title: Text(L10n.of(context).loop_videos),
                subtitle: Text(L10n.of(context).loop_videos_description),
              ),
              PrefSwitch(
                pref: optionMediaDefaultAutoPlay,
                title: Text(L10n.of(context).autoplay_videos),
                subtitle: Text(L10n.of(context).autoplay_videos_description),
              ),
              PrefDropdown(
                fullWidth: false,
                underline: const SizedBox.shrink(),
                icon: const Icon(Icons.expand_more, size: 18),
                isDense: true,
                style: Theme.of(context).textTheme.bodyMedium,
                title: Text(L10n.of(context).video_prefetch),
                subtitle: Text(L10n.of(context).video_prefetch_description),
                pref: optionMediaVideoPrefetchSeconds,
                items: [
                  DropdownMenuItem(
                    value: 0,
                    child: Text(L10n.of(context).video_prefetch_unlimited),
                  ),
                  for (var seconds in [1, 5, 15, 30, 60])
                    DropdownMenuItem(
                      value: seconds,
                      child: Text(
                        L10n.of(context).video_prefetch_seconds(seconds),
                      ),
                    ),
                ],
              ),
              PrefSwitch(
                pref: optionMediaBackgroundPlayback,
                title: Text(L10n.of(context).allow_background_play),
                subtitle: Text(
                  L10n.of(context).allow_background_play_description,
                ),
              ),
              PrefSwitch(
                pref: optionMediaAllowBackgroundPlayOtherApps,
                title: Text(L10n.of(context).allow_background_play_other_apps),
                subtitle: Text(
                  L10n.of(context).allow_background_play_other_apps_description,
                ),
              ),
              PrefSwitch(
                pref: optionAutoCacheVideos,
                title: Text(L10n.of(context).auto_cache_videos),
                subtitle: Text(L10n.of(context).auto_cache_videos_description),
              ),
              Builder(
                builder: (tileContext) {
                  final tilePrefs = PrefService.of(tileContext);
                  return PrefSwitch(
                    pref: optionAutoCacheWifiOnly,
                    title: Text(L10n.of(context).auto_cache_wifi_only),
                    disabled:
                        !(tilePrefs.get<bool>(optionAutoCacheVideos) ?? false),
                  );
                },
              ),
              PrefDropdown(
                fullWidth: false,
                underline: const SizedBox.shrink(),
                icon: const Icon(Icons.expand_more, size: 18),
                isDense: true,
                style: Theme.of(context).textTheme.bodyMedium,
                title: Text(L10n.of(context).cache_size_limit),
                pref: optionVideoCacheLimitMb,
                items: [
                  DropdownMenuItem(
                    value: 256,
                    child: Text(L10n.of(context).size_megabytes(256)),
                  ),
                  DropdownMenuItem(
                    value: 512,
                    child: Text(L10n.of(context).size_megabytes(512)),
                  ),
                  DropdownMenuItem(
                    value: 1024,
                    child: Text(L10n.of(context).size_gigabytes(1)),
                  ),
                  DropdownMenuItem(
                    value: 2048,
                    child: Text(L10n.of(context).size_gigabytes(2)),
                  ),
                ],
              ),
            ],
          ),
          _SettingsSection(
            title: L10n.of(context).tweets,
            tiles: [
              PrefSwitch(
                pref: optionHomeVideoOnly,
                title: Text(L10n.of(context).video_only_home),
                subtitle: Text(L10n.of(context).video_only_home_description),
              ),
              PrefSwitch(
                pref: optionHomeHideShortVideos,
                title: Text(L10n.of(context).hide_short_videos_home),
                subtitle: Text(
                  L10n.of(context).hide_short_videos_home_description,
                ),
              ),
              const _HomeShortVideoThresholdTile(),
              PrefSwitch(
                pref: optionUseAbsoluteTimestamp,
                title: Text(L10n.of(context).use_absolute_timestamp),
                subtitle: Text(
                  L10n.of(context).use_absolute_timestamp_description,
                ),
              ),
              PrefSwitch(
                title: Text(L10n.of(context).hide_sensitive_tweets),
                subtitle: Text(
                  L10n.of(context).whether_to_hide_tweets_marked_as_sensitive,
                ),
                pref: optionTweetsHideSensitive,
              ),
              PrefSwitch(
                title: Text(L10n.of(context).always_show_full_tweet_contents),
                subtitle: Text(
                  L10n.of(context).always_show_full_tweet_contents_description,
                ),
                pref: alwaysShowFullTweetContents,
              ),
              PrefSwitch(
                title: Text(
                  L10n.of(context).activate_non_confirmation_bias_mode_label,
                ),
                pref: optionNonConfirmationBiasMode,
                subtitle: Text(
                  L10n.of(context)
                      .activate_non_confirmation_bias_mode_description,
                ),
              ),
            ],
          ),
          _SettingsSection(
            title: L10n.of(context).accessibility,
            tiles: [
              PrefSlider(
                title: Text(L10n.of(context).text_scale_factor),
                subtitle: Text(L10n.of(context).text_scale_factor_description),
                pref: optionTextScaleFactor,
                min: 1.0,
                max: 1.5,
                divisions: 10,
              ),
              PrefSwitch(
                title: Text(L10n.of(context).disable_animations),
                subtitle: Text(L10n.of(context).disable_animations_description),
                pref: optionDisableAnimations,
              ),
            ],
          ),
          _SettingsSection(
            title: L10n.of(context).data,
            tiles: [_StorageTiles(prefs: prefs)],
          ),
          _SettingsSection(
            title: L10n.of(context).app_info,
            tiles: [
              ListTile(
                leading: const Icon(Icons.info_outline),
                title: Text(L10n.of(context).version),
                subtitle: Text(appVersion),
                onTap: () async {
                  await Clipboard.setData(ClipboardData(text: appVersion));
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          L10n.of(context).copied_version_to_clipboard,
                        ),
                      ),
                    );
                  }
                },
              ),
              ListTile(
                leading: const Icon(Icons.bug_report_outlined),
                title: Text(L10n.of(context).crash_log),
                subtitle: Text(L10n.of(context).crash_log_description),
                onTap: () => _showCrashLog(context),
              ),
              ListTile(
                leading: const Icon(Icons.route_outlined),
                title: Text(L10n.of(context).endpoint_checks),
                subtitle: Text(L10n.of(context).endpoint_checks_description),
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const EndpointCheckScreen(),
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.copyright_outlined),
                title: Text(L10n.of(context).licenses),
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: L10n.of(context).fritter,
                  applicationVersion: appVersion,
                  applicationLegalese: L10n.of(context)
                      .released_under_the_mit_license,
                  applicationIcon: Container(
                    margin: const EdgeInsets.all(12),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(48.0),
                      child: Image.asset(
                        'assets/icon.png',
                        height: 48.0,
                        width: 48.0,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// The log a process death leaves behind. Read on demand only: the file can
  /// hold hundreds of kilobytes and the section is seldom opened.
  Future<void> _showCrashLog(BuildContext context) async {
    final l10n = L10n.of(context);
    final text = (await CrashLog.read()).trim();
    if (!context.mounted) return;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.crash_log),
        content: SizedBox(
          width: double.maxFinite,
          child: text.isEmpty
              ? Text(l10n.crash_log_empty)
              : SingleChildScrollView(child: SelectableText(text)),
        ),
        actions: [
          if (text.isNotEmpty)
            TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: text));
                if (!dialogContext.mounted) return;
                ScaffoldMessenger.of(
                  dialogContext,
                ).showSnackBar(SnackBar(content: Text(l10n.crash_log_copied)));
              },
              child: Text(l10n.copy_details),
            ),
          if (text.isNotEmpty)
            TextButton(
              onPressed: () async {
                await CrashLog.clear();
                if (!dialogContext.mounted) return;
                Navigator.of(dialogContext).pop();
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(SnackBar(content: Text(l10n.crash_log_deleted)));
              },
              child: Text(l10n.delete),
            ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(l10n.close),
          ),
        ],
      ),
    );
  }
}

/// The library row: shows the mode and where downloads live, and opens the
/// storage sheet where the reader can switch between hidden app storage and a
/// visible folder without losing the media already downloaded.
class _HomeShortVideoThresholdTile extends StatelessWidget {
  const _HomeShortVideoThresholdTile();

  @override
  Widget build(BuildContext context) {
    final prefs = PrefService.of(context);
    final l10n = L10n.of(context);
    final hideShort = prefs.get<bool>(optionHomeHideShortVideos) ?? false;
    final stored =
        prefs.get<int>(optionHomeHideShortVideosMinutes) ??
        defaultHomeShortVideoMinutes;
    final minutes = stored.clamp(
      minHomeShortVideoMinutes,
      maxHomeShortVideoMinutes,
    );

    return ListTile(
      enabled: hideShort,
      title: Row(
        children: [
          Text(l10n.hide_videos_under),
          Expanded(
            child: Slider(
              value: minutes.toDouble(),
              min: minHomeShortVideoMinutes.toDouble(),
              max: maxHomeShortVideoMinutes.toDouble(),
              divisions: maxHomeShortVideoMinutes - minHomeShortVideoMinutes,
              label: l10n.video_minutes(minutes),
              onChanged: hideShort
                  ? (value) => prefs.set<int>(
                      optionHomeHideShortVideosMinutes,
                      value.round(),
                    )
                  : null,
            ),
          ),
          Text(l10n.video_minutes(minutes)),
        ],
      ),
      subtitle: Text(l10n.hide_videos_under_description),
    );
  }
}

class _LibraryFolderTile extends StatefulWidget {
  final BasePrefService prefs;

  const _LibraryFolderTile({required this.prefs});

  @override
  State<_LibraryFolderTile> createState() => _LibraryFolderTileState();
}

class _LibraryFolderTileState extends State<_LibraryFolderTile> {
  Future<void> _manage() async {
    await showLibraryStorageSheet(context, widget.prefs);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final model = LibraryModel(widget.prefs);
    final path = model.libraryPath;
    final hidden = model.isHidden;
    final l10n = L10n.of(context);

    final subtitle = path.isEmpty
        ? l10n.not_set
        : hidden
        ? '${l10n.library_storage_hidden} · ${model.isOnRemovableStorage ? l10n.library_volume_sd : l10n.library_volume_internal}'
        : '${l10n.library_storage_visible} · $path';

    return ListTile(
      leading: Icon(hidden ? Icons.shield_outlined : Icons.folder_outlined),
      title: Text(l10n.library),
      subtitle: Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailing: const Icon(Icons.chevron_right),
      onTap: _manage,
    );
  }
}

/// The Data section: what the app uses on disk (library + caches) with the
/// one-tap cache wipe. Downloaded library files are never touched.
class _StorageTiles extends StatefulWidget {
  final BasePrefService prefs;

  const _StorageTiles({required this.prefs});

  @override
  State<_StorageTiles> createState() => _StorageTilesState();
}

class _StorageTilesState extends State<_StorageTiles> {
  late Future<StorageBreakdown> _report = computeStorageBreakdown(widget.prefs);

  @override
  void initState() {
    super.initState();
    widget.prefs.addKeyListener(optionLibraryPath, _onLibraryPathChanged);
    widget.prefs.addKeyListener(optionVideoCacheLimitMb, _onCacheLimitChanged);
  }

  @override
  void dispose() {
    widget.prefs.removeKeyListener(optionLibraryPath, _onLibraryPathChanged);
    widget.prefs.removeKeyListener(
      optionVideoCacheLimitMb,
      _onCacheLimitChanged,
    );
    super.dispose();
  }

  void _onLibraryPathChanged() {
    if (mounted) _refresh();
  }

  void _onCacheLimitChanged() {
    unawaited(VideoCache().enforceLimit(widget.prefs));
    if (mounted) _refresh();
  }

  void _refresh() =>
      setState(() => _report = computeStorageBreakdown(widget.prefs));

  Future<void> _clearCache(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(L10n.of(dialogContext).are_you_sure),
        content: Text(L10n.of(dialogContext).clear_cache_description),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(L10n.of(dialogContext).cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(L10n.of(dialogContext).delete),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    await TimelineCache.clearAll();
    await VideoCache().clear();
    try {
      final thumbs = Directory(
        p.join((await getTemporaryDirectory()).path, 'thumbs'),
      );
      if (await thumbs.exists()) {
        await thumbs.delete(recursive: true);
      }
    } catch (_) {
      // Thumbnails regenerate on demand.
    }
    LibraryModel.clearThumbnailCache();
    clearMemoryImageCache();
    try {
      await clearDiskCachedImages();
    } catch (_) {
      // Image cache failures are harmless.
    }

    if (!context.mounted) return;
    _refresh();
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(L10n.of(context).cache_cleared)));
  }

  @override
  Widget build(BuildContext context) {
    final path = widget.prefs.get<String>(optionLibraryPath);
    final limitMb = widget.prefs.get<int>(optionVideoCacheLimitMb) ?? 1024;

    return FutureBuilder<StorageBreakdown>(
      future: _report,
      builder: (context, snapshot) {
        final report = snapshot.data;
        return Column(
          children: [
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: Text(L10n.of(context).library),
              subtitle: Text(
                path == null || path.isEmpty ? L10n.of(context).not_set : path,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: Text(
                report == null ? '…' : formatBytes(report.libraryBytes),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.smart_display_outlined),
              title: Text(L10n.of(context).cache_videos),
              subtitle: Text(
                report == null
                    ? '…'
                    : '${report.videoCount} · ${formatBytes(report.videoCacheBytes)} / $limitMb MB',
              ),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: Text(L10n.of(context).cache_other),
              trailing: Text(
                report == null ? '…' : formatBytes(report.otherCacheBytes),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.cleaning_services_outlined),
              title: Text(L10n.of(context).clear_cache),
              subtitle: Text(
                L10n.of(context).clear_cache_description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: Text(
                report == null ? '…' : formatBytes(report.cacheBytes),
              ),
              onTap: () => _clearCache(context),
            ),
          ],
        );
      },
    );
  }
}

class _SettingsSection extends StatelessWidget {
  final String title;
  final List<Widget> tiles;

  const _SettingsSection({required this.title, required this.tiles});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(0, 16, 0, 8),
          child: Text(
            title,
            style: theme.textTheme.labelMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        Card(
          shape: RoundedRectangleBorder(
            borderRadius: AppRadius.lgAll,
            side: BorderSide(
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.7),
            ),
          ),
          child: Column(children: tiles),
        ),
      ],
    );
  }
}
