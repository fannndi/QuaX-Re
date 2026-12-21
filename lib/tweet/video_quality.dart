/// One selectable progressive MP4 variant; [label] is e.g. `720p`.
///
/// [bitrate] and [estimatedBytes] come from X's variant metadata (bitrate) and
/// the clip duration, so a download sheet can show what each rendition costs
/// before the exact size is known.
class TweetVideoQuality {
  final String url;
  final String label;
  final int? bitrate;
  final int? estimatedBytes;

  const TweetVideoQuality(
    this.url,
    this.label, {
    this.bitrate,
    this.estimatedBytes,
  });
}
