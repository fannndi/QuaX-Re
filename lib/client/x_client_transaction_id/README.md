# x_client_transaction_id

Ported to Dart from [XClientTransaction](https://github.com/iSarabjitDhiman/XClientTransaction) by
iSarabjitDhiman. Many thanks to iSarabjitDhiman for his work!

Generates the `x-client-transaction-id` header required by X (Twitter) API requests from X's
`loading-x-anim` SVG and its animation indices. `lib/client/headers.dart` initializes and caches it
for authenticated requests.

## Verifying against live X

X reshapes its web frontend without notice, and a changed SVG can still derive a plausible-looking
id. Run:

```bash
dart run tool/check_indices.dart
```

It walks the live page, follows bounded static imports, recognizes hashed signing modules and
checks that the animation key/id derive (needs network; not part of `flutter test`). A live **404**
means the queryId or endpoint moved; a **403** means the queryId is fine and the animation key is
wrong.
