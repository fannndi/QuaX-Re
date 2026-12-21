import 'package:async_button_builder/async_button_builder.dart';
import 'package:dart_twitter_api/twitter_api.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quax/client/client.dart';
import 'package:quax/constants.dart';
import 'package:quax/generated/l10n.dart';
import 'package:quax/tweet/_photo.dart';
import 'package:quax/tweet/_video.dart';
import 'package:quax/tweet/media_actions.dart';
import 'package:quax/downloads/saved_tweets.dart';
import 'package:quax/tweet/video_download_sheet.dart';
import 'package:quax/utils/downloads.dart';
import 'package:quax/utils/image_decode.dart';
import 'package:quax/video_feed/video_feed_arguments.dart';
import 'package:path/path.dart' as path;
import 'package:pref/pref.dart';

class TweetMediaView extends StatefulWidget {
  final int initialIndex;
  final List<Media> media;
  final String username;
  final bool tweetMedia; // True if the media comes from a tweet
  final String? tweetId;

  const TweetMediaView({
    super.key,
    required this.initialIndex,
    required this.media,
    required this.username,
    this.tweetMedia = true,
    this.tweetId,
  });

  @override
  State<TweetMediaView> createState() => _TweetMediaViewState();
}

Media createMediaFromUrl(String? url) {
  Media media = Media();
  if (url != null) {
    media.url = url;
    media.mediaUrlHttps = url;
    media.displayUrl = url;
    media.expandedUrl = url;
    media.type = 'photo';
  }
  return media;
}

class _TweetMediaViewState extends State<TweetMediaView> {
  late Media _media;
  late int _index = widget.initialIndex;
  late final ExtendedPageController _pageController;

  @override
  void initState() {
    super.initState();

    _media = widget.media[widget.initialIndex];
    _pageController = ExtendedPageController(initialPage: widget.initialIndex);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Assigned, not re-declared: a second `var size` inside the if shadowed
    // this one and left it null, so the fullscreen view ignored the image
    // quality setting and always pulled the largest variant X has.
    String? size;
    final prefs = PrefService.of(context, listen: false);
    final downloadUri = downloadableMediaUri(
      _media,
      tweetMedia: widget.tweetMedia,
    );
    final downloadFileName = downloadUri == null
        ? null
        : '${widget.username}-${path.basename(downloadUri.path)}';
    if (widget.tweetMedia) {
      size = prefs.get(optionImageQuality);
      if (size == 'disabled') {
        // "Don't load media until I tap" has already been spent by opening the
        // viewer, so the panel still shows something.
        size = 'medium';
      }
    }

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
        systemNavigationBarColor: Colors.black,
        systemNavigationBarIconBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          centerTitle: true,
          systemOverlayStyle: SystemUiOverlayStyle.light,
          title: widget.media.length <= 1
              ? null
              : Text(
                  '${_index + 1} / ${widget.media.length}',
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                ),
          actions: [
            if (downloadUri != null && downloadFileName != null) ...[
              AsyncButtonBuilder(
                child: const Icon(Icons.download),
                builder: (context, child, callback, buttonState) {
                  return IconButton(onPressed: callback, icon: child);
                },
                onPressed: () async {
                  await _downloadCurrent(
                    context,
                    downloadUri,
                    downloadFileName,
                    prefs,
                  );
                },
              ),
              AsyncButtonBuilder(
                showSuccess: false,
                builder: (context, child, callback, buttonState) {
                  return IconButton(onPressed: callback, icon: child);
                },
                onPressed: () async {
                  await downloadAndShare(
                    context,
                    downloadUri,
                    downloadFileName,
                  );
                },
                child: const Icon(Icons.share),
              ),
            ],
          ],
        ),
        body: ExtendedImageGesturePageView.builder(
          scrollDirection: Axis.horizontal,
          itemCount: widget.media.length,
          itemBuilder: (BuildContext context, int index) {
            var item = widget.media[index];

            return TweetMediaThing(
              item: item,
              username: widget.username,
              size: size,
              pullToClose: true,
              inPageView: true,
              tweetId: widget.tweetId,
              mediaIndex: index,
            );
          },
          controller: _pageController,
          onPageChanged: (index) => setState(() {
            _index = index;
            _media = widget.media[index];
          }),
        ),
      ),
    );
  }

  /// The viewer's download action: videos get the name/quality sheet, photos
  /// keep the direct save.
  Future<void> _downloadCurrent(
    BuildContext context,
    Uri uri,
    String fileName,
    BasePrefService prefs,
  ) async {
    final isVideoLike =
        _media.type == 'video' || _media.type == 'animated_gif';
    final savedContext = widget.tweetId == null
        ? null
        : SavedMediaContext(
            tweetId: widget.tweetId!,
            username: widget.username,
          );
    if (!isVideoLike) {
      await downloadUriToPickedFile(
        context,
        uri,
        fileName,
        prefs: prefs,
        savedContext: savedContext,
      );
      return;
    }
    final choice = await showVideoDownloadSheet(
      context,
      defaultFileName: fileName,
      qualities: downloadOptionsForMedia(_media),
      fallbackUrl: uri.toString(),
    );
    if (choice == null || !context.mounted) return;
    await downloadUriToPickedFile(
      context,
      Uri.parse(choice.url),
      choice.fileName,
      prefs: prefs,
      savedContext: savedContext,
    );
  }
}

