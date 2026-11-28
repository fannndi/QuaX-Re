import 'package:quax/client/client.dart';

/// The post a reader opened the video feed from. [initialMediaIndex] is the
/// media page they were looking at, so a multi-video post starts on the clip
/// they actually tapped instead of the first one.
class VideoFeedArguments {
  final TweetWithCard? initialTweet;
  final int initialMediaIndex;

  const VideoFeedArguments({this.initialTweet, this.initialMediaIndex = 0});
}
