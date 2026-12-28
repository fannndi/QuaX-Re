# AGENTS.md

Guidance for AI coding agents working in this repository.

## Project overview

QuaX-Re is a personal fork of [QuaX](https://github.com/Teskann/QuaX) (itself forked from
Quacker/Fritter): a privacy-focused Flutter/Dart client for X (Twitter). Android only. No
trackers, everything local (SQLite `quax.db`), and reverse-engineered X API endpoints.

## Commands

The SDK is pinned in `.fvmrc` (Flutter 3.50.4, Dart 3.14.4) — use `fvm flutter` when fvm is
available, otherwise the same-version system `flutter`.

```bash
fvm flutter pub get
fvm dart run intl_utils:generate       # required after a fresh clone, and after ARB edits
fvm dart run flutter_launcher_icons
python3 l10n.py                        # sort the ARB; reports unused keys
python3 l10n.py --clean                # drops the unused keys

fvm flutter test                                            # the CI-grade check
fvm flutter analyze                                         # no issues: keep it there

# Build and install on a connected device, keeping app data:
fvm flutter build apk --profile --split-per-abi --target-platform android-arm64   # just this phone's ABI
adb install -r build/app/outputs/flutter-apk/app-arm64-v8a-profile.apk   # emulator: build without --target-platform, install app-x86_64-profile.apk
```

`--split-per-abi` matters: the fat APK ships all three ABIs (95 MB of native code) for a phone
that loads exactly one. The app is English-only on purpose: a single `lib/l10n/intl_en.arb`, no
language picker, and no in-app translation of posts.

The Android build pins AGP 9.3.1, Kotlin 2.4.20 and Gradle 9.5.0, with `compileSdk 37`,
`targetSdk 36` and `ndkVersion = "30.0.16248370"` in `android/app/build.gradle`.

`lib/generated/` is **not** in version control, so `intl_utils:generate` is not optional after a
clone — without it nothing compiles. `flutter install` uninstalls first and wipes the local
database (accounts, likes) — never use it. On Windows `generate_icons.py` cannot run (no native
cairo); generate the adaptive assets with `npx sharp-cli` + PIL as described in the last fork note
below.

No APK build runs without a keystore: `android/app/build.gradle` refuses an all-null release
signing config rather than letting AGP silently fall back to the debug key and claim the app id.
The check sits in the `release` block but Gradle configures **every** build type, so `debug` and
`profile` builds are gated too. Provide `android/key.properties` (gitignored) or the `KEY_PATH`/
`KEY_STORE_PASSWORD`/`KEY_PASSWORD`/`KEY_ALIAS` env vars once. The `profile` build type is
declared explicitly and signs with `signingConfigs.release`, but is **not minified**: under AGP 9.x
(currently 9.3.1) Flutter plugin subproject classes are not fed into R8 for a custom build type, so
minifying `profile` produced an APK whose `GeneratedPluginRegistrant` registered no plugins.
`--release` is
the minified build that exercises the R8 rules in `proguard-rules.pro` — media3, the
WorkManager/Room `WorkDatabase_Impl` (its reflective `<init>()` is otherwise stripped, crashing
`androidx.startup` before Flutter starts), webview JS bridges and the plugin registrant. A missing
keep rule is invisible in debug and profile and only bites in release, so always smoke-test a
release APK on a device before shipping.

## Architecture

### State management

All state lives in **flutter_triple** `Store<T>` objects (`*_model.dart` per feature, async work
through `execute()`). Widgets observe stores via `ScopedBuilder` / `TripleBuilder`. Do not use
`setState` or `ChangeNotifier` for app state — the Store pattern is the convention.

