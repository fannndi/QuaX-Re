import 'package:quax/client/client.dart';

/// Matches the size of the seen-tweet set x.com sends when it refreshes a home
/// timeline. More ids give X more signal to return genuinely new posts.
const int maxSeenTweetIds = 150;

/// Collects the ids already on screen, newest first, for the next home refresh.
/// The chronological feed used to omit these, so pulling to refresh returned the
/// same top posts; the ranked feed sent chain ids (a fraction of the posts).
List<String> seenTweetIdsFor(
  Iterable<TweetChain>? chains, {
  int limit = maxSeenTweetIds,
}) {
  if (chains == null) return const [];
  final ids = <String>{};
  for (final chain in chains) {
    for (final tweet in chain.tweets) {
      final id = tweet.idStr;
      if (id == null || id.isEmpty) continue;
      ids.add(id);
      if (ids.length >= limit) return ids.toList();
    }
  }
  return ids.toList();
}
