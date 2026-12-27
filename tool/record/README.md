# Recording X fixtures

> [!INFO]
> Helper to generate test data and get a reference for parsing.

Opens every link in `links.json` with Chrome and saves each GraphQL response to
`test/fixtures/<Operation>/`.

```bash
fvm dart run tool/record/capture.dart
```

## Steps

1. Run the command. Chrome opens with its own profile.
2. Log in when asked. Only the first run asks: the profile is kept in
   `tool/record/.chrome-profile/`. As this runs automatic page loadings, it's
   better to use a throwaway account.
3. Wait. Each page loads, scrolls four times, and every response is written.
4. Review the diff before committing.

## Adding a scenario

One entry in `links.json`:

```json
{ "url": "https://x.com/quax_tests/status/2095920289687150903",
  "description": "Two photos and two videos mixed" }
```

The description lands in the fixture under `scenario`, next to `sourceUrl`.

A profile URL triggers `UserByScreenName` and the profile timeline at once. The
profile views have their own URLs: `/`, `/all`, `/with_replies`, `/reposts`,
`/media`, plus `/highlights` and `?sort=popular`.

## What gets saved

Every GraphQL response, no filter: `queryId`, `features`, `variables`, status,
allow-listed headers, body. Fixtures the run did not reproduce are kept unless
`--prune` is passed explicitly. Pruning is also skipped when any page fails or
any scenario captures nothing.

The captured fixtures (`Bookmarks`, `Followers`, `Following`, `HomeTimeline`,
`Likes`, `SearchTimeline`, `TweetDetail`, `UserByScreenName`, `UserTweets`) are
the parser-shape regression suite. Refresh operation contracts (`queryId`,
method, operation name, variables and features in `lib/constants.dart` and
`lib/client/client_operations.dart`) from a fresh capture when X rotates them;
changing only the queryId is not enough. To check the live registry against X
without recapturing, run:

```bash
QUAX_LIVE=1 fvm flutter test test/tool/endpoint_probe_test.dart
```

## Focused capture

`mini_capture.dart` records **one** URL from an already-running Chrome on debug port 9222 and
writes every GraphQL response under `test/fixtures/<Operation>/` **without pruning**. Use it when a
full `capture.dart` run risks being rate-limited. Full captures also keep old fixtures unless run with
`--prune`:

```bash
fvm dart run tool/record/capture.dart --attach          # or start Chrome yourself on port 9222
fvm dart run tool/record/mini_capture.dart https://x.com/quax_tests/status/2095920289687150903
```

## Notes

- `tool/record/.chrome-profile/` is gitignored. It holds `auth_token` and `ct0`.
- Responses contain third-party accounts. Check before committing.
- Uses an installed Chrome, or `CHROME_PATH`, or downloads one.
- If X refuses the login, start Chrome yourself and attach to it:

  ```bash
  google-chrome --remote-debugging-port=9222 \
                --user-data-dir=$PWD/tool/record/.chrome-profile
  fvm dart run tool/record/capture.dart --attach
  ```
