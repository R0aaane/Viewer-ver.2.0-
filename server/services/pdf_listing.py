"""Order and filter the PDF list the way the Web viewer shows it.

The viewer used to load every PDF and do this in the browser. The rules here
are the same ones, including what counts as unread and how ties are broken.
"""
from __future__ import annotations

import heapq
from collections.abc import Callable, Iterable
from dataclasses import dataclass
from typing import Any, Literal


SortMode = Literal["newest", "unread", "recentlyViewed"]
MyList = Literal[
    "recentlyAdded", "favorites", "unread", "bookmarks", "recentlyViewed", "rating"
]

# The viewer derives reading state from this many recent progress entries.
RECENT_ACTIVITY_LIMIT = 200
SERIES_SOURCE_LIMIT = 300
SHELF_LIMIT = 12


@dataclass(frozen=True, slots=True)
class ListedPdf:
    """Times are microseconds since the epoch."""

    media_id: str
    display_name: str
    modified_ms: int
    added: int
    stats_viewed: int | None
    stats_count: int
    read: int | None = None
    bookmarked: bool = False

    @property
    def is_unread(self) -> bool:
        return self.stats_count == 0 and self.read is None

    @property
    def view_count(self) -> int:
        return self.stats_count if self.read is None else max(1, self.stats_count)

    @property
    def order(self) -> tuple:
        """Modified date, then name in the browser's UTF-16 order, then ID."""
        name = self.display_name.lower().encode("utf-16-be", "surrogatepass")
        return (-self.modified_ms, name, self.media_id)


def _newest(pdf: ListedPdf) -> tuple:
    return (-pdf.added, *pdf.order)


def _recently_viewed(pdf: ListedPdf) -> tuple:
    viewed = pdf.read if pdf.read is not None else pdf.stats_viewed
    return (viewed is None, -(viewed or 0), *_newest(pdf))


SORT_KEYS: dict[str, Callable[[ListedPdf], tuple]] = {
    "newest": _newest,
    "unread": lambda pdf: (not pdf.is_unread, *_newest(pdf)),
    "recentlyViewed": _recently_viewed,
}


def filter_my_list(
    pdfs: Iterable[ListedPdf],
    my_list: MyList,
    *,
    favorites: set[str],
    ratings: dict[str, int],
    rating: int | None,
) -> list[ListedPdf]:
    keep: dict[str, Callable[[ListedPdf], bool]] = {
        "recentlyAdded": lambda pdf: True,
        "favorites": lambda pdf: pdf.media_id in favorites,
        "unread": lambda pdf: pdf.is_unread,
        "bookmarks": lambda pdf: pdf.bookmarked,
        "recentlyViewed": lambda pdf: pdf.read is not None,
        "rating": lambda pdf: rating is not None and ratings.get(pdf.media_id) == rating,
    }
    return [pdf for pdf in pdfs if keep[my_list](pdf)]


def home_shelf_members(pdfs: list[ListedPdf], listed: set[str]) -> list[ListedPdf]:
    """Return every PDF that can appear on a home shelf, in library order.

    Shelves that show the top few contribute those few. Reading history and
    listed (favorites and rated PDFs) are returned whole, so the viewer can
    build each shelf, and shuffle, exactly as it did from the whole library.
    """

    def top(candidates: Iterable[ListedPdf], key: Callable[[ListedPdf], tuple]) -> list[ListedPdf]:
        return heapq.nsmallest(SHELF_LIMIT, candidates, key=key)

    def last_viewed(pdf: ListedPdf) -> int:
        viewed = pdf.stats_viewed if pdf.stats_viewed is not None else pdf.read
        return viewed or 0

    viewed = [pdf for pdf in pdfs if not pdf.is_unread]
    members = [
        *top(pdfs, _newest),
        *top((pdf for pdf in pdfs if pdf.is_unread), _newest),
        *top(viewed, lambda pdf: (-pdf.view_count, -last_viewed(pdf), *pdf.order)),
        *top(viewed, lambda pdf: (pdf.view_count, last_viewed(pdf), *pdf.order)),
        *(pdf for pdf in pdfs if pdf.read is not None or pdf.media_id in listed),
    ]
    return sorted(
        {pdf.media_id: pdf for pdf in members}.values(), key=lambda pdf: pdf.order
    )