Three `ChangeNotifier`s are the documented exception, and all three are *scoped* state observed
through a `ChangeNotifierProvider` rather than app state: `TweetContextState` (the per-screen
sensitive-content reveal), `GifPlaybackGate` (which of the media grid's GIFs may animate) and
`VideoContextState` (the mute toggle). They earn it by calling `notifyListeners`. A ChangeNotifier
that never notifies is dead weight — `XRegularAccount` extended one and was cut back to a plain
class when the audit found it never called it and nothing listened, while being constructed once
per request.

### Feature layout (`lib/`)

| Folder | Description |
|---|---|
| `app/` | App shell (`fritter_app.dart`), routing setup, theme, onboarding, privacy shield |
| `catcher/` | Shared exception types (`HttpException`, account errors) |
| `client/` | X API client wrappers, account selection/health, login webview, headers |
| `database/` | SQLite repository (`repository.dart` + `repository_constants.dart` + `repository_migrations_*.dart` parts) + entities |
| `downloads/` | Download queue (`downloads_model.dart` + ledger/queue/transfer parts), native notification bridge, connectivity watcher, video cache |
| `group/` | `GroupFeedShell` and `FeedRefreshController`: the app bar and refresh plumbing the home feed is wrapped in |
| `home/` | Home screen with the For You / Following feed, Home feed filters (`home_feed_filter.dart`) and refresh seen-id collection (`home_seen_ids.dart`) |
| `library/` | Media library with scan, thumbnails, external open and two storage modes (hidden app-private or visible) |
| `likes/` | Like tab: local likes, the account's likes, X bookmarks |
| `profile/` | Profile header, tabs and media grid |
| `search/` | Tweet and user search |
| `settings/` | The single-page settings screen, library storage sheet and encrypted account backup/restore |
| `tweet/` | Tweet cards, threads, media, video playback |
| `ui/`, `utils/` | Shared widgets, errors, dates, paging, caches, downloads |
| `video_feed/` | Full-screen vertical video feed: seed post, search/home paging, reel overlay and gestures |
| `l10n/` | The single English ARB source — the input to `intl_utils` |
| `generated/` | Auto-generated localization — never edit by hand, and not in git |

### API layer (`lib/client/`)

The API is **reverse-engineered**: endpoints, queryIds, tokens and headers change without notice.
Parse JSON defensively (`result["data"]?["text"] as String?`, never `result["data"]["text"]`).

**Verifying the header still works:** X reshapes their frontend without notice — the 2026 `x-web`
migration removed the named `ondemand.s`/`sign.o` chunk and broke every port of this algorithm
at once. Run `dart run tool/check_indices.dart`: it walks the live page, follows bounded static
imports, and recognizes hashed signing modules loaded through `import(path).then(m => m.default())`
by their indices content. It needs the network and is not part of `flutter test`.

GraphQL operation names, methods, query IDs and expected response roots are owned by
`lib/client/x_web_controller.dart` (re-exported by `lib/constants.dart` as `graphQlEndpoints`). The
client and `test/tool/endpoint_probe_test.dart` share that registry, and a parity test fails when an
operation is missing from the probe. Update IDs, HTTP method, variables, Relay provider variables and
feature flags together from a fresh capture; changing only the query ID is not enough.

**Endpoint freshness checker:** `XWebController` is the single place that changes when X ships a new
web bundle. On every app launch `main.dart` calls `restore()` (loads persisted overrides before the
first feed mounts) and then `refreshIfDue()` in the background: at most once every 12 hours it walks
`https://x.com/home` → the `entry-client` bundle → `startup-dynamic` → the `/home` route chunk,
extracts the persisted GraphQL `params` (`queryId` + Relay `providedVariables` keys), and updates the
managed For You / Following operations (`HomeTimeline`, `HomeLatestTimelineQuery`). Results are saved
under the `xweb.controller.v1` SharedPreferences key; a failed walk keeps the last known-good IDs. A
`NoWorkingAccountException` (including an all-account 404) in `_requestGraphql` forces one immediate
background refresh and retries the request once when a managed endpoint changed, so a rotated ID
self-heals without an app update. The parser accepts both the legacy `data.home.home_timeline_urt`
and newer `data.home.home_latest_timeline.home_timeline_urt` layouts.

Both Home timelines send the Relay provider variables from `XWebController.homeProvidedVariables()`
and switch to POST with `seenTweetIds` on refresh. `HomeLatestTimeline` uses operation
`HomeLatestTimelineQuery`; provider-variable keys newly discovered in a bundle default to `true` (the
curated defaults in the controller keep known flags off/on as captured). When adding another
operation to the checker, also update its variable contract in `client_operations.dart`,
`api_endpoint_registry_test.dart`, `request_policy_test.dart`, the probe cases and the fixture
contracts together. `test/client/x_web_controller_test.dart` covers the pure bundle parsers,
refresh/restore persistence and failed-refresh fallback.

Two things that check cannot tell you:

- **which** queryId rotated. A GraphQL path is version-pinned
  (`/i/api/graphql/<queryId>/<Operation>`), so one operation 404s while the rest keep working.
  `QUAX_LIVE=1 flutter test test/tool/endpoint_probe_test.dart` calls every operation and names the
  one that broke. It also catches the quieter failure: a 200 whose shape moved, which breaks the
  parser exactly as silently as a 404.
- whether the animation key is *right*. X reshaping the loading-x-anim SVG does not throw, it
  derives a different key that still produces a well-formed id — and the id's length is no signal,
  because it follows the hex digits the derivation happens to produce. Only a real request
  distinguishes them: **404** means the queryId moved, **403** means the key is wrong.

The probe is guest-only by default: only `UserByScreenName` is `guestCapable`, and the other
registered operations report as skips unless `QUAX_AUTHENTICATED=1` is also set
(`QUAX_LIVE=1 QUAX_AUTHENTICATED=1` uses a session from the app database). `tool/record/` is the
capture harness that records authenticated fixtures and response bodies.

`lib/client/client.dart` is the library container; `client_operations.dart` owns the read-only
`Twitter` facade, `client_transport.dart` owns `_QuackerTwitterClient` (request coalescing and the
account retry loop), and parsing lives in `client_parsing_{core,profiles,timelines,isolate}.dart`.
`_QuackerTwitterClient.fetch()` asks the pure `AccountSelector` (`account_selector.dart`) for a
healthy account and retries on another on error. Health signals: rate limits (429) are
per-endpoint and remembered in memory by `RateLimitTracker`; rejected sessions (401) are
per-account, persisted by `recordAccountSuccess`/`recordAuthFailure` in
`client_account_write.dart` (account state, health, import/export, session and active-account logic
are split across the `client_account_*.dart` parts) and only influence ordering — the
selector always falls back to flagged accounts, so errors surface from real responses, not flags.
A 404 is treated as endpoint-level (a rotated queryId or deleted resource), never as an account
fault — so it neither flags nor cools down an account. Stored session headers are decrypted only
for the account actually tried, and a row whose header cannot be decrypted is shown as an expired
session instead of failing every read.
Network-level failures never taint account health (one retry after 1s). Dedicated error widgets in
`ui/errors.dart`: `RateLimitedException`, `NoWorkingAccountException`, `NoAccountAvailableException`
(guest request first). Anything else surfaces as `HttpException`; retry re-runs `fetch()`.

### Database (`lib/database/`)

`repository.dart` (with its `repository_constants.dart` and `repository_migrations_*.dart` parts)
is the only SQLite access point. Schema changes **must** go through `sqflite_migration_plan`
migrations — never ALTER tables outside one. Key entities: `LikedTweet`, `Account` (health
columns). The `saved_tweet` and `saved_tweet_folder` tables have no entity or model: they stay in
the schema only so an upgraded install never drops posts a previous build saved
(`repository_test.dart` pins this). The subscription/group tables are likewise retained for
upgrade compatibility only - no model or screen reads them.

Current schema version is in `Repository.migrate()` (`repository.dart`, `version: 34`); the test
`Should end at the newest schema version` pins it, so adding a step means bumping both.
Column names that appear in more than one file (the migration, the entity, the query) are
constants in `repository_constants.dart` — `in_feed` had three spellings across three files and
the wrong one worked, because SQLite compares identifiers case-insensitively.

Account session headers are encrypted at rest with an Android Keystore-backed AES-GCM key
(`lib/client/session_crypto.dart`). Legacy plaintext rows remain readable and are re-encrypted
with a compare-and-swap update when Keystore is available; this does not change the SQLite
schema. The portable account/likes vaults remain separately passphrase-protected.

A migration step that creates an index checks `sqlite_master` first: the migration tests
build synthetic databases at an earlier version containing only the tables that step needs,
and a bare `CREATE INDEX` on a table an earlier step was supposed to create fails the whole
migration.

### Navigation and localization

Routes are constants in `constants.dart`, registered in `fritter_app.dart`; x.com deep links are
parsed in `utils/urls.dart`. UI strings live in `lib/l10n/*.arb` and are reached through
`L10n.of(context)` — never hardcode UI text; regenerate after ARB edits.

## Coding style

- Functional patterns: immutable data, pure functions, `map`/`where`/`fold` over loops.
- Split responsibilities; avoid functions over ~30 lines (widget builders excepted).
- Anytime you are about to copy/paste code, stop and refactor instead.
- Go easy on comments: no obvious or redundant ones.

## Writing tests

Use the Should convention with a concise `reason` on every assertion that says what breaks when it
fails. Look at existing tests to mimic the style (`flutter test` runs everything; DB tests use
`sqflite_common_ffi`).

## Fork notes (deviations from upstream)

- Personal fork (fannndi/QuaX-Re); upstream CI/agent tooling (`.github/`, `.claude/`, `docs/`,
  `fastlane/`, release scripts) is removed on purpose. `master` tracks upstream for inspection.
- The Android application id is `com.fannndi.quaxre` (display name "QuaX-Re") so the fork and
  upstream QuaX can be installed side by side; the Kotlin namespace stays `com.teskann.quax`.
- Three navbar tabs, in this order: Download (queue / gallery) / Home (For You / Following,
  centered) / Like (local likes / profile likes / bookmarks). Settings is behind the gear
  in the home app bar; search shares that app bar. There is no notifications screen — the bell and
  the `notifications/` folder it lived in are gone, along with the subscription-group screens the
  old navbar reached (`c38b45c`) and the local subscription/group state layer. Do not look for
  them, and do not document them.
- The Following tab uses the `HomeLatestTimeline` registry entry (operation
  `HomeLatestTimelineQuery`, `getHomeLatestTimeline`); For You uses `HomeTimeline`. Both send the
  Relay provider variables the live web client requires and switch refresh to POST with up to 150
  on-screen `seenTweetIds` (`home_seen_ids.dart`); do not send `seenTweetIds` on cursor pages. Its
  queryId is community-tracked — on 404s update the operation name, queryId, variables and features
  together from a fresh capture or `tool/record/`.
- Home filters live in Settings > Posts (`optionHomeVideoOnly`,
  `optionHomeHideShortVideos`, `optionHomeHideShortVideosMinutes`; default 2 minutes, range 1–10).
  They apply only to the For You and Following feeds via `lib/home/home_feed_filter.dart`. `Video
  only` keeps posts with a native `video` attachment; `Hide short videos` drops videos shorter than
  the threshold and ignores GIFs (`animated_gif` is not a native video). The settings slider is a
  custom `ListTile` because `pref` 3.x's raw `PrefSlider` crashes on an `int`-typed `trailing`
  builder.
- Account switching is a hard reset, never a refresh: `accountsRevision` (bumped only by a real
  switch, `lib/client/client_account_active.dart`) makes both home feeds `TweetFeedController.reset()` — the
  chronological feed must not merge the new login's first page on top of the old one's posts — and
  a page still in flight is cancelled (`CursorPagingController.reset`), so two timelines can never
  mix. The in-memory `activeAccount` (id + handle) drives the app-bar avatar and the per-account
  scroll keys (`scroll.home.*.<accountId>`); re-picking the current account is a no-op.
- Saving was removed: the tweet footer has no bookmark, and there is no Saved tab, folder picker
  or "Manage folders" control. Likes are local; X bookmarks are read from the Bookmarks endpoint.
  Do not rebuild saving from the leftover `saved_tweet` schema.
- The UI is one monochrome design system: `lib/app/design_tokens.dart` owns the 4/8/12/16/24
  spacing scale, the closed radius family, control sizes and the Graphite palette, and
  `lib/app/theme.dart` builds every component from it. There is no dynamic wallpaper colour and no
  Material colour seed; the only non-gray role is the muted error colour, and media overlays keep
  their black/white scrims. Links are underlined `onSurface` text, not blue. The screen gutter is
  16, buttons are 44/48 high with a 12 radius, cards use 16, sheets/dialogs 24, feed media 12.
  Home/Likes/Downloads use a two-row app bar (identity row + tab/action row), posts are a divider
  list rather than cards, and gallery/profile/search grids are square 1:1 with 4dp gaps. Feed
  media clamps to 4:5–1.91:1 and stops at 60% of the viewport.
- The video feed (`lib/video_feed/`, `routeVideos`) opens from the Home app-bar Videos icon, a
  video's poster play button, or the inline fullscreen control. It seeds the tapped post, then pages
  `SearchTimeline` with `filter:videos`; if search is 404/rate-limited it falls back to the For You
  home timeline and keeps the rest of that cursor chain there (the failed search is remembered for
  the rest of the process). Only the active page mounts a player
  (adjacent pages are posters), the controller-pool key distinguishes reel/gif/inline-feed modes,
  media is contained rather than cropped, and long-press 2x uses `Listener` + `Timer` because the
  controls' gesture arena swallows a `GestureDetector` long press. The route forces Graphite dark;
  likes stay local.
- Scroll performance: text is measured once per card (and the spans handed to the text widget are
  memoised, which is what lets that measurement survive a rebuild), number formats are memoized,
  RTL is detected once per tile, pagination prefetches 8 items early, and the
  gallery decodes at tile width. Scroll offsets are written straight to `SharedPreferences` —
  through `PrefService.set()` they would notify `PrefService` (an `InheritedNotifier`) and rebuild
  every card on screen. Judge scroll smoothness on a profile/release build — debug is much slower.
- Fetching: timeline/profile/search/follows pages are decoded and parsed on a worker isolate
  (`parseChainsOnIsolate` / `parseOffThread` in `lib/client/client_parsing_isolate.dart`, with
  parsing shared out across `client_parsing_{core,profiles,timelines}.dart`), which also loads
  the English strings there because tombstones resolve a message while parsing; the app shares a single
  `http.Client` (`lib/client/http_client.dart`) so requests reuse the connection (the download
  worker keeps its own client so cancelling a transfer can close its socket); tweet lists paint a
  `lib/ui/skeletons.dart` placeholder on first load, while grids and the download queue still show a
  spinner.
- Downloads go to the library, which has two storage modes. `hidden` puts the media in
  `Android/data/<package>/files/.QuaXLibrary` on the chosen volume: other apps cannot reach that
  tree on Android 11+, the dot keeps it out of legacy file managers on Android 10, and uninstall
  deletes it (the storage sheet therefore offers Export). `visible` is the old picked folder with a
  `.nomedia` marker; file managers can still browse it, and the Download tab's `show_in_gallery`
  switch applies only there. Without a configured library folder downloads fall back to the system
  save dialog. A native foreground service owns progress and its notification actions;
  the queue is persisted (`downloads.json`), one transfer at a time, with pause/resume, Range
  resume, retries, space and integrity checks. No in-app player: gallery media opens in the system
  viewer through a FileProvider. Re-requesting media that is already queued or saved is
  deduplicated by exact URL (`DownloadsModel.duplicateOf`; for finished files the library ledger,
  not the bounded queue history, is the durable record) and a saved copy offers Open / Download
  again instead of a second file. Video and GIF downloads first open a sheet with an editable file
  name and X's MP4 renditions (resolution, bitrate, bitrate × duration size estimate refined by a
  HEAD probe). A Wi-Fi ↔ cellular switch is pushed by a native `ConnectivityManager` callback
  (`NetworkMonitor`): the running socket is aborted at once, its partial bytes stay for a Range
  resume, and the auto-resume budget resets so flapping networks do not leave the queue dead.
