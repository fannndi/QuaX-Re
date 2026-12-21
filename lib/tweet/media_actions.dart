import 'package:dart_twitter_api/twitter_api.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quax/generated/l10n.dart';
import 'package:quax/downloads/saved_tweets.dart';
import 'package:quax/tweet/video_download_sheet.dart';
import 'package:quax/ui/errors.dart';
import 'package:quax/utils/downloads.dart';
import 'package:path/path.dart' as path;
import 'package:pref/pref.dart';

void showMediaActionsSheet(
  BuildContext context,
  Media item,
  String? username, {
  String? tweetId,
}) {
  final mediaUrl = downloadableMediaUri(item, tweetMedia: true);
  final savedContext = tweetId == null
      ? null
      : SavedMediaContext(tweetId: tweetId, username: username);
  if (mediaUrl == null) {
    // HLS-only clips have no progressive MP4; the old force-unwrap crashed the
    // long-press handler and the share sheet never opened.
    showSnackBar(
      context,
      icon: '🙊',
      message: L10n.of(context).download_media_no_url,
    );
    return;
  }
  final fileName = '$username-${path.basename(mediaUrl.path)}';
  final isVideoLike = item.type == 'video' || item.type == 'animated_gif';

  showModalBottomSheet(
    context: context,
    builder: (sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.download),
            title: Text(L10n.of(sheetContext).download),
            onTap: () {
              Navigator.pop(sheetContext);
              if (isVideoLike) {
                _downloadVideo(context, item, fileName, mediaUrl, savedContext);
              } else {
                downloadUriToPickedFile(
                  context,
                  mediaUrl,
                  fileName,
                  prefs: PrefService.of(context, listen: false),
                  savedContext: savedContext,
                );
              }
            },
          ),
          ListTile(
            leading: const Icon(Icons.share),
            title: Text(L10n.of(sheetContext).share),
            onTap: () {
              Navigator.pop(sheetContext);
              downloadAndShare(context, mediaUrl, fileName);
            },
          ),
        ],
      ),
    ),
  );
}

/// Video and GIF downloads ask for a file name and a rendition first: X ships
/// several MP4 qualities per clip, and the highest one is not always what the
/// reader wants to spend data on.
Future<void> _downloadVideo(
  BuildContext context,
  Media item,
  String fileName,
  Uri fallback,
  SavedMediaContext? savedContext,
) async {
  final choice = await showVideoDownloadSheet(
    context,
    defaultFileName: fileName,
    qualities: downloadOptionsForMedia(item),
    fallbackUrl: fallback.toString(),
  );
  if (choice == null || !context.mounted) return;
  await downloadUriToPickedFile(
    context,
    Uri.parse(choice.url),
    choice.fileName,
    prefs: PrefService.of(context, listen: false),
    savedContext: savedContext,
  );
}

/// The file URL worth saving: the best progressive MP4 for a video/GIF, or
/// the original photo for tweet media. Profile banners and avatars are already
/// direct URLs and must not receive the photo-only `:orig` suffix.
Uri? downloadableMediaUri(Media item, {required bool tweetMedia}) {
  final isVideoLike = item.type == 'video' || item.type == 'animated_gif';
  final url = isVideoLike ? largestVideoVariantUrl(item) : item.mediaUrlHttps;
  if (url == null || url.isEmpty) return null;
  return Uri.parse(isVideoLike || !tweetMedia ? url : '$url:orig');
}

/// The highest-bitrate MP4 variant of a tweet video or GIF — the one worth
/// keeping on disk (a GIF's variant is a silent MP4, which WhatsApp accepts).
String? largestVideoVariantUrl(Media item) {
  final variants = (item.videoInfo?.variants ?? const [])
      .where((v) => v.contentType?.contains('mp4') ?? false)
      .toList();
  variants.sort((a, b) => (b.bitrate ?? 0).compareTo(a.bitrate ?? 0));
  return variants.firstOrNull?.url;
}
