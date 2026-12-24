import 'package:infinite_scroll_pagination/infinite_scroll_pagination.dart';

/// Carries an error together with its stack trace through
/// infinite_scroll_pagination.
///
/// The [PagingController] only stores the object thrown by `fetchPage`
/// (the stack trace is dropped) and *rethrows* anything that is not an
/// [Exception]. Our error widgets need both the error and its stack trace, so
/// `fetchPage` callbacks wrap failures in this type.
class PagingError implements Exception {
  final Object error;
  final StackTrace stackTrace;

  const PagingError(this.error, this.stackTrace);
}

/// Reads the [PagingError] stored on a paging [state], or `null` when the
/// stored error isn't one (so error widgets can still degrade gracefully).
PagingError? pagingErrorOf(PagingState state) {
  final error = state.error;
  return error is PagingError ? error : null;
}

/// One fetched page: the items to append and the cursor for the *next* page.
/// A `null` [nextCursor] ends pagination.
typedef CursorPage<C, T> = ({List<T> items, C? nextCursor});

/// A loader for a single page, given the cursor of the page to fetch
/// (`null` for the first page).
typedef CursorPageFetcher<C, T> = Future<CursorPage<C, T>> Function(C? cursor);

/// Bridges the app's cursor-paginated APIs onto infinite_scroll_pagination,
/// which drives fetching itself via `getNextPageKey`/`fetchPage`.
///
/// A `null` page key means "no more pages", so a nullable API cursor can't
/// double as the page key — we page with monotonic `int` keys and carry the
/// real cursor across fetches here. Each [CursorPageFetcher] returns its items
/// plus the next cursor (`null` ends pagination); errors are wrapped in
/// [PagingError] so the stack trace survives to the error widgets.
class CursorPagingController<C, T> {
  late final PagingController<int, T> pagingController;
  final CursorPageFetcher<C, T> _fetch;
  C? _nextCursor;
  bool _reachedEnd = false;
  // Identifies the current page chain: a fetch that finishes after a reset
  // (or after the first page was replaced) belongs to the previous chain and
  // must not hand its cursor to the next page.
  Object _epoch = Object();

  CursorPagingController(this._fetch) {
    pagingController = PagingController<int, T>(
      getNextPageKey: (state) {
        final keys = state.keys;
        if (keys.isEmpty) return 0;
        return _reachedEnd ? null : keys.last + 1;
      },
      fetchPage: _fetchPage,
    );
  }

  /// The flattened items fetched so far, or `null` before the first page loads.
  ///
  /// v6 makes the state's item list non-nullable (empty before the first
  /// fetch), while callers and tests still use `null` to mean "not loaded".
  List<T>? get items =>
      pagingController.value.hasFetched ? pagingController.value.items : null;

  /// Whether the current cursor chain has a next page.
  bool get hasMore => !_reachedEnd;

  Future<List<T>> _fetchPage(int pageKey) async {
    final epoch = _epoch;
    if (pageKey == 0) {
      _reachedEnd = false;
      _nextCursor = null;
    }
    try {
      final cursor = pageKey == 0 ? null : _nextCursor;
      final page = await _fetch(cursor);
      if (epoch == _epoch) _setNextCursor(page.nextCursor);
      return page.items;
    } catch (e, stackTrace) {
      throw PagingError(e, stackTrace);
    }
  }

  void _setNextCursor(C? next) {
    // One rule for every cursor feed: a missing, blank, `'0'` or non-advancing
    // cursor is the end. Profile, media and status feeds used to pass `''`
    // through as a real page and request it again.
    final ended = next == null ||
        next == _nextCursor ||
        (next is String && (next.isEmpty || next == '0'));
    _reachedEnd = ended;
    _nextCursor = ended ? null : next;
  }

  /// Replaces the first page's items in place and re-seeds the cursor, *without*
  /// resetting to the first-page spinner the way [PagingController.refresh]
  /// does — used by pull-to-refresh so existing items stay visible. A page
  /// still in flight belongs to the cursor chain being replaced, so it is
  /// cancelled before the new page lands.
  ///
  /// [keepCursor] is for a merged chronological refresh: the old tail is still
  /// on screen, so pagination must continue from the cursor it already had
  /// instead of re-walking the pages that were merged in.
  void replaceFirstPage(List<T> items, C? nextCursor, {bool keepCursor = false}) {
    _epoch = Object();
    pagingController.cancel();
    if (!keepCursor) {
      // A replaced first page starts a new cursor chain. Comparing its cursor
      // with the previous chain's would read the common "same bottom cursor"
      // (a refresh with no new posts) as "did not advance" and end pagination.
      _nextCursor = null;
      _setNextCursor(nextCursor);
    }
    pagingController.value = PagingState<int, T>(
      pages: [items],
      keys: const [0],
      hasNextPage: !_reachedEnd,
      error: null,
    );
  }

  /// Drops the loaded pages and every fetch still in flight, then reloads the
  /// first page (the paging layout asks for it as soon as it sees the reset
  /// state). Used when the data underneath the feed changed: the old items
  /// must go instead of being merged, and a late response for the previous
  /// source must never land in the new list.
  void reset() {
    _epoch = Object();
    pagingController.refresh();
  }

  /// Surfaces an error while keeping any already-loaded items visible.
  void setError(Object error, StackTrace stackTrace) {
    pagingController.value = pagingController.value.copyWith(error: PagingError(error, stackTrace));
  }

  void dispose() => pagingController.dispose();
}
