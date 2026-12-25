from __future__ import annotations

import os
from typing import Literal

from fastapi import APIRouter, Depends, Request
from fastapi.responses import Response

from server.models.dto import (
    FolderChildrenResponse,
    FolderListResponse,
    HitomiImportedRequest,
    HitomiImportedResponse,
    HitomiSearchResponse,
    LibraryHomeResponse,
    LibraryPdfsRequest,
    LibraryPdfsResponse,
    SearchResponse,
)
from server.services.auth_service import require_bearer_token
from server.services.path_access import require_library_path
from server.services.metadata_store import SearchQuery
from server.services.url_download_service import UrlDownloadError
from server.core.errors import not_found


router = APIRouter(tags=["search"], dependencies=[Depends(require_bearer_token)])


def _normalize_path(raw: str) -> str:
    return os.path.normpath(raw).replace('/', '\\').casefold()


def _configured_media_roots(request: Request) -> list[str]:
    roots: list[str] = []
    seen: set[str] = set()
    for root in request.app.state.settings.media_roots:
        normalized_root = _normalize_path(root)
        if not normalized_root or normalized_root in seen:
            continue
        seen.add(normalized_root)
        roots.append(os.path.normpath(root))
    return roots


def _is_allowed_folder(folder_raw: str | None, roots: list[str]) -> bool:
    if folder_raw is None:
        return True

    normalized_folder = _normalize_path(folder_raw)
    for root in roots:
        normalized_root = _normalize_path(root)
        if normalized_folder == normalized_root:
            return True
        if normalized_folder.startswith(f"{normalized_root}\\"):
            return True
    return False


def _validate_requested_folder(request, folder_raw):
    if folder_raw is not None:
        require_library_path(request, folder_raw, allow_root=True)


@router.get("/search", response_model=SearchResponse)
def search_media(
    request: Request,
    q: str | None = None,
    artist: str | None = None,
    series: str | None = None,
    character: str | None = None,
    mediaType: str | None = None,
    kind: Literal["image", "pdf"] | None = None,
    name: str | None = None,
    partial: bool = False,
    includeTags: bool = False,
    folderRaw: str | None = None,
    limit: int = 50,
    offset: int = 0,
) -> SearchResponse:
    safe_limit = max(1, min(limit, 1000))
    safe_offset = max(0, offset)
    roots = _configured_media_roots(request)
    _validate_requested_folder(request, folderRaw)
    if not _is_allowed_folder(folderRaw, roots):
        return SearchResponse(items=[], total=0, limit=safe_limit, offset=safe_offset)
    items, total = request.app.state.metadata_store.search_media(
        SearchQuery(
            q=q,
            artist=artist,
            series=series,
            character=character,
            media_type=mediaType,
            kind=kind,
            name=name,
            partial=partial,
            include_tags=includeTags,
            folder_raw=folderRaw,
            limit=safe_limit,
            offset=safe_offset,
        )
    )
    return SearchResponse(items=items, total=total, limit=safe_limit, offset=safe_offset)


@router.post("/library/pdfs", response_model=LibraryPdfsResponse)
def list_library_pdfs(request: Request, payload: LibraryPdfsRequest) -> LibraryPdfsResponse:
    """One page of the Web viewer's PDF list, sorted and filtered by the host."""
    _validate_requested_folder(request, payload.folderRaw)
    if not _is_allowed_folder(payload.folderRaw, _configured_media_roots(request)):
        return LibraryPdfsResponse(items=[], total=0, offset=0, selected=[], seriesNames=[])
    return LibraryPdfsResponse(
        **request.app.state.metadata_store.list_library_pdfs(
            SearchQuery(
                q=payload.q,
                artist=payload.artist,
                series=payload.series,
                character=payload.character,
                name=payload.name,
                kind="pdf",
                folder_raw=payload.folderRaw,
                limit=payload.limit,
                offset=payload.offset,
            ),
            untagged=payload.untagged,
            sort=payload.sort,
            my_list=payload.myList,
            rating=payload.rating,
            tags=[(tag.category, tag.name) for tag in payload.tags],
            selected_ids=payload.selectedIds,
            include_series=payload.includeSeries,
        )
    )


