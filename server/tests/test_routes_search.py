from types import SimpleNamespace
import unittest

from server.api.routes_search import list_folders, search_hitomi
from server.services.url_download_service import UrlDownloadService


class _RecordingMetadataStore:
    def __init__(self, indexed_folders: list[dict[str, object | None]]) -> None:
        self.indexed_folders = indexed_folders

    def list_indexed_folders(self) -> list[dict[str, object | None]]:
        return list(self.indexed_folders)


def _request(indexed_folders: list[dict[str, object | None]], media_roots: list[str]):
    return SimpleNamespace(
        app=SimpleNamespace(
            state=SimpleNamespace(
                metadata_store=_RecordingMetadataStore(indexed_folders),
                settings=SimpleNamespace(media_roots=media_roots),
            )
        )
    )


class SearchRoutesTest(unittest.TestCase):
    def test_list_folders_excludes_indexed_folders_outside_configured_roots(self) -> None:
        request = _request(
            indexed_folders=[
                {
                    'folderRaw': r'C:\library',
                    'displayName': 'Library',
                    'lastScannedAt': None,
                },
                {
                    'folderRaw': r'C:\extra',
                    'displayName': 'Extra',
                    'lastScannedAt': None,
                },
            ],
            media_roots=[r'C:\library', r'C:\empty-root'],
        )

        response = list_folders(request)

        self.assertEqual(
            [entry.folderRaw for entry in response.items],
            [r'C:\library', r'C:\empty-root'],
        )
        self.assertEqual(response.items[1].displayName, 'empty-root')


class HitomiSearchPaginationTest(unittest.IsolatedAsyncioTestCase):
    async def test_loads_only_requested_items_past_the_first_fifty(self) -> None:
        class RecordingSearch(UrlDownloadService):
            def _resolve_hitomi_search_gallery_ids(self, query: str) -> list[int]:
                return list(range(1, 64))

            def _fetch_hitomi_search_result(self, gallery_id: int) -> dict[str, object]:
                return {
                    'galleryId': gallery_id,
                    'title': f'Test {gallery_id}',
                    'galleryUrl': f'https://example.test/{gallery_id}',
                }

        request = SimpleNamespace(
            app=SimpleNamespace(state=SimpleNamespace(url_download_service=RecordingSearch()))
        )

        first = await search_hitomi(request, 'artist:example', limit=10)
        sixth = await search_hitomi(request, 'artist:example', limit=10, offset=50)
        last = await search_hitomi(request, 'artist:example', limit=10, offset=60)
        beyond = await search_hitomi(request, 'artist:example', limit=10, offset=70)

        self.assertEqual([item.galleryId for item in first.items], list(range(1, 11)))
        self.assertEqual([item.galleryId for item in sixth.items], list(range(51, 61)))
        self.assertEqual([item.galleryId for item in last.items], [61, 62, 63])
        self.assertEqual((last.total, last.limit, last.offset), (63, 10, 60))
        self.assertEqual((beyond.items, beyond.total), ([], 63))


if __name__ == '__main__':
    unittest.main()
