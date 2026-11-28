import 'package:material_ui/material_ui.dart';
import 'package:pref/pref.dart';
import 'package:quax/client/client.dart';
import 'package:quax/constants.dart';
import 'package:quax/generated/l10n.dart';
import 'package:quax/likes/liked_tweet_model.dart';
import 'package:quax/ui/errors.dart';

/// Writes one local like/unlike and explains a false result.
///
/// Likes never leave the device, so both the post footer and the video feed
/// have to show the same "no account" and first-like notice. The caller keeps
/// its own in-flight flag: this helper only owns the mutation and its copy.
Future<bool> persistLocalLike(
  BuildContext context,
  TweetWithCard tweet,
  LikedTweetModel model, {
  required bool isLiked,
}) async {
  final id = tweet.idStr;
  if (id == null) return false;

  final saved = isLiked
      ? await model.unlikeTweet(id)
      : await model.likeTweet(id, tweet.user?.idStr, tweet.toJson());

  if (!context.mounted) return saved;

  if (!saved) {
    showSnackBar(
      context,
      icon: '🔑',
      message: L10n.of(context).no_account_available_message,
    );
    return false;
  }

  if (!isLiked) _maybeShowFirstLikeNotice(context);
  return true;
}

void _maybeShowFirstLikeNotice(BuildContext context) {
  final prefs = PrefService.of(context, listen: false);
  if (prefs.get<bool>(optionLikedFirstToastShown) ?? false) return;

  prefs.set(optionLikedFirstToastShown, true);
  showSnackBar(
    context,
    icon: '🔑',
    message: L10n.of(context).likes_stay_on_device_notice,
  );
}
