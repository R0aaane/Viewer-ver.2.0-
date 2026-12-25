import tempfile
import unittest
from contextlib import closing, nullcontext
from pathlib import Path
from types import SimpleNamespace

from fastapi import FastAPI
from fastapi.testclient import TestClient
import pypdfium2 as pdfium

from server.api.routes_tags import router as tags_router
from server.repositories.sqlite_store import SqliteStore
from server.services.metadata_store import MetadataStore, SearchQuery, build_media_id
from server.services.pdf_edit_service import PdfEditService


class MetadataStoreTagSyncTest(unittest.TestCase):
    def setUp(self) -> None:
        self._temp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(self._temp_dir.cleanup)

        self.db_path = Path(self._temp_dir.name) / 'metadata.db'
        self.library_dir = Path(self._temp_dir.name) / 'library'
        self.library_dir.mkdir()

        self.sqlite = SqliteStore(self.db_path)
        self.addCleanup(self.sqlite.close)
        self.sqlite.init_schema()
        self.store = MetadataStore(self.sqlite)

        self.media_id_1 = self._insert_media('sample-1.jpg')
        self.media_id_2 = self._insert_media('sample-2.jpg')

    def _insert_media(self, file_name: str, *, kind: str = 'image') -> str:
        target = self.library_dir / file_name
        target.write_bytes(b'test')
        media_id = build_media_id(
            kind=kind,
            full_path=str(target),
            folder_raw=str(self.library_dir),
            display_name=file_name,
            size_bytes=4,
            modified_epoch_ms=1,
        )
        self.sqlite.upsert_media_record(
            {
                'media_id': media_id,
                'folder_raw': str(self.library_dir),
                'relative_hint': file_name,
                'display_name': file_name,
                'full_path': str(target),
                'normalized_full_path': str(target).replace('/', '\\').casefold(),
                'kind': kind,
                'mime_type': 'application/pdf' if kind == 'pdf' else 'image/jpeg',
                'size_bytes': 4,
                'modified_at': None,
                'modified_epoch_ms': 1,
                'etag': None,
                'is_deleted': 0,
            }
        )
        return media_id

    def _media_tags(self, media_id: str) -> set[tuple[str, str]]:
        return {
            (str(tag['category']), str(tag['name']))
            for tag in self.store.get_tags_for_media(media_id)
        }

    def _master_tags(self) -> set[tuple[str, str]]:
        return {
            (str(tag['category']), str(tag['name']))
            for tag in self.sqlite.list_tag_master()
        }

    def test_exact_kind_search_paginates_pdfs_and_includes_page_tags(self) -> None:
        first = self._insert_media('a.pdf', kind='pdf')
        second = self._insert_media('z.pdf', kind='pdf')
        self.store.add_tags_to_media(second, [{'category': 'series', 'name': 'Example'}])
        folder = str(self.library_dir)

        items, total = self.store.search_media(SearchQuery(
            media_type='pdf', kind='pdf', folder_raw=folder, limit=1, offset=1, include_tags=True,
        ))
        self.assertEqual(total, 2)
        self.assertEqual([item['mediaId'] for item in items], [second])
        self.assertEqual([tag['name'] for tag in items[0]['tags']], ['Example'])

        items, total = self.store.search_media(SearchQuery(kind='pdf', offset=2))
        self.assertEqual((items, total), ([], 2))
        items, total = self.store.search_media(SearchQuery(kind='pdf', name='a.pdf'))
        self.assertEqual((items[0]['mediaId'], total), (first, 1))

    def test_filtered_search_and_untagged_page_through_matches(self) -> None:
        tagged = self._insert_media('ÉCOLE 1.pdf', kind='pdf')
        second = self._insert_media('école 2.pdf', kind='pdf')
        self.store.add_tags_to_media(tagged, [
            {'category': 'artist', 'name': '作家A'},
            {'category': 'mediaType', 'name': 'image'},
        ])

        def ids(**query):
            items, total = self.store.search_media(SearchQuery(**query))
            return [item['mediaId'] for item in items], total

        self.assertEqual(set(ids(q='École')[0]), {tagged, second})
        self.assertEqual(ids(q='École', limit=1, offset=1)[1], 2)
        self.assertEqual(ids(q='École', offset=2), ([], 2))
        self.assertEqual(ids(q='作家', kind='pdf'), ([tagged], 1))
        self.assertEqual(ids(artist='作家'), ([], 0))
        self.assertEqual(ids(artist='作家', partial=True), ([tagged], 1))
        self.assertEqual(ids(artist=' '), ([], 0))
        self.assertEqual(ids(media_type='image')[1], 3)
        items, total = self.store.list_untagged(limit=1, offset=2)
        self.assertEqual((len(items), total), (1, 3))

    def test_host_pdf_range_bookmarks_are_shared_and_persistent(self) -> None:
        pdf_id = self._insert_media('sample.pdf', kind='pdf')
        original = self.library_dir / 'sample.pdf'
        with closing(pdfium.PdfDocument.new()) as document:
            for index in range(1, 21):
                document.new_page(200 + index, 300).close()
            document.save(original)
        original_bytes = original.read_bytes()
        app = FastAPI()
        app.include_router(tags_router)
        app.state.settings = SimpleNamespace(
            auth_token='test-token', media_roots=[self.library_dir],
            data_dir=Path(self._temp_dir.name),
        )
        app.state.metadata_store = self.store
        app.state.pdf_edit_service = PdfEditService(
            self.store, None, SimpleNamespace(pdf_mutation=lambda _: nullcontext()),
            app.state.settings,
        )
        headers = {'Authorization': 'Bearer test-token'}
        writer = TestClient(app, headers=headers)
        reader = TestClient(app, headers=headers)
        path = '/pdf-range-bookmarks'
        payload = {'mediaId': pdf_id, 'title': ' 見返す場面 ', 'firstPage': 6, 'lastPage': 18}

        self.assertEqual(TestClient(app).get(path).status_code, 401)
        for invalid in ({'title': ' '}, {'firstPage': 19}, {'firstPage': 0}):
            self.assertEqual(writer.post(path, json=payload | invalid).status_code, 422)
        self.assertEqual(
            writer.post(path, json=payload | {'mediaId': self.media_id_1}).status_code, 404
        )
        self.assertEqual(writer.post(path, json=payload | {'lastPage': 21}).status_code, 400)

        alias = str(self.library_dir / 'sample.pdf')
        self.assertEqual(writer.post(path, json=payload | {
            'mediaId': alias, 'identity': {'aliases': [alias]},
        }).status_code, 200)
        self.assertEqual(writer.post(path, json=payload).status_code, 200)
        self.assertEqual(writer.post(path, json=payload | {
            'title': '別の場面', 'firstPage': 4, 'lastPage': 4,
        }).status_code, 200)

        reopened = SqliteStore(self.db_path)
        self.addCleanup(reopened.close)
        reopened.init_schema()
        app.state.metadata_store = MetadataStore(reopened)
        items = reader.get(path).json()['items']
        self.assertEqual(len(items), 2)
        saved = items[1]
        self.assertEqual((saved['title'], saved['firstPage'], saved['lastPage']),
                         ('見返す場面', 6, 18))
        self.assertEqual(saved['media']['mediaId'], pdf_id)
        self.assertTrue(saved['hasCopy'])
        reopened.save_pdf_range_bookmark(pdf_id, '以前のブックマーク', 1, 2)
        legacy = next(item for item in reader.get(path).json()['items'] if not item['hasCopy'])
        legacy_pdf = reader.get(f"{path}/{legacy['id']}/pdf")
        self.assertEqual(legacy_pdf.status_code, 200)
        with closing(pdfium.PdfDocument(legacy_pdf.content)) as document:
            self.assertEqual(len(document), 2)
        self.assertTrue(next(
            item['hasCopy'] for item in reader.get(path).json()['items'] if item['id'] == legacy['id']
        ))
        self.assertEqual(original.read_bytes(), original_bytes)
        self.assertEqual(reader.get(f"{path}/{saved['id']}/thumbnail").headers['content-type'], 'image/png')
        reopened.remove_media_record(pdf_id)
        original.unlink()
        copied = reader.get(f"{path}/{saved['id']}/pdf")
        self.assertEqual(copied.headers['content-type'], 'application/pdf')
        with closing(pdfium.PdfDocument(copied.content)) as document:
            self.assertEqual(len(document), 13)
            with closing(document[0]) as first, closing(document[12]) as last:
                self.assertEqual((first.get_width(), last.get_width()), (206, 218))
        saved_after_delete = next(item for item in reader.get(path).json()['items'] if item['id'] == saved['id'])
        self.assertIsNone(saved_after_delete['media'])
        self.assertEqual(reader.get(f"{path}/{legacy['id']}/pdf").content, legacy_pdf.content)
        self.assertEqual(reader.delete(f"{path}/{saved['id']}").status_code, 200)
        self.assertEqual(reader.delete(f"{path}/{legacy['id']}").status_code, 200)
        self.assertEqual(len(writer.get(path).json()['items']), 1)
        self.assertEqual(writer.get('/favorites').json()['items'], [])

    def test_creates_new_tag_when_host_has_no_match(self) -> None:
        self.store.add_tags_to_media(
            self.media_id_1,
            [{'category': 'artist', 'name': 'Agua Larson'}],
        )

        self.assertEqual(
            self._media_tags(self.media_id_1),
            {('artist', 'Agua Larson')},
        )
        self.assertEqual(
            self._master_tags(),
            {('artist', 'Agua Larson')},
        )

    def test_does_not_reuse_partial_match(self) -> None:
        self.store.add_tags_to_media(
            self.media_id_1,
            [{'category': 'artist', 'name': 'Aqua'}],
        )

        self.store.add_tags_to_media(
            self.media_id_2,
            [{'category': 'artist', 'name': 'Agua Larson'}],
        )

        self.assertEqual(
            self._media_tags(self.media_id_2),
            {('artist', 'Agua Larson')},
        )
        self.assertEqual(
            self._master_tags(),
            {('artist', 'Aqua'), ('artist', 'Agua Larson')},
        )

    def test_does_not_reuse_same_name_from_different_category(self) -> None:
        self.store.add_tags_to_media(
            self.media_id_1,
            [{'category': 'free', 'name': 'Shared Name'}],
        )

        self.store.add_tags_to_media(
            self.media_id_2,
            [{'category': 'artist', 'name': 'Shared Name'}],
        )

        self.assertEqual(
            self._media_tags(self.media_id_2),
            {('artist', 'Shared Name')},
        )
        self.assertEqual(
            self._master_tags(),
            {('free', 'Shared Name'), ('artist', 'Shared Name')},
        )

    def test_stores_each_category_independently(self) -> None:
        self.store.add_tags_to_media(
            self.media_id_1,
            [
                {'category': 'artist', 'name': 'Agua Larson'},
                {'category': 'series', 'name': 'Summer Line'},
                {'category': 'character', 'name': 'Heroine X'},
                {'category': 'free', 'name': 'bonus'},
            ],
        )

        self.assertEqual(
            self._media_tags(self.media_id_1),
            {
                ('artist', 'Agua Larson'),
                ('series', 'Summer Line'),
                ('character', 'Heroine X'),
                ('free', 'bonus'),
            },
        )

    def test_ignores_blank_tags_after_trim(self) -> None:
        self.store.add_tags_to_media(
            self.media_id_1,
            [
                {'category': 'artist', 'name': '   '},
                {'category': 'free', 'name': ' bonus '},
                {'category': 'character', 'name': ''},
            ],
        )

        self.assertEqual(
            self._media_tags(self.media_id_1),
            {('free', 'bonus')},
        )
        self.assertEqual(
            self._master_tags(),
            {('free', 'bonus')},
        )

    def test_delete_tag_master_removes_links_from_all_media(self) -> None:
        self.store.add_tags_to_media(
            self.media_id_1,
            [{'category': 'artist', 'name': 'Artist A'}],
        )
        self.store.add_tags_to_media(
            self.media_id_2,
            [{'category': 'artist', 'name': 'Artist A'}],
        )
        tag_id = self.sqlite.list_tag_master()[0]['tag_id']

        deleted = self.store.delete_tag_master(str(tag_id))

        self.assertEqual(deleted, 1)
        self.assertEqual(self._master_tags(), set())
        self.assertEqual(self._media_tags(self.media_id_1), set())
        self.assertEqual(self._media_tags(self.media_id_2), set())

    def test_merge_tag_master_relinks_media_and_removes_source(self) -> None:
        self.store.add_tags_to_media(
            self.media_id_1,
            [{'category': 'artist', 'name': 'Old Artist'}],
        )
        self.store.add_tags_to_media(
            self.media_id_2,
            [{'category': 'artist', 'name': 'New Artist'}],
        )
        source = next(
            row
            for row in self.sqlite.list_tag_master()
            if row['name'] == 'Old Artist'
        )

        result = self.store.merge_tag_master(
            tag_ids=[str(source['tag_id'])],
            category='artist',
            target_name='New Artist',
        )

        self.assertEqual(result['name'], 'New Artist')
        self.assertEqual(self._master_tags(), {('artist', 'New Artist')})
        self.assertEqual(self._media_tags(self.media_id_1), {('artist', 'New Artist')})
        self.assertEqual(self._media_tags(self.media_id_2), {('artist', 'New Artist')})

    def test_apply_delete_removes_folder_and_marks_descendants_deleted(self) -> None:
        folder = self.library_dir / 'artist-folder'
        folder.mkdir()
        nested = folder / 'nested.jpg'
        nested.write_bytes(b'test')
        media_id = build_media_id(
            kind='image',
            full_path=str(nested),
            folder_raw=str(folder),
            display_name='nested.jpg',
            size_bytes=4,
            modified_epoch_ms=1,
        )
        self.sqlite.upsert_media_record(
            {
                'media_id': media_id,
                'folder_raw': str(folder),
                'relative_hint': 'nested.jpg',
                'display_name': 'nested.jpg',
                'full_path': str(nested),
                'normalized_full_path': str(nested).replace('/', '\\').casefold(),
                'kind': 'image',
                'mime_type': 'image/jpeg',
                'size_bytes': 4,
                'modified_at': None,
                'modified_epoch_ms': 1,
                'etag': None,
                'is_deleted': 0,
            }
        )

        deleted = self.store.apply_delete(
            [{'path': str(folder)}],
            hard_delete=True,
        )

        self.assertEqual(deleted, 1)
        self.assertFalse(folder.exists())
        record = self.sqlite.get_media_record(media_id)
        self.assertIsNotNone(record)
        self.assertEqual(record['is_deleted'], 1)

    def test_apply_delete_removes_empty_folder_without_indexed_descendants(self) -> None:
        folder = self.library_dir / 'empty-folder'
        folder.mkdir()

        deleted = self.store.apply_delete(
            [{'path': str(folder)}],
            hard_delete=True,
        )

        self.assertEqual(deleted, 1)
        self.assertFalse(folder.exists())

    def test_apply_rename_renames_folder_and_updates_descendant_records(self) -> None:
        folder = self.library_dir / 'artist-folder'
        folder.mkdir()
        nested = folder / 'nested.jpg'
        nested.write_bytes(b'test')
        media_id = build_media_id(
            kind='image',
            full_path=str(nested),
            folder_raw=str(folder),
            display_name='nested.jpg',
            size_bytes=4,
            modified_epoch_ms=1,
        )
        self.sqlite.upsert_media_record(
            {
                'media_id': media_id,
                'folder_raw': str(folder),
                'relative_hint': 'nested.jpg',
                'display_name': 'nested.jpg',
                'full_path': str(nested),
                'normalized_full_path': str(nested).replace('/', '\\').casefold(),
                'kind': 'image',
                'mime_type': 'image/jpeg',
                'size_bytes': 4,
                'modified_at': None,
                'modified_epoch_ms': 1,
                'etag': None,
                'is_deleted': 0,
            }
        )

        renamed_folder = self.library_dir / 'artist-folder-renamed'
        result = self.store.apply_rename(
            old_media_id=None,
            new_media_id=None,
            old_path=str(folder),
            new_path=str(renamed_folder),
        )

        self.assertEqual(result['fullPath'], str(renamed_folder))
        self.assertFalse(folder.exists())
        self.assertTrue(renamed_folder.exists())
        self.assertIsNone(self.sqlite.get_media_record(media_id))
        updated = self.sqlite.get_media_record_by_path(str(renamed_folder / 'nested.jpg'))
        self.assertIsNotNone(updated)
        self.assertEqual(updated['folder_raw'], str(renamed_folder))

    def test_apply_rename_renames_unindexed_file(self) -> None:
        source = self.library_dir / 'unindexed.pdf'
        source.write_bytes(b'%PDF-1.4')
        renamed = self.library_dir / 'renamed.pdf'

        result = self.store.apply_rename(
            old_media_id=None,
            new_media_id=None,
            old_path=str(source),
            new_path=str(renamed),
        )

        self.assertEqual(result['fullPath'], str(renamed))
        self.assertFalse(source.exists())
        self.assertTrue(renamed.exists())

    def test_apply_rename_preserves_favorite_and_rating(self) -> None:
        self.store.set_media_favorite(self.media_id_1, True)
        self.store.set_media_rating(self.media_id_1, 5)
        source = self.library_dir / 'sample-1.jpg'
        renamed = self.library_dir / 'renamed.jpg'

        self.store.apply_rename(
            old_media_id=self.media_id_1,
            new_media_id=None,
            old_path=str(source),
            new_path=str(renamed),
        )

        updated = self.sqlite.get_media_record_by_path(str(renamed))
        self.assertIsNotNone(updated)
        updated_media_id = str(updated['media_id'])
        self.assertEqual(self.store.list_favorite_media_ids(), [updated_media_id])
        self.assertEqual(self.store.list_media_ratings(), {updated_media_id: 5})

    def test_organize_media_by_tags_uses_author_dir_for_single_artist(self) -> None:
        source = self.library_dir / "sample.pdf"
        source.write_bytes(b"author")
        source_media_id = build_media_id(
            kind="pdf",
            full_path=str(source),
            folder_raw=str(self.library_dir),
            display_name="sample.pdf",
            size_bytes=6,
            modified_epoch_ms=1,
        )
        self.sqlite.upsert_media_record(
            {
                "media_id": source_media_id,
                "folder_raw": str(self.library_dir),
                "relative_hint": "sample.pdf",
                "display_name": "sample.pdf",
                "full_path": str(source),
                "normalized_full_path": str(source).replace("/", "\\").casefold(),
                "kind": "pdf",
                "mime_type": "application/pdf",
                "size_bytes": 6,
                "modified_at": None,
                "modified_epoch_ms": 1,
                "etag": None,
                "is_deleted": 0,
            }
        )
        self.store.add_tags_to_media(
            source_media_id,
            [{"category": "artist", "name": "Todakenji"}],
        )

        moved = self.store.organize_media_by_tags(
            library_root=str(self.library_dir),
            media_ids=[source_media_id],
        )

        target = self.library_dir / "\u4f5c\u8005" / "Todakenji" / "sample.pdf"
        self.assertEqual(moved, {str(source): str(target)})
        self.assertTrue(target.exists())

    def test_organize_media_by_tags_moves_tagged_gif_file(self) -> None:
        source = self.library_dir / "animated.gif"
        source.write_bytes(b"GIF89a")
        source_media_id = build_media_id(
            kind="image",
            full_path=str(source),
            folder_raw=str(self.library_dir),
            display_name="animated.gif",
            size_bytes=6,
            modified_epoch_ms=1,
        )
        self.sqlite.upsert_media_record(
            {
                "media_id": source_media_id,
                "folder_raw": str(self.library_dir),
                "relative_hint": "animated.gif",
                "display_name": "animated.gif",
                "full_path": str(source),
                "normalized_full_path": str(source).replace("/", "\\").casefold(),
                "kind": "image",
                "mime_type": "image/gif",
                "size_bytes": 6,
                "modified_at": None,
                "modified_epoch_ms": 1,
                "etag": None,
                "is_deleted": 0,
            }
        )
        self.store.add_tags_to_media(
            source_media_id,
            [{"category": "artist", "name": "Gif Artist"}],
        )

        moved = self.store.organize_media_by_tags(
            library_root=str(self.library_dir),
            media_ids=[source_media_id],
        )

        target = self.library_dir / "作者" / "Gif Artist" / "animated.gif"
        self.assertEqual(moved, {str(source): str(target)})
        self.assertTrue(target.exists())

    def test_resolve_media_id_falls_back_to_identity_hints_after_move(self) -> None:
        source = self.library_dir / "identity-source.pdf"
        source.write_bytes(b"source")
        source_media_id = build_media_id(
            kind="pdf",
            full_path=str(source),
            folder_raw=str(self.library_dir),
            display_name="identity-source.pdf",
            size_bytes=6,
            modified_epoch_ms=1,
        )
        self.sqlite.upsert_media_record(
            {
                "media_id": source_media_id,
                "folder_raw": str(self.library_dir),
                "relative_hint": "identity-source.pdf",
                "display_name": "identity-source.pdf",
                "full_path": str(source),
                "normalized_full_path": str(source).replace("/", "\\").casefold(),
                "kind": "pdf",
                "mime_type": "application/pdf",
                "size_bytes": 6,
                "modified_at": None,
                "modified_epoch_ms": 1,
                "etag": None,
                "is_deleted": 0,
            }
        )

        moved_dir = self.library_dir / "作者" / "Resolved Artist"
        moved_path = moved_dir / "identity-source.pdf"
        self.store.apply_rename(
            old_media_id=source_media_id,
            new_media_id=None,
            old_path=str(source),
            new_path=str(moved_path),
        )

        resolved_media_id = self.store.resolve_media_id(
            source_media_id,
            identity={
                "aliases": [str(source)],
                "relativePathHint": "identity-source.pdf",
                "sizeBytes": 6,
                "modifiedEpochMs": 1,
            },
        )

        updated = self.sqlite.get_media_record_by_path(str(moved_path))
        self.assertIsNotNone(updated)
        self.assertEqual(resolved_media_id, str(updated["media_id"]))

    def test_organize_media_by_tags_migrates_legacy_author_dir(self) -> None:
        legacy_dir = self.library_dir / "作者別" / "Legacy Artist"
        legacy_dir.mkdir(parents=True)
        source = legacy_dir / "legacy.pdf"
        source.write_bytes(b"legacy")
        source_media_id = build_media_id(
            kind="pdf",
            full_path=str(source),
            folder_raw=str(legacy_dir),
            display_name="legacy.pdf",
            size_bytes=6,
            modified_epoch_ms=1,
        )
        self.sqlite.upsert_media_record(
            {
                "media_id": source_media_id,
                "folder_raw": str(legacy_dir),
                "relative_hint": "legacy.pdf",
                "display_name": "legacy.pdf",
                "full_path": str(source),
                "normalized_full_path": str(source).replace("/", "\\").casefold(),
                "kind": "pdf",
                "mime_type": "application/pdf",
                "size_bytes": 6,
                "modified_at": None,
                "modified_epoch_ms": 1,
                "etag": None,
                "is_deleted": 0,
            }
        )
        self.store.add_tags_to_media(
            source_media_id,
            [{"category": "artist", "name": "Legacy Artist"}],
        )

        moved = self.store.organize_media_by_tags(
            library_root=str(self.library_dir),
            media_ids=[source_media_id],
        )

        target = self.library_dir / "作者" / "Legacy Artist" / "legacy.pdf"
        self.assertEqual(moved, {str(source): str(target)})
        self.assertTrue(target.exists())
        self.assertFalse((self.library_dir / "作者別").exists())

    def test_organize_media_by_tags_uses_series_dir_for_multiple_artists(self) -> None:
        source = self.library_dir / "collab.pdf"
        source.write_bytes(b"collab")
        source_media_id = build_media_id(
            kind="pdf",
            full_path=str(source),
            folder_raw=str(self.library_dir),
            display_name="collab.pdf",
            size_bytes=6,
            modified_epoch_ms=1,
        )
        self.sqlite.upsert_media_record(
            {
                "media_id": source_media_id,
                "folder_raw": str(self.library_dir),
                "relative_hint": "collab.pdf",
                "display_name": "collab.pdf",
                "full_path": str(source),
                "normalized_full_path": str(source).replace("/", "\\").casefold(),
                "kind": "pdf",
                "mime_type": "application/pdf",
                "size_bytes": 6,
                "modified_at": None,
                "modified_epoch_ms": 1,
                "etag": None,
                "is_deleted": 0,
            }
        )
        self.store.add_tags_to_media(
            source_media_id,
            [
                {"category": "artist", "name": "Artist A"},
                {"category": "artist", "name": "Artist B"},
                {"category": "series", "name": "Original Series"},
            ],
        )

        moved = self.store.organize_media_by_tags(
            library_root=str(self.library_dir),
            media_ids=[source_media_id],
        )

        target = self.library_dir / "\u30b7\u30ea\u30fc\u30ba" / "Original Series" / "collab.pdf"
        self.assertEqual(moved, {str(source): str(target)})
        self.assertTrue(target.exists())
        self.assertFalse((self.library_dir / "\u4f5c\u8005").exists())

    def test_organize_media_by_tags_uses_series_dir_when_artist_missing(self) -> None:
        source = self.library_dir / "series-only.pdf"
        source.write_bytes(b"series")
        source_media_id = build_media_id(
            kind="pdf",
            full_path=str(source),
            folder_raw=str(self.library_dir),
            display_name="series-only.pdf",
            size_bytes=6,
            modified_epoch_ms=1,
        )
        self.sqlite.upsert_media_record(
            {
                "media_id": source_media_id,
                "folder_raw": str(self.library_dir),
                "relative_hint": "series-only.pdf",
                "display_name": "series-only.pdf",
                "full_path": str(source),
                "normalized_full_path": str(source).replace("/", "\\").casefold(),
                "kind": "pdf",
                "mime_type": "application/pdf",
                "size_bytes": 6,
                "modified_at": None,
                "modified_epoch_ms": 1,
                "etag": None,
                "is_deleted": 0,
            }
        )
        self.store.add_tags_to_media(
            source_media_id,
            [{"category": "series", "name": "Series Only"}],
        )

        moved = self.store.organize_media_by_tags(
            library_root=str(self.library_dir),
            media_ids=[source_media_id],
        )

        target = self.library_dir / "\u30b7\u30ea\u30fc\u30ba" / "Series Only" / "series-only.pdf"
        self.assertEqual(moved, {str(source): str(target)})
        self.assertTrue(target.exists())

    def test_organize_media_by_tags_uses_unknown_dir_when_multiple_artists_have_no_series(self) -> None:
        source = self.library_dir / "collab-no-series.pdf"
        source.write_bytes(b"unknown")
        source_media_id = build_media_id(
            kind="pdf",
            full_path=str(source),
            folder_raw=str(self.library_dir),
            display_name="collab-no-series.pdf",
            size_bytes=7,
            modified_epoch_ms=1,
        )
        self.sqlite.upsert_media_record(
            {
                "media_id": source_media_id,
                "folder_raw": str(self.library_dir),
                "relative_hint": "collab-no-series.pdf",
                "display_name": "collab-no-series.pdf",
                "full_path": str(source),
                "normalized_full_path": str(source).replace("/", "\\").casefold(),
                "kind": "pdf",
                "mime_type": "application/pdf",
                "size_bytes": 7,
                "modified_at": None,
                "modified_epoch_ms": 1,
                "etag": None,
                "is_deleted": 0,
            }
        )
        self.store.add_tags_to_media(
            source_media_id,
            [
                {"category": "artist", "name": "Artist A"},
                {"category": "artist", "name": "Artist B"},
            ],
        )

        moved = self.store.organize_media_by_tags(
            library_root=str(self.library_dir),
            media_ids=[source_media_id],
        )

        target = self.library_dir / "\u4e0d\u660e" / "collab-no-series.pdf"
        self.assertEqual(moved, {str(source): str(target)})
        self.assertTrue(target.exists())

    def test_organize_media_by_tags_uses_unknown_dir_when_artist_and_series_missing(self) -> None:
        source = self.library_dir / "unknown.pdf"
        source.write_bytes(b"none")
        source_media_id = build_media_id(
            kind="pdf",
            full_path=str(source),
            folder_raw=str(self.library_dir),
            display_name="unknown.pdf",
            size_bytes=4,
            modified_epoch_ms=1,
        )
        self.sqlite.upsert_media_record(
            {
                "media_id": source_media_id,
                "folder_raw": str(self.library_dir),
                "relative_hint": "unknown.pdf",
                "display_name": "unknown.pdf",
                "full_path": str(source),
                "normalized_full_path": str(source).replace("/", "\\").casefold(),
                "kind": "pdf",
                "mime_type": "application/pdf",
                "size_bytes": 4,
                "modified_at": None,
                "modified_epoch_ms": 1,
                "etag": None,
                "is_deleted": 0,
            }
        )

        moved = self.store.organize_media_by_tags(
            library_root=str(self.library_dir),
            media_ids=[source_media_id],
        )

        target = self.library_dir / "\u4e0d\u660e" / "unknown.pdf"
        self.assertEqual(moved, {str(source): str(target)})
        self.assertTrue(target.exists())

    def test_organize_media_by_tags_suffixes_duplicate_target_name(self) -> None:
        source = self.library_dir / 'sample.pdf'
        source.write_bytes(b'source')
        source_media_id = build_media_id(
            kind='pdf',
            full_path=str(source),
            folder_raw=str(self.library_dir),
            display_name='sample.pdf',
            size_bytes=6,
            modified_epoch_ms=1,
        )
        self.sqlite.upsert_media_record(
            {
                'media_id': source_media_id,
                'folder_raw': str(self.library_dir),
                'relative_hint': 'sample.pdf',
                'display_name': 'sample.pdf',
                'full_path': str(source),
                'normalized_full_path': str(source).replace('/', '\\').casefold(),
                'kind': 'pdf',
                'mime_type': 'application/pdf',
                'size_bytes': 6,
                'modified_at': None,
                'modified_epoch_ms': 1,
                'etag': None,
                'is_deleted': 0,
            }
        )
        self.store.add_tags_to_media(
            source_media_id,
            [{'category': 'artist', 'name': 'Conflict Artist'}],
        )

        conflict_dir = self.library_dir / '\u4f5c\u8005' / 'Conflict Artist'
        conflict_dir.mkdir(parents=True)
        conflict_path = conflict_dir / 'sample.pdf'
        conflict_path.write_bytes(b'other')

        moved = self.store.organize_media_by_tags(
            library_root=str(self.library_dir),
            media_ids=[source_media_id],
        )

        suffix_path = conflict_dir / 'sample (2).pdf'
        self.assertEqual(moved, {str(source): str(suffix_path)})
        self.assertFalse(source.exists())
        self.assertTrue(conflict_path.exists())
        self.assertTrue(suffix_path.exists())
        record = self.sqlite.get_media_record_by_path(str(suffix_path))
        self.assertIsNotNone(record)
        self.assertEqual(record['display_name'], 'sample (2).pdf')

    def test_organize_media_by_tags_removes_stale_target_record(self) -> None:
        source = self.library_dir / 'stale-source.gif'
        source.write_bytes(b'GIF89a')
        source_media_id = build_media_id(
            kind='image',
            full_path=str(source),
            folder_raw=str(self.library_dir),
            display_name='stale-source.gif',
            size_bytes=6,
            modified_epoch_ms=1,
        )
        self.sqlite.upsert_media_record(
            {
                'media_id': source_media_id,
                'folder_raw': str(self.library_dir),
                'relative_hint': 'stale-source.gif',
                'display_name': 'stale-source.gif',
                'full_path': str(source),
                'normalized_full_path': str(source).replace('/', '\\').casefold(),
                'kind': 'image',
                'mime_type': 'image/gif',
                'size_bytes': 6,
                'modified_at': None,
                'modified_epoch_ms': 1,
                'etag': None,
                'is_deleted': 0,
            }
        )
        self.store.add_tags_to_media(
            source_media_id,
            [{'category': 'artist', 'name': 'Stale Artist'}],
        )

        stale_target = self.library_dir / '作者' / 'Stale Artist' / 'stale-source.gif'
        stale_media_id = build_media_id(
            kind='image',
            full_path=str(stale_target),
            folder_raw=str(stale_target.parent),
            display_name='stale-source.gif',
            size_bytes=6,
            modified_epoch_ms=1,
        )
        self.sqlite.upsert_media_record(
            {
                'media_id': stale_media_id,
                'folder_raw': str(stale_target.parent),
                'relative_hint': 'stale-source.gif',
                'display_name': 'stale-source.gif',
                'full_path': str(stale_target),
                'normalized_full_path': str(stale_target).replace('/', '\\').casefold(),
                'kind': 'image',
                'mime_type': 'image/gif',
                'size_bytes': 6,
                'modified_at': None,
                'modified_epoch_ms': 1,
                'etag': None,
                'is_deleted': 1,
            }
        )

        moved = self.store.organize_media_by_tags(
            library_root=str(self.library_dir),
            media_ids=[source_media_id],
        )

        self.assertEqual(moved, {str(source): str(stale_target)})
        self.assertTrue(stale_target.exists())
        self.assertIsNone(self.sqlite.get_media_record(stale_media_id))

if __name__ == '__main__':
    unittest.main()







