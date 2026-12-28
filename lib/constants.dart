import 'package:flutter/services.dart';
import 'package:quax/app/design_tokens.dart';

export 'package:quax/client/browser_fingerprint.dart';
export 'package:quax/client/x_web_controller.dart'
    show GraphQlEndpoint, graphQlEndpoints;

/// The one native bridge the fork owns. Every Dart call has to use this name;
/// a typo in one local copy only surfaced as a runtime MissingPluginException.
const quaxMethodChannel = MethodChannel('browser_resolver');

const optionDisableAnimations = 'accessibility.disable_animations';
const optionTextScaleFactor = 'accessibility.text_scale_factor';

const optionDisableScreenshots = 'disable_screenshots';

const optionHomeDefaultFeedTab = 'home.default_feed_tab';
const optionHomeVideoOnly = 'home.video_only';
const optionHomeHideShortVideos = 'home.hide_short_videos';
const optionHomeHideShortVideosMinutes = 'home.hide_short_videos_minutes';
const int minHomeShortVideoMinutes = 1;
const int maxHomeShortVideoMinutes = 10;
const int defaultHomeShortVideoMinutes = 2;

const optionImageQuality = 'media.size';
const optionMediaVideoQuality = 'media.video_quality';
const optionMediaDisableAutoload = 'media.disable_autoload';
const optionMediaQualitySplitMigrated = 'media.quality_split_migrated';
const optionMediaGridColumns = 'media.grid_columns';
const optionMediaDefaultMute = 'media.mute';
const optionMediaDefaultLoop = 'media.loop';
const optionMediaDefaultAutoPlay = 'media.auto_play';
const optionMediaBackgroundPlayback = 'media.allow_background_play';
const optionMediaAllowBackgroundPlayOtherApps =
    'media.allow_background_play.other_apps';
const optionMediaVideoPrefetchSeconds = 'media.video_prefetch_seconds';

// Hentoid-style hidden library: a picked folder (visible in file managers)
// holding downloaded media with a .nomedia marker so gallery apps ignore it.
const optionLibraryPath = 'library.path';
const optionLibraryVisibleInGallery = 'library.visibleInGallery';

// `hidden` stores the media inside the app-specific directory on the chosen
// volume (invisible to other apps on Android 11+), `visible` keeps the old
// user-picked folder.
const optionLibraryStorageMode = 'library.storageMode';
const libraryStorageHidden = 'hidden';
const libraryStorageVisible = 'visible';

// The shared-storage folder that holds QuaXAccount. It is stored separately
// from the library path because a hidden library lives under Android/data,
// which is deleted on uninstall, while the encrypted account backup exists to
// survive exactly that.
const optionVaultRoot = 'account.vaultRoot';

const optionLibrarySort = 'library.sort';
const optionLibraryFilter = 'library.filter';

// True when an account was added, re-signed in or removed after the last
// QuaXAccount vault write. The backup screen reads it once; nothing writes it
// on the hot path.
const optionAccountVaultDirty = 'account.vault_dirty';

// `count:max(liked_at)` at the last local-likes backup. The backup screen
// compares it with the live table instead of writing a preference on every tap
// on the heart.
const optionLikesVaultSnapshot = 'account.likes_vault_snapshot';
const optionAutoCacheVideos = 'cache.videos';
const optionAutoCacheWifiOnly = 'cache.wifiOnly';
const optionVideoCacheLimitMb = 'cache.limitMb';

// Manual downloads may wait for Wi-Fi: on a metered connection the queue
// holds the transfer instead of spending the data plan.
const optionDownloadWifiOnly = 'downloads.wifiOnly';

const optionOpenLinksInEmbeddedBrowser = 'open_links_in_embedded_browser';

const alwaysShowFullTweetContents = 'always_show_full_tweet_contents';

const optionThemeMode = 'theme.mode';
const optionThemeColor = 'theme.color';
const optionThemeTrueBlack = 'theme.true_black';
const optionShowNavigationLabels = 'theme.show_navigation_labels';
const optionUseAbsoluteTimestamp = "option.absolute_timestamp";

/// The monochrome palette. Graphite is a true neutral and the only palette;
/// the surface ladder and contrast are shared by every theme.
const themeColors = {'graphite': AppPalette.graphiteSeed};
const defaultThemeColor = 'graphite';

const optionTweetsHideSensitive = 'tweets.hide_sensitive';

const optionLikedFirstToastShown = 'saved.liked_first_toast_shown';

const optionNonConfirmationBiasMode = 'other.improve_non_confirmation_bias';

const String bearerToken =
    "Bearer AAAAAAAAAAAAAAAAAAAAANRILgAAAAAAnNwIzUejRCOuH5E6I8xnZz4puTs%3D1Zv7ttfk8LF81IUq16cHjhLTvJu4FA33AGWWjCpTnA";

// Account selection strategy: cooldowns and flagging thresholds.
const Duration rateLimitFallback = Duration(minutes: 15);
const Duration notFoundCooldown = Duration(hours: 6);

const shareLinkBase = 'https://x.com';

const routeHome = '/';
const routeProfile = '/profile';
const routeSearch = '/search';
const routeSettings = '/settings';
const routeStatus = '/status';
const routeVideos = '/videos';


