"""The host's PDF list must match what the Web viewer used to compute itself.

The reference below repeats the old steps on the old answers: load every PDF
with the plain search and the 200 latest reading entries, then sort in the
browser. Entries that tie on all of its keys had no defined order.
"""
import functools
import random
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from types import SimpleNamespace

from fastapi import FastAPI
from fastapi.testclient import TestClient

from server.api.routes_search import router
from server.models.dto import ReadingProgressDto
from server.repositories.sqlite_store import SqliteStore
from server.services.auth_service import require_bearer_token
from server.services.metadata_store import MetadataStore

NOW = datetime.now(timezone.utc).replace(microsecond=0)
SORTS = ("newest", "unread", "recentlyViewed")
MY_LISTS = ("recentlyAdded", "favorites", "unread", "bookmarks", "recentlyViewed", "rating")


def _time(value: str | None) -> datetime | None:
    if not value:
        return None
    parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    return parsed if parsed.tzinfo else parsed.astimezone()


class _OldBrowser:
    def __init__(self, http: TestClient, store: MetadataStore, folder: str) -> None:
        self.http = http
        self.folder = folder
        self.reading = {
            row["mediaId"]: ReadingProgressDto(**row).model_dump(mode="json")
            for row in store.list_recent_reading_progress(limit=200)
        }
        self.favorites = set(store._db.list_favorite_media_ids())
        self.ratings = store._db.list_media_ratings()
        self.now = datetime.now(timezone.utc)

    def load(self, path="/search", **query) -> list[dict]:
        if path == "/search":
            query |= {"includeTags": "true", "kind": "pdf", "mediaType": "pdf"}
        items, offset = [], 0
        while True:
            response = self.http.get(
                path, params={"folderRaw": self.folder, "limit": 1000, "offset": offset, **query}
            )
            page = response.json()["items"]
            items += [item for item in page if item["kind"] == "pdf"]
            if len(page) < 1000:
                return items
            offset += len(page)

    def read_at(self, item):
        row = self.reading.get(item["mediaId"])
        return _time(row["lastReadAt"]) if row else None

    def views(self, item) -> int:
        count = (item["stats"] or {}).get("viewCount") or 0
        return max(1, count) if item["mediaId"] in self.reading else count

    def unread(self, item) -> bool:
        return self.views(item) == 0 and item["mediaId"] not in self.reading

    def added(self, item) -> datetime:
        return _time((item["stats"] or {}).get("addedAt")) or _time(item["modifiedAt"]) or self.now

    def last_viewed(self, item):
        return _time((item["stats"] or {}).get("lastViewedAt")) or self.read_at(item)

    def compare(self, sort: str):
        def by_date_then_name(a, b) -> int:
            left, right = (
                int(t.timestamp() * 1000) if (t := _time(i["modifiedAt"])) else 0 for i in (a, b)
            )
            if left != right:
                return -1 if left > right else 1
            left, right = (i["displayName"].lower().encode("utf-16-be") for i in (a, b))
            return (left > right) - (left < right)

        def newest(a, b) -> int:
            left, right = self.added(a), self.added(b)
            return by_date_then_name(a, b) if left == right else (-1 if left > right else 1)

        def unread(a, b) -> int:
            left, right = self.unread(a), self.unread(b)
            return newest(a, b) if left == right else (-1 if left else 1)

        def viewed(a, b) -> int:
            left, right = (self.read_at(i) or self.last_viewed(i) for i in (a, b))
            if left == right:
                return newest(a, b)
            if left is None or right is None:
                return 1 if left is None else -1
            return -1 if left > right else 1

        return {"newest": newest, "unread": unread, "recentlyViewed": viewed}[sort]

    def my_list(self, items, kind, rating):
        return [i for i in items if {
            "recentlyAdded": True,
            "favorites": i["mediaId"] in self.favorites,
            "unread": self.unread(i),
            "bookmarks": bool((self.reading.get(i["mediaId"]) or {}).get("isBookmarked")),
            "recentlyViewed": i["mediaId"] in self.reading,
            "rating": self.ratings.get(i["mediaId"]) == rating,
        }[kind]]


class LibraryListingTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        cls.folder = str(Path(temp.name) / "library")
        cls.db = SqliteStore(Path(temp.name) / "metadata.db")
        cls.addClassCleanup(cls.db.close)
        cls.db.init_schema()
        cls.store = MetadataStore(cls.db)
        app = FastAPI()
        app.include_router(router)
        app.dependency_overrides[require_bearer_token] = lambda: None
        app.state.metadata_store = cls.store
        app.state.settings = SimpleNamespace(media_roots=[cls.folder])
        cls.http = TestClient(app)
        rng = random.Random(7)
        names = ["b", "B", "a", "あ", "ア", "漢字", "😀", "\uff5e", "é", "Z 10", "z 2"]
        # Few distinct dates, so that every kind of tie occurs often.
        days = [NOW - timedelta(days=d) for d in (0, 1, 6, 8, 30, 400)]
        with cls.db._cursor() as cur:
            for n in range(1300):
                media_id = f"m{rng.random():.12f}"
                modified = rng.choice([None, *days])
                name = f"{rng.choice(names)}{rng.choice(['', ' x'])}.pdf"
                cur.execute(
                    "INSERT INTO media_records (media_id, folder_raw, relative_hint, display_name,"
                    " full_path, normalized_full_path, kind, mime_type, size_bytes, modified_at,"
                    " modified_epoch_ms, etag, is_deleted)"
                    " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)",
                    (
                        media_id, cls.folder, name, name, f"{cls.folder}\\{n}\\{name}",
                        f"{cls.folder}\\{n}\\{name}".casefold(), "image" if n % 50 == 0 else "pdf",
                        "application/pdf", 1, modified and modified.isoformat(), 1, None,
                        int(n % 60 == 0),
                    ),
                )
                if rng.random() < 0.9:  # the rest gets its stats on first listing
                    views = rng.choice([0, 0, 0, 1, 1, 2, 9])
                    cur.execute(
                        "INSERT INTO media_stats (media_id, added_at, last_viewed_at, view_count)"
                        " VALUES (?,?,?,?)",
                        (
                            media_id,
                            (rng.choice(days) + timedelta(microseconds=rng.choice([0, 0, 1]))).isoformat(),
                            rng.choice(days).isoformat() if views and rng.random() < 0.9 else None,
                            views,
                        ),
                    )
                if rng.random() < 0.25:  # more than the 200 entries the viewer looks at
                    read = (NOW - timedelta(minutes=n)).isoformat()
                    cur.execute(
                        "INSERT INTO reading_progress (media_id, current_page, total_pages,"
                        " progress, last_read_at, updated_at, is_bookmarked) VALUES (?,?,?,?,?,?,?)",
                        (media_id, 2, 9, 0.2, read, read, rng.choice([0, 1])),
                    )
                if rng.random() < 0.05:
                    cur.execute("INSERT INTO media_favorites VALUES (?,?)", (media_id, NOW.isoformat()))
                if rng.random() < 0.05:
                    cur.execute(
                        "INSERT INTO media_ratings (media_id, rating, updated_at) VALUES (?,?,?)",
                        (media_id, rng.choice([3, 4, 5]), NOW.isoformat()),
                    )
        items = _OldBrowser(cls.http, cls.store, cls.folder).load()
        for item in items:
            tags = [
                {"name": name, "category": category}
                for category, name, share in (
                    ("series", "作品A", 0.3), ("series", "Work B", 0.2),
                    ("artist", "someone", 0.3), ("character", "作品A", 0.1),
                )
                if rng.random() < share
            ]
            for tag in tags:
                cls.db.add_media_tag_link(
                    item["mediaId"], cls.store.ensure_exact_tag_id(
                        category=tag["category"], raw_name=tag["name"]
                    )
                )
        cls.old = _OldBrowser(cls.http, cls.store, cls.folder)
        cls.all = cls.old.load()


    def page(self, **body) -> dict:
        response = self.http.post("/library/pdfs", json={"folderRaw": self.folder, **body})
        self.assertEqual(response.status_code, 200, response.text)
        return response.json()

    def pages(self, limit=100, **body) -> list[dict]:
        items, total = [], 1
        while len(items) < total:
            page = self.page(limit=limit, offset=len(items), **body)
            total = page["total"]
            items += page["items"]
            if not total:
                break
        self.assertEqual(len(items), total)
        return items

    def assert_same_order(self, expected: list[dict], actual: list[dict], sort: str) -> None:
        self.assertCountEqual([i["mediaId"] for i in expected], [i["mediaId"] for i in actual])
        compare = self.old.compare(sort)
        for left, right in zip(sorted(expected, key=functools.cmp_to_key(compare)), actual):
            self.assertEqual(compare(left, right), 0, (left, right))

    def test_the_library_covers_the_special_cases(self) -> None:
        self.assertGreater(len(self.all), 1000)
        self.assertEqual(len(self.old.reading), 200)
        self.assertTrue(any(i["modifiedAt"] is None for i in self.all))
        self.assertTrue(any(self.old.unread(i) for i in self.all))
        self.assertTrue(any(
            self.old.views(i) and self.old.last_viewed(i) is None for i in self.all
        ))
        newest = self.old.compare("newest")
        ordered = sorted(self.all, key=functools.cmp_to_key(newest))
        self.assertTrue(any(newest(a, b) == 0 for a, b in zip(ordered, ordered[1:])))

    def test_joined_pages_have_the_old_order(self) -> None:
        for sort in SORTS:
            with self.subTest(sort):
                pages = self.pages(sort=sort)
                self.assert_same_order(self.all, pages, sort)
                self.assertEqual(
                    [i["mediaId"] for i in pages],
                    [i["mediaId"] for i in self.pages(sort=sort, limit=370)],
                )

    def test_items_carry_the_same_fields_as_the_search(self) -> None:
        by_id = {item["mediaId"]: item for item in self.all}
        for item in self.page(limit=50)["items"]:
            old = by_id[item["mediaId"]]
            for field in ("displayName", "folderRaw", "stats", "tags"):
                self.assertEqual(item[field], old[field])

    def test_search_words_and_tag_filters(self) -> None:
        def tagged(item, category, name):
            return any(
                t["category"] == category and t["name"].strip().lower() == name.lower()
                for t in item["tags"]
            )

        for query in ({"q": "作品A"}, {"series": "work b"}, {"artist": "someone"}, {"name": "a.pdf"}):
            for sort in SORTS:
                with self.subTest(query, sort=sort):
                    expected = self.old.load(**query)
                    self.assertTrue(expected)
                    self.assert_same_order(expected, self.pages(sort=sort, **query), sort)
        filters = [{"category": "series", "name": "WORK B"}, {"category": "artist", "name": "someone"}]
        self.assert_same_order(
            [i for i in self.all if all(tagged(i, f["category"], f["name"]) for f in filters)],
            self.pages(tags=filters), "newest",
        )
        # The same name in another category must not match.
        self.assert_same_order(
            [i for i in self.all if tagged(i, "character", "作品A")],
            self.pages(tags=[{"category": "character", "name": "作品A"}]), "newest",
        )
        self.assertEqual(self.page(q="どこにもない")["total"], 0)

    def test_untagged(self) -> None:
        expected = self.old.load("/untagged")
        self.assertTrue(expected)
        self.assert_same_order(expected, self.pages(untagged=True), "newest")

    def test_my_lists(self) -> None:
        for my_list in MY_LISTS:
            for sort in SORTS:
                with self.subTest(my_list, sort=sort):
                    expected = self.old.my_list(self.all, my_list, 4)
                    self.assertTrue(expected)
                    self.assert_same_order(
                        expected, self.pages(myList=my_list, rating=4, sort=sort), sort
                    )

    def test_an_offset_past_the_end_returns_the_last_page(self) -> None:
        total = len(self.all)
        page = self.page(limit=10, offset=total + 500)
        self.assertEqual(page["offset"], (total - 1) // 10 * 10)
        self.assertEqual(len(page["items"]), total - page["offset"])
        empty = self.page(q="どこにもない", offset=40)
        self.assertEqual((empty["offset"], empty["items"]), (0, []))

    def test_selection_is_found_on_any_page_but_only_inside_the_list(self) -> None:
        tagged = next(i for i in self.all if any(t["name"] == "Work B" for t in i["tags"]))
        other = next(i for i in self.all if not i["tags"])
        ids = [tagged["mediaId"], other["mediaId"], "gone"]
        self.assertCountEqual(
            [i["mediaId"] for i in self.page(limit=1, selectedIds=ids)["selected"]], ids[:2]
        )
        self.assertEqual(
            [i["mediaId"] for i in self.page(limit=1, series="Work B", selectedIds=ids)["selected"]],
            ids[:1],
        )

    def test_series_suggestions_come_from_the_first_300(self) -> None:
        for body in ({}, {"artist": "someone"}, {"sort": "unread"}):
            ordered = self.pages(**body)[:300]
            self.assertEqual(
                set(self.page(includeSeries=True, **body)["seriesNames"]),
                {t["name"] for i in ordered for t in i["tags"] if t["category"] == "series"},
            )
        self.assertEqual(self.page()["seriesNames"], [])

    def test_home_gives_the_same_shelves_and_totals_as_the_whole_library(self) -> None:
        response = self.http.get("/library/home", params={"folderRaw": self.folder})
        self.assertEqual(response.status_code, 200, response.text)
        home = response.json()
        old = self.old
        self.assertEqual(home["total"], len(self.all))
        self.assertEqual(home["unreadCount"], sum(map(old.unread, self.all)))
        cutoff = datetime.now(timezone.utc) - timedelta(days=7)
        self.assertEqual(home["recentCount"], sum(old.added(i) > cutoff for i in self.all))
        self.assertLess(len(home["items"]), 500)

        epoch = datetime(1970, 1, 1, tzinfo=timezone.utc)
        viewed = lambda i: (old.last_viewed(i) or epoch)
        shelves = {
            "recently added": (lambda i: True, lambda i: -old.added(i).timestamp()),
            "unread": (old.unread, lambda i: -old.added(i).timestamp()),
            "often": (
                lambda i: not old.unread(i), lambda i: (-old.views(i), -viewed(i).timestamp())
            ),
            "rarely": (lambda i: not old.unread(i), lambda i: (old.views(i), viewed(i).timestamp())),
        }
        for name, (keep, key) in shelves.items():
            with self.subTest(name):
                self.assertEqual(
                    sorted(map(key, filter(keep, home["items"])))[:12],
                    sorted(map(key, filter(keep, self.all)))[:12],
                )
        for my_list in ("favorites", "bookmarks", "recentlyViewed", "rating"):
            for rating in (3, 4, 5):
                self.assertCountEqual(
                    [i["mediaId"] for i in old.my_list(home["items"], my_list, rating)],
                    [i["mediaId"] for i in old.my_list(self.all, my_list, rating)],
                )

    def test_folders_outside_the_library_are_refused(self) -> None:
        for folder in ("", str(Path(self.folder).parent), "Z:\\elsewhere"):
            for response in (
                self.http.post("/library/pdfs", json={"folderRaw": folder}),
                self.http.get("/library/home", params={"folderRaw": folder}),
            ):
                self.assertFalse(response.json().get("items"))
                self.assertFalse(response.json().get("total"))


if __name__ == "__main__":
    unittest.main()
