# QuaX-Re

A personal fork of [QuaX](https://github.com/Teskann/QuaX), a privacy-focused Flutter/Dart client
for X (Twitter). Android only.

Everything stays on the device: accounts and likes live in a local SQLite database, downloaded
media lives in the library (app-private or a visible folder), and session headers and backups are
encrypted at rest. The app talks to X through reverse-engineered, read-only API endpoints. There are
no trackers and no analytics.

QuaX itself is forked from [Quacker](https://github.com/TheHCJ/Quacker) and
[Fritter](https://github.com/jonjomckay/fritter). See [LICENSE](./LICENSE) and
[licenses/](./licenses) for attribution.

## Features

- Home feed with For You and Following timelines, plus Home filters in Settings > Posts: Video only
  and Hide short videos (1–10 minutes, default 2; GIFs are not treated as native videos)
- Full-screen vertical video feed opened from the Home app bar, a post's play button, or inline
  fullscreen controls
- Like tab: posts liked in the app, the account's likes and X bookmarks
- Tweet search (top / latest / media) and people search
- Download queue with pause/resume/cancel, Range resume, retries and retry after network switches,
  plus a media library with two storage modes: hidden app-private
  (`Android/data/<package>/files/.QuaXLibrary`) or a visible chosen folder marked with `.nomedia`;
  media opens through the system viewer
- Offline mode: cached threads, locally liked posts and downloaded clips play from disk
- Encrypted account session headers (Android Keystore AES-GCM) and passphrase-protected account/likes
  vaults with backup, restore and passphrase change
- Crash log viewer, copy and delete in Settings > App info (`filesDir/crashes.log`)
- Single-page settings: General, Theme, Media, Tweets (including Home filters), Accessibility, Data,
  App info; account management is reached from the account sheet
- English-only interface: a single locale (`intl_en.arb`) and no in-app translation of posts
- Read-only X client: timelines, profiles, search, likes and bookmarks are read; no mutations are
  ever sent
- First-run onboarding wizard

## Build

Prerequisites: FVM with the pinned Flutter SDK (3.50.4 / Dart 3.14.4 in `.fvmrc`), an Android SDK
with platform 37 and NDK 30 (`30.0.16248370`), and JDK 17+ (the JDK bundled with Android Studio
works). The project pins Android Gradle Plugin 9.3.1, Gradle 9.5.0 and Kotlin 2.4.20; the app uses
`compileSdk 37` and `targetSdk 36`.

Every Android build type is gated on release signing. Provide `android/key.properties` (gitignored)
with `storeFile`, `storePassword`, `keyAlias`, and `keyPassword`, or set `KEY_PATH`,
`KEY_STORE_PASSWORD`, `KEY_PASSWORD`, and `KEY_ALIAS` in the environment.

```bash
fvm flutter pub get
fvm dart run intl_utils:generate                            # required: lib/generated is not in git
fvm dart run flutter_launcher_icons

fvm flutter analyze                                         # must stay clean
fvm flutter test                                            # CI-grade check
fvm dart run tool/check_indices.dart                        # live transaction-ID discovery
QUAX_LIVE=1 fvm flutter test test/tool/endpoint_probe_test.dart  # guest probe; add QUAX_AUTHENTICATED=1 for stored-session operations
fvm flutter build apk --profile --split-per-abi --target-platform android-arm64   # one APK for this phone
```

`--split-per-abi` emits one APK per ABI instead of a fat one that ships all three;
`--target-platform android-arm64` narrows the build to this phone's ABI. Install
`app-arm64-v8a-profile.apk` — around 58 MB for this arm64 profile build.

`python3 l10n.py` sorts `lib/l10n/intl_en.arb` in place and reports keys the code no longer
references; `--clean` removes them. It writes the ARB, so run it before the final diff.

Install on a device without wiping its data:

```bash
adb install -r build/app/outputs/flutter-apk/app-arm64-v8a-profile.apk
```

If the installed app was signed with a different key, Android rejects `-r`; uninstall once first
(this erases local app data), then install. Do **not** use `flutter install`: it uninstalls first,
which deletes the local database (accounts, likes).

## Release smoke check

Profile builds do not run R8. Build a minified release with
`fvm flutter build apk --release --split-per-abi --target-platform android-arm64` (the release APK
is named `quax-v<version>_arm64-v8a.apk` by `android/app/build.gradle`), then verify on a device:

- login and account switching keep each account's local likes separate, and switching resets both
  Home feeds instead of mixing accounts;
- Home, Following, Search, TweetDetail, Likes, Bookmarks, follows, and profile media load;
- Home filters work in both For You and Following: Video only keeps native videos, Hide short videos
  uses the selected 1–10 minute threshold (default 2) and ignores GIFs, and both persist after
  restart;
- download start/pause/resume/cancel works after backgrounding and process death;
- fullscreen video download saves the clip, not its poster;
- hidden and visible libraries open media through the system viewer;
- vault backup, restore, and passphrase change work for both accounts and likes;
- the foreground service notification actions work with the Activity destroyed.

## Development

`AGENTS.md` documents the architecture, the conventions and the fork's deviations for anyone (or
any agent) working on the code.

## License

MIT, like the upstream projects. See [LICENSE](./LICENSE).
