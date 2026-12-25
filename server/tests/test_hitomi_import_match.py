import os
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace

from fastapi import FastAPI
from fastapi.testclient import TestClient

from server.api.routes_search import router
from server.repositories.sqlite_store import SqliteStore
from server.services.auth_service import require_bearer_token
from server.services.hitomi_import_match import imported_gallery_ids, normalize_title
from server.services.metadata_store import MetadataStore


class HitomiImportMatchTest(unittest.TestCase):
    def matches(self, name, path='', title='作品'):
        return imported_gallery_ids([(12345, title)], [(name, path)]) == {12345}

    def test_matches_gallery_ids_in_filenames_and_original_paths(self) -> None:
        self.assertTrue(self.matches('作品 [12345].pdf'))
        self.assertTrue(self.matches('001.jpg', path=r'C:\hitomi\12345\001.jpg'))
        self.assertFalse(self.matches('other_123456.pdf'))
        self.assertFalse(self.matches('other_012345.pdf'))

    def test_matches_normalized_titles_without_treating_empty_titles_as_imported(self) -> None:
        self.assertTrue(self.matches('作品.pdf'))
        self.assertTrue(self.matches('My_Work.pdf', title='my-work'))
        self.assertFalse(self.matches('別作品.pdf'))
        self.assertFalse(self.matches('', title=''))

    def test_normalizes_names_like_the_browser(self) -> None:
        # Expected values were produced by the Dart implementation built as JavaScript.
        for value, expected in {
            'A / B.pdf': 'b',
            'dir/': 'dir',
            'Re:Zero': '',
            'http://x/y.z': 'y',
            '.hidden': '.hidden',
            '..': '..',
            'Vol.1 上': 'vol',
            '\u3000Ａ_-\u00a0b\ufeff.pdf': 'ａ b',
            r'C\D.pdf': r'c\d',
        }.items():
            with self.subTest(value=value):
                self.assertEqual(normalize_title(value), expected)


class ImportedHitomiRouteTest(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.db = SqliteStore(Path(directory.name) / 'test.sqlite')
        self.addCleanup(self.db.close)
        self.db.init_schema()
        app = FastAPI()
        app.include_router(router)
        app.state.metadata_store = MetadataStore(self.db)
        app.state.settings = SimpleNamespace(media_roots=[], auth_token='test')
        app.dependency_overrides[require_bearer_token] = lambda: None
        self.app = app
        self.client = TestClient(app)

    def insert(self, name, *, kind='pdf', deleted=0) -> None:
        path = os.path.join(r'C:\library', name)
        self.db.upsert_media_record({
            'media_id': path, 'folder_raw': r'C:\library', 'relative_hint': name,
            'display_name': name, 'full_path': path, 'normalized_full_path': path.casefold(),
            'kind': kind, 'mime_type': None, 'size_bytes': 1, 'modified_at': None,
            'modified_epoch_ms': None, 'etag': None, 'is_deleted': deleted,
        })

    def post(self, *items):
        return self.client.post('/hitomi/imported', json={
            'items': [{'galleryId': gallery_id, 'title': title} for gallery_id, title in items],
        })

    def test_reports_images_and_pdfs_but_not_deleted_media(self) -> None:
        self.insert('a [11].pdf')
        self.insert('b 22.jpg', kind='image')
        self.insert('c 33.pdf', deleted=1)
        self.insert('By_Title.pdf')
        response = self.post((11, 'x'), (22, 'y'), (33, 'z'), (44, 'by title'), (55, 'none'))
        self.assertEqual(response.json(), {'galleryIds': [11, 22, 44]})

    def test_rejects_invalid_or_oversized_requests(self) -> None:
        self.assertEqual(self.post((0, 'x')).status_code, 422)
        self.assertEqual(self.post(*((n, 'x') for n in range(1, 502))).status_code, 422)
        self.assertEqual(self.post().json(), {'galleryIds': []})

    def test_requires_authentication(self) -> None:
        self.assertIn(require_bearer_token, [d.dependency for d in router.dependencies])


if __name__ == '__main__':
    unittest.main()
