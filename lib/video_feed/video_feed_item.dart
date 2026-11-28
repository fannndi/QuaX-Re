import 'package:dart_twitter_api/twitter_api.dart';
import 'package:quax/client/client.dart';
import 'package:quax/tweet/video_metadata.dart';

/// One playable page of the vertical video feed.
///
/// A retweet resolves to its original: the video, author, caption, counts and
/// like target all belong to the post under the reader's thumb, not to the
/// account that reposted it.
class VideoFeedItem {
  final TweetWithCard tweet;
  final Media media;
  final int mediaIndex;
  final TweetVideoMetadata metadata;

  VideoFeedItem._({
    required this.tweet,
    required this.media,
    required this.mediaIndex,
  }) : metadata = TweetVideoMetadata.fromMedia(media);

  String get tweetId => tweet.idStr!;

  /// One page per post: a post with two videos must not appear twice when the
  /// search returns it again with the other video selected.
  String get key => tweetId;

  String get username => tweet.user!.screenName!;

  String get handle => '@$username';

  String get caption => tweet.noteText ?? tweet.fullText ?? tweet.text ?? '';

  /// The preferred media page when the reader tapped a specific clip, else the
  /// first playable video on the post. Returns null for photos, GIFs, posts
  /// without a author/id and videos whose variants cannot be played.
  static VideoFeedItem? fromTweet(
    TweetWithCard source, {
    int preferredMediaIndex = 0,
  }) {
    final tweet = source.retweetedStatusWithCard ?? source;
    if (tweet.isTombstone ?? false) return null;
    if (tweet.idStr == null || tweet.user?.screenName == null) return null;

    final media = tweet.extendedEntities?.media;
    if (media == null || media.isEmpty) return null;

    if (preferredMediaIndex >= 0 &&
        preferredMediaIndex < media.length &&
        _isPlayableVideo(media[preferredMediaIndex])) {
      return VideoFeedItem._(
        tweet: tweet,
        media: media[preferredMediaIndex],
        mediaIndex: preferredMediaIndex,
      );
    }

    for (var index = 0; index < media.length; index++) {
      if (_isPlayableVideo(media[index])) {
        return VideoFeedItem._(
          tweet: tweet,
          media: media[index],
          mediaIndex: index,
        );
      }
    }
    return null;
  }

  static bool _isPlayableVideo(Media media) {
    if (media.type != 'video' || media.mediaUrlHttps == null) return false;
    final variants = media.videoInfo?.variants;
    return variants?.any((variant) => variant.url != null) ?? false;
  }
}