class TweetMediaThing extends StatelessWidget {
  final Media item;
  final String username;
  final String? size;
  final bool pullToClose;
  final bool inPageView;
  final String? tweetId;
  final TweetWithCard? tweet;
  final int mediaIndex;
  final double? aspectRatioOverride;

  const TweetMediaThing({
    super.key,
    required this.item,
    required this.username,
    required this.size,
    required this.pullToClose,
    required this.inPageView,
    this.tweetId,
    this.tweet,
    this.mediaIndex = 0,
    this.aspectRatioOverride,
  });

  @override
  Widget build(BuildContext context) {
    Widget media;
    if (item.type == 'animated_gif') {
      media = TweetVideo(
        key: ValueKey('${tweetId ?? username}:$mediaIndex:${item.type}'),
        metadata: TweetVideoMetadata.fromMedia(item),
        loop: true,
        username: username,
        alwaysPlay: true,
        disableControls: true,
        tweetId: tweetId,
        mediaIndex: mediaIndex,
        aspectRatioOverride: inPageView ? null : aspectRatioOverride,
      );
    } else if (item.type == 'video') {
      final tweet = this.tweet;
      media = TweetVideo(
        key: ValueKey('${tweetId ?? username}:$mediaIndex:${item.type}'),
        metadata: TweetVideoMetadata.fromMedia(item),
        loop: false,
        username: username,
        tweetId: tweetId,
        mediaIndex: mediaIndex,
        aspectRatioOverride: inPageView ? null : aspectRatioOverride,
        videoFeedArguments: tweet == null
            ? null
            : VideoFeedArguments(
                initialTweet: tweet,
                initialMediaIndex: mediaIndex,
              ),
      );
    } else if (item.type == 'photo') {
      media = TweetPhoto(
        size: size,
        uri: item.mediaUrlHttps!,
        fit: inPageView ? BoxFit.contain : BoxFit.cover,
        pullToClose: pullToClose,
        inPageView: inPageView,
        // The feed copy only ever shows at viewport width; the fullscreen
        // page keeps the full decode so zooming stays sharp.
        cacheWidth: inPageView
            ? null
            : decodeWidthFor(context, MediaQuery.sizeOf(context).width - 32),
      );
    } else {
      media = Text(L10n.of(context).unknown);
    }

    return media;
  }
}

/// Long-press actions for a single tweet-card media: download it under the
/// streamed progress dialog, or open the share sheet right away.