- A process death leaves a trace in `filesDir/crashes.log` (rotated at 256 KB, one backup, query
  strings stripped because X URLs carry the userId and search terms). Dart writes it from
  `runZonedGuarded`/`FlutterError.onError`, Kotlin from `Thread.setDefaultUncaughtExceptionHandler`;
  Settings > App info shows, copies and deletes it. Read that file before guessing why a download
  or a fetch ended the app.
- The download foreground service must be started *before* the socket opens and must survive the
  worker's 2–4 s retry pause: Android 12+ refuses a foreground start from the background, so a gap
  there leaves the retry in a cached process that the system may freeze or kill. `_drainQueue` owns
  that lifetime, not the per-status notification updates.
- The encrypted account/likes vault root is stored in `optionVaultRoot`, not derived from the
  library: a hidden library lives under `Android/data` and is erased on uninstall, while the vault
  must survive it. Migration pins the old `dirname(libraryPath)` once; a hidden setup on a new
  volume uses `<volume>/QuaX-Re`.
- Storage access is version-split: Android 10 and below run legacy external storage
  (`requestLegacyExternalStorage` plus the runtime WRITE permission, asked from the library flow and
  answered through `onRequestPermissionsResult`), Android 11+ uses all-files access
  (`MANAGE_EXTERNAL_STORAGE`). Hidden storage itself needs no permission; the grant covers a visible
  folder, exports and the shared-storage vault folder. `hasAllFilesAccess` reports whichever route
  the running Android uses; `openAppSettings` is the fallback for ROMs (MIUI) that stop showing the
  permission dialog.
