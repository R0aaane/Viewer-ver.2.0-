from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, Path, Request, Query
from fastapi.responses import Response
from contextlib import nullcontext

from server.models.dto import (
    AddItemTagsRequest,
    AddItemTagsResponse,
    DeleteItemTagsRequest,
    FavoriteListResponse,
    FavoriteMediaListResponse,
    ItemTagsResponse,
    MergeTagMasterRequest,
    PdfRangeBookmarksResponse,
    RatingListResponse,
    SavePdfRangeBookmarkRequest,
    SetFavoriteRequest,
    SetRatingRequest,
    TagListResponse,
)
from server.services.auth_service import require_bearer_token
from server.services.path_access import require_library_path


router = APIRouter(tags=["tags"], dependencies=[Depends(require_bearer_token)])


def _edit(request, media_id, identity, expected, operation, epoch=None):
    store = getattr(request.app.state, "sqlite_store", None)
    if store is None:
        result = operation()
        return AddItemTagsResponse(mediaId=result)
    resolved = request.app.state.metadata_store.resolve_media_id(media_id, identity=identity)
    with store.versioned_edit(resolved, expected, epoch):
        result = operation()
        return AddItemTagsResponse(mediaId=result, version=store.media_version(result), epoch=store.sync_epoch())


def _identity_from_query(request: Request) -> dict[str, object] | None:
    aliases = [
        value.strip()
        for key, value in sorted(request.query_params.items())
        if key.startswith("alias") and value.strip()
    ]

    size_bytes_raw = request.query_params.get("sizeBytes")
    modified_epoch_ms_raw = request.query_params.get("modifiedEpochMs")
    identity: dict[str, object] = {
        "aliases": aliases,
    }

    normalized_path = request.query_params.get("normalizedPath")
    if normalized_path:
        identity["normalizedPath"] = normalized_path

    relative_path_hint = request.query_params.get("relativePathHint")
    if relative_path_hint:
        identity["relativePathHint"] = relative_path_hint

    if size_bytes_raw:
        try:
            identity["sizeBytes"] = int(size_bytes_raw)
        except ValueError:
            pass

    if modified_epoch_ms_raw:
        try:
            identity["modifiedEpochMs"] = int(modified_epoch_ms_raw)
        except ValueError:
            pass

    return identity if any(identity.values()) else None


@router.get("/tags/master", response_model=TagListResponse)
def list_tag_master(
    request: Request,
    category: str | None = None,
    contains: str | None = None,
    limit: int = 200,
) -> TagListResponse:
    items = request.app.state.metadata_store.list_tag_master(
        category=category,
        contains=contains,
        limit=max(1, min(limit, 1000)),
    )
    return TagListResponse(items=items)


@router.get("/tags/item/{media_id}", response_model=ItemTagsResponse)
@router.get("/items/{media_id}/tags", response_model=ItemTagsResponse)
def get_tags_for_item(request: Request, media_id: str) -> ItemTagsResponse:
    identity = _identity_from_query(request)
    store = getattr(request.app.state, "sqlite_store", None)
    with store.versioned_edit(None, None) if store else nullcontext():
        resolved_media_id = request.app.state.metadata_store.resolve_media_id(media_id, identity=identity)
        items = request.app.state.metadata_store.get_tags_for_media(media_id, identity=identity)
        return ItemTagsResponse(mediaId=resolved_media_id, items=items,
                                version=store.media_version(resolved_media_id) if store else None,
                                epoch=store.sync_epoch() if store else None)


@router.get("/favorites", response_model=FavoriteListResponse)
def list_favorites(request: Request) -> FavoriteListResponse:
    return FavoriteListResponse(
        items=request.app.state.metadata_store.list_favorite_media_ids()
    )


@router.get("/favorites/media", response_model=FavoriteMediaListResponse)
def list_favorite_media(request: Request) -> FavoriteMediaListResponse:
    return FavoriteMediaListResponse(
        items=request.app.state.metadata_store.list_favorite_media_items()
    )


@router.put("/favorites/{media_id}", response_model=AddItemTagsResponse)
def set_favorite(
    request: Request,
    media_id: str,
    payload: SetFavoriteRequest,
) -> AddItemTagsResponse:
    identity = payload.identity.model_dump(exclude_none=True) if payload.identity else None
    return _edit(request, media_id, identity, payload.expectedVersion,
                 lambda: request.app.state.metadata_store.set_media_favorite(media_id, payload.isFavorite, identity=identity), payload.expectedEpoch)


@router.get("/pdf-range-bookmarks", response_model=PdfRangeBookmarksResponse)
def list_pdf_range_bookmarks(request: Request) -> PdfRangeBookmarksResponse:
    return PdfRangeBookmarksResponse(
        items=request.app.state.metadata_store.list_pdf_range_bookmarks()
    )


@router.post("/pdf-range-bookmarks")
def save_pdf_range_bookmark(request: Request, payload: SavePdfRangeBookmarkRequest):
    title = payload.title.strip()
    if not title or payload.firstPage > payload.lastPage:
        raise HTTPException(status_code=422, detail="Invalid PDF range bookmark")
    identity = payload.identity.model_dump(exclude_none=True) if payload.identity else None
    request.app.state.metadata_store.save_pdf_range_bookmark(
        payload.mediaId, title, payload.firstPage, payload.lastPage,
        identity=identity, copy_pdf=_range_pdf_copier(request),
    )
    return {"ok": True}


