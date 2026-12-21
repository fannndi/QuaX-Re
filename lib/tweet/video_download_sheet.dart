import 'dart:async';

import 'package:dart_twitter_api/twitter_api.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:quax/generated/l10n.dart';
import 'package:quax/tweet/video_metadata.dart';
import 'package:quax/tweet/video_quality.dart';
import 'package:quax/ui/errors.dart';
import 'package:quax/utils/downloads.dart';

/// The progressive MP4 renditions of a tweet's video or GIF, best first.
List<TweetVideoQuality> downloadOptionsForMedia(Media media) =>
    TweetVideoMetadata.mp4QualitiesFromVariants(
      media.videoInfo?.variants ?? const [],
      durationMillis: media.videoInfo?.durationMillis,
    );

/// What the download sheet hands back: the chosen rendition and file name.
class VideoDownloadChoice {
  final String url;
  final String fileName;

  const VideoDownloadChoice(this.url, this.fileName);
}

/// Asks for a file name and a rendition before queuing a video download.
/// [fallbackUrl] covers clips with no progressive MP4 (HLS-only broadcasts),
/// which can still be saved as a single unnamed-quality stream. Returns null
/// when the reader dismisses the sheet.
Future<VideoDownloadChoice?> showVideoDownloadSheet(
  BuildContext context, {
  required String defaultFileName,
  required List<TweetVideoQuality> qualities,
  String? fallbackUrl,
}) {
  final options = qualities.isNotEmpty
      ? qualities
      : fallbackUrl == null || fallbackUrl.isEmpty
      ? const <TweetVideoQuality>[]
      : [TweetVideoQuality(fallbackUrl, 'Default')];
  if (options.isEmpty) {
    showSnackBar(
      context,
      icon: '🙊',
      message: L10n.of(context).download_media_no_url,
    );
    return Future.value();
  }

  return showModalBottomSheet<VideoDownloadChoice>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _VideoDownloadSheet(
      defaultFileName: defaultFileName,
      options: options,
    ),
  );
}

/// File name the reader typed, made safe for the library:
/// - path separators and characters Android rejects become `_`,
/// - a missing extension gets [fallbackExtension],
/// - the 180-character cap keeps the media scanner from skipping the file.
/// Returns an empty string when nothing usable is left.
String sanitizedDownloadName(
  String raw, {
  required String fallbackExtension,
}) {
  var name = raw
      .trim()
      .replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ');
  if (name == '.' || name == '..') return '';

  final extension = p.extension(name);
  if (extension.isEmpty) name = '$name.$fallbackExtension';

  final ext = p.extension(name);
  if (name.length > 180) {
    name = '${name.substring(0, 180 - ext.length)}$ext';
  }
  return name;
}

/// Human-readable byte count, matching the MB unit of the download queue.
String formatDownloadSize(int bytes) {
  const mb = 1024 * 1024;
  if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  const kb = 1024;
  if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
  return '$bytes B';
}

class _VideoDownloadSheet extends StatefulWidget {
  final String defaultFileName;
  final List<TweetVideoQuality> options;

  const _VideoDownloadSheet({
    required this.defaultFileName,
    required this.options,
  });

  @override
  State<_VideoDownloadSheet> createState() => _VideoDownloadSheetState();
}

class _VideoDownloadSheetState extends State<_VideoDownloadSheet> {
  late final TextEditingController _name = TextEditingController(
    text: widget.defaultFileName,
  );
  final Map<String, int> _sizes = {};
  final Set<String> _unavailable = {};
  int _selected = 0;
  String? _nameError;

  @override
  void initState() {
    super.initState();
    unawaited(_loadSizes());
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _loadSizes() async {
    // Sequential on purpose: the best rendition (the default selection) is
    // probed first, so the row the reader is about to pick fills in first.
    for (final option in widget.options) {
      final size = await fetchRemoteSize(option.url);
      if (!mounted) return;
      setState(() {
        if (size == null) {
          _unavailable.add(option.url);
        } else {
          _sizes[option.url] = size;
        }
      });
    }
  }

  String _details(TweetVideoQuality option) {
    final parts = <String>[
      if (option.bitrate != null)
        '${(option.bitrate! / 1000000).toStringAsFixed(1)} Mbps',
    ];
    final size = _sizes[option.url];
    if (size != null) {
      parts.add(formatDownloadSize(size));
    } else if (option.estimatedBytes != null) {
      parts.add('≈ ${formatDownloadSize(option.estimatedBytes!)}');
    } else if (_unavailable.contains(option.url)) {
      parts.add(L10n.current.download_size_unknown);
    } else {
      parts.add('…');
    }
    return parts.join(' · ');
  }

  void _submit() {
    final name = sanitizedDownloadName(
      _name.text,
      fallbackExtension: 'mp4',
    );
    if (name.isEmpty) {
      setState(() => _nameError = L10n.current.download_file_name_required);
      return;
    }
    final option = widget.options[_selected];
    Navigator.pop(context, VideoDownloadChoice(option.url, name));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = L10n.of(context);
    final theme = Theme.of(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;

    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + keyboard),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.download_video_options,
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _name,
              decoration: InputDecoration(
                labelText: l10n.download_file_name,
                errorText: _nameError,
              ),
              onChanged: (_) {
                if (_nameError != null) setState(() => _nameError = null);
              },
            ),
            const SizedBox(height: 16),
            Text(l10n.quality, style: theme.textTheme.labelLarge),
            Flexible(
              child: SingleChildScrollView(
                child: RadioGroup<int>(
                  groupValue: _selected,
                  onChanged: (value) => setState(() => _selected = value!),
                  child: Column(
                    children: [
                      for (var i = 0; i < widget.options.length; i++)
                        RadioListTile<int>(
                          value: i,
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(widget.options[i].label),
                          subtitle: Text(_details(widget.options[i])),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(l10n.cancel),
                ),
                const SizedBox(width: 8),
                FilledButton(onPressed: _submit, child: Text(l10n.download)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