- The X client is read-only: every request is a timeline/profile read, likes are local, and no
  mutation (favorites, follows, tweets, bookmark changes) is ever sent.
  `test/client/read_only_test.dart` guards the operation list and the network-layer allowlist.
  Operation contracts (`graphQlEndpoints` in `lib/constants.dart`) are refreshed from live
  captures when X rotates query IDs or shapes; response fixtures in `test/fixtures/`
  (`Bookmarks`, `Followers`, `Following`, `HomeTimeline`, `Likes`, `SearchTimeline`,
  `TweetDetail`, `UserByScreenName`, `UserTweets`) pin the shapes the parsers must keep reading.
  The Home parsers accept both the older direct `home.home_timeline_urt` layout and the newer
  `home.home_latest_timeline.home_timeline_urt` layout.

  That guard scans **all** of `lib/`, not three hand-listed files, and also asserts that HTTP calls
  and imports are only reached from the network-layer files allowlisted in
  `test/client/read_only_test.dart` (the `client.dart` library and its `client_operations.dart` /
  `client_transport.dart` / account parts, `http_client.dart`, `client_regular_account.dart`,
  `client_unauthenticated.dart`, `x_client_transaction_id/client_transaction.dart`,
  `utils/downloads.dart`, and the unauthenticated t.co resolver in `utils/urls.dart`; the test is
  the canonical list). A new call site anywhere else bypasses the account selector, the rate-limit
  tracker and the read-only guarantee at once, so it fails the test rather than shipping.