def _range_pdf_copier(request: Request):
    def copy(source, first, last):
        require_library_path(request, source)
        return request.app.state.pdf_edit_service.copy_range(source, first, last)
    return copy


@router.get("/pdf-range-bookmarks/{bookmark_id}/pdf")
@router.get("/pdf-range-bookmarks/{bookmark_id}/thumbnail")
def get_pdf_range_bookmark_asset(
    request: Request, bookmark_id: str = Path(pattern=r"^(?:[1-9][0-9]*|[0-9a-f]{64})$"),
):
    thumbnail = request.url.path.endswith("/thumbnail")
    asset = request.app.state.metadata_store.get_pdf_range_bookmark_asset(
        bookmark_id, thumbnail=thumbnail, copy_pdf=_range_pdf_copier(request),
    )
    return Response(asset, media_type="image/png" if thumbnail else "application/pdf")


@router.delete("/pdf-range-bookmarks/{bookmark_id}")
def remove_pdf_range_bookmark(
    request: Request, bookmark_id: str = Path(pattern=r"^(?:[1-9][0-9]*|[0-9a-f]{64})$"),
):
    request.app.state.metadata_store.remove_pdf_range_bookmark(bookmark_id)
    return {"ok": True}


@router.get("/ratings", response_model=RatingListResponse)
def list_ratings(request: Request) -> RatingListResponse:
    return RatingListResponse(items=request.app.state.metadata_store.list_media_ratings())


@router.get("/ratings/media", response_model=FavoriteMediaListResponse)
def list_rated_media(request: Request, rating: int = 5) -> FavoriteMediaListResponse:
    if rating not in (3, 4, 5):
        return FavoriteMediaListResponse(items=[])
    return FavoriteMediaListResponse(
        items=request.app.state.metadata_store.list_rated_media_items(rating)
    )


@router.put("/ratings/{media_id}", response_model=AddItemTagsResponse)
def set_rating(
    request: Request,
    media_id: str,
    payload: SetRatingRequest,
) -> AddItemTagsResponse:
    identity = payload.identity.model_dump(exclude_none=True) if payload.identity else None
    resolved_media_id = request.app.state.metadata_store.set_media_rating(
        media_id,
        payload.rating,
        identity=identity,
    )
    return AddItemTagsResponse(mediaId=resolved_media_id)


@router.delete("/tags/master/{tag_id}")
def delete_master_tag(request: Request, tag_id: str):
    deleted = request.app.state.metadata_store.delete_tag_master(tag_id)
    return {"ok": True, "message": f"deleted {deleted} tag(s)"}


@router.post("/tags/master/merge", response_model=TagListResponse)
def merge_tag_master(
    request: Request,
    payload: MergeTagMasterRequest,
) -> TagListResponse:
    item = request.app.state.metadata_store.merge_tag_master(
        tag_ids=payload.tagIds,
        category=payload.category,
        target_name=payload.targetName,
    )
    return TagListResponse(items=[item])


@router.post("/tags/item/{media_id}", response_model=AddItemTagsResponse)
@router.post("/items/{media_id}/tags", response_model=AddItemTagsResponse)
def add_tags_to_item(
    request: Request,
    media_id: str,
    payload: AddItemTagsRequest,
) -> AddItemTagsResponse:
    tags = [entry.model_dump() for entry in payload.tags]
    if payload.tag is not None:
        tags.append(payload.tag.model_dump())
    identity = payload.identity.model_dump(exclude_none=True) if payload.identity else None
    return _edit(request, media_id, identity, payload.expectedVersion,
                 lambda: request.app.state.metadata_store.add_tags_to_media(media_id, tags, identity=identity), payload.expectedEpoch)


@router.put("/tags/item/{media_id}", response_model=AddItemTagsResponse)
@router.put("/items/{media_id}/tags", response_model=AddItemTagsResponse)
def replace_tags_for_item(
    request: Request,
    media_id: str,
    payload: AddItemTagsRequest,
) -> AddItemTagsResponse:
    tags = [entry.model_dump() for entry in payload.tags]
    if payload.tag is not None:
        tags.append(payload.tag.model_dump())
    identity = payload.identity.model_dump(exclude_none=True) if payload.identity else None
    return _edit(request, media_id, identity, payload.expectedVersion,
                 lambda: request.app.state.metadata_store.replace_tags_for_media(media_id, tags, identity=identity), payload.expectedEpoch)


@router.delete("/tags/item/{media_id}", response_model=AddItemTagsResponse)
def delete_tags_from_item(
    request: Request,
    media_id: str,
    payload: DeleteItemTagsRequest,
) -> AddItemTagsResponse:
    identity = _identity_from_query(request)
    return _edit(request, media_id, identity, payload.expectedVersion,
                 lambda: request.app.state.metadata_store.remove_tags_from_media(media_id, payload.tagIds, identity=identity), payload.expectedEpoch)


@router.delete("/tags/item/{media_id}/{tag_id}", response_model=AddItemTagsResponse)
@router.delete("/items/{media_id}/tags/{tag_id}", response_model=AddItemTagsResponse)
def delete_single_tag_from_item(
    request: Request,
    media_id: str,
    tag_id: str,
    expected_version: int | None = Query(None, ge=0),
    expected_epoch: str | None = None,
) -> AddItemTagsResponse:
    identity = _identity_from_query(request)
    return _edit(request, media_id, identity, expected_version,
                 lambda: request.app.state.metadata_store.remove_tags_from_media(media_id, [tag_id], identity=identity), expected_epoch)