@router.get("/library/home", response_model=LibraryHomeResponse)
def get_library_home(request: Request, folderRaw: str) -> LibraryHomeResponse:
    _validate_requested_folder(request, folderRaw)
    if not _is_allowed_folder(folderRaw, _configured_media_roots(request)):
        return LibraryHomeResponse(
            items=[], total=0, unreadCount=0, recentCount=0, seriesNames=[]
        )
    return LibraryHomeResponse(
        **request.app.state.metadata_store.get_library_home(folderRaw)
    )


@router.get("/hitomi/search", response_model=HitomiSearchResponse)
async def search_hitomi(
    request: Request,
    q: str,
    limit: int = 50,
    offset: int = 0,
) -> HitomiSearchResponse:
    safe_limit = max(1, min(limit, 100))
    safe_offset = max(0, offset)
    items, total = await request.app.state.url_download_service.search_hitomi_gallery_page(
        query=q,
        offset=safe_offset,
        limit=safe_limit,
    )
    return HitomiSearchResponse(
        items=items, total=total, limit=safe_limit, offset=safe_offset
    )


@router.post("/hitomi/imported", response_model=HitomiImportedResponse)
def list_imported_hitomi(
    request: Request,
    payload: HitomiImportedRequest,
) -> HitomiImportedResponse:
    found = request.app.state.metadata_store.list_imported_hitomi_ids(
        [(item.galleryId, item.title) for item in payload.items]
    )
    return HitomiImportedResponse(galleryIds=sorted(found))


@router.get("/hitomi/galleries/{gallery_id}/thumbnail")
async def get_hitomi_thumbnail(request: Request, gallery_id: int) -> Response:
    if gallery_id <= 0:
        raise not_found("Hitomi thumbnail was not found")
    try:
        payload, mime_type = await request.app.state.url_download_service.fetch_hitomi_thumbnail(
            gallery_id
        )
    except UrlDownloadError:
        raise not_found("Hitomi thumbnail was not found") from None
    return Response(
        content=payload,
        media_type=mime_type,
        headers={"Cache-Control": "private, max-age=86400"},
    )


@router.get("/untagged", response_model=SearchResponse)
def list_untagged(
    request: Request,
    folderRaw: str | None = None,
    limit: int = 50,
    offset: int = 0,
) -> SearchResponse:
    safe_limit = max(1, min(limit, 1000))
    safe_offset = max(0, offset)
    roots = _configured_media_roots(request)
    _validate_requested_folder(request, folderRaw)
    if not _is_allowed_folder(folderRaw, roots):
        return SearchResponse(items=[], total=0, limit=safe_limit, offset=safe_offset)
    items, total = request.app.state.metadata_store.list_untagged(
        folder_raw=folderRaw,
        limit=safe_limit,
        offset=safe_offset,
    )
    return SearchResponse(items=items, total=total, limit=safe_limit, offset=safe_offset)


@router.get("/folders", response_model=FolderListResponse)
def list_folders(request: Request) -> FolderListResponse:
    indexed_items = request.app.state.metadata_store.list_indexed_folders()
    indexed_by_raw = {
        _normalize_path(str(entry["folderRaw"])): entry for entry in indexed_items
    }

    items: list[dict[str, object | None]] = []
    for root in _configured_media_roots(request):
        entry = indexed_by_raw.get(_normalize_path(root))
        if entry is None:
            items.append(
                {
                    "folderRaw": root,
                    "displayName": os.path.basename(os.path.normpath(root)) or root,
                    "lastScannedAt": None,
                }
            )
        else:
            items.append(entry)

    return FolderListResponse(items=items)


@router.get("/folders/children", response_model=FolderChildrenResponse)
@router.get("/items", response_model=FolderChildrenResponse)
def list_folder_children(
    request: Request,
    folderRaw: str,
    limit: int = 100,
    offset: int = 0,
) -> FolderChildrenResponse:
    safe_limit = max(1, min(limit, 1000))
    safe_offset = max(0, offset)
    roots = _configured_media_roots(request)
    _validate_requested_folder(request, folderRaw)
    if not _is_allowed_folder(folderRaw, roots):
        return FolderChildrenResponse(
            items=[],
            total=0,
            limit=safe_limit,
            offset=safe_offset,
        )
    items, total = request.app.state.metadata_store.list_folder_children(
        folderRaw,
        limit=safe_limit,
        offset=safe_offset,
    )
    return FolderChildrenResponse(
        items=items,
        total=total,
        limit=safe_limit,
        offset=safe_offset,
    )