- Offline mode: `TimelineCache` stores a thread body (bounded to 30 days / 200 entries) so an
  already-read thread opens from disk, `NetworkStatus` (DNS probe) retries when the connection
  returns, and downloaded clips play from disk. There is no cached first page for the feeds
  themselves — a cold start shows `TweetListSkeleton` — so do not promise an instant feed paint.
- Settings is one page: General, Theme, Media, Tweets, Accessibility, Data, App info. The Tweets
  section includes the Home filters (Video only, Hide short videos, threshold slider). Account
  management is reached from the account sheet, which pushes `SettingsAccountFragment`; it is not
  a section of Settings. The Media section owns library storage/location, download Wi-Fi-only,
  video/image quality, autoplay/loop/mute, prefetch, background playback and cache limits; Data
  shows storage usage with a cache wipe that never touches library files; App info exposes the
  version, crash log and endpoint check.
- Responsiveness around the app: video pool + visibility-based playback, gallery search/sort/bulk
  actions, transfer badge, onboarding wizard gating first run.
- On Windows, generate the adaptive icon assets without `generate_icons.py`:
  `npx sharp-cli -i assets/icon.svg -o assets/icon-foreground-432x432.png resize 432`, then create
  `assets/icon-background.png` (solid #080808, 432x432) and `icon-monochrome-432x432.png`
  (foreground with alpha turned white) with PIL.
- Local Android build quirks (this machine): `sdkmanager` must run with Android Studio's JDK
  (`JAVA_HOME=…\Android Studio\jbr`), and `android/app/build.gradle` pins
  `ndkVersion = "30.0.16248370"`. The project currently uses AGP 9.3.1, Gradle 9.5.0, Kotlin
  2.4.20, `compileSdk 37` and `targetSdk 36`; keep `android/settings.gradle` and
  `android/gradle/wrapper/gradle-wrapper.properties` in sync when updating the toolchain.
