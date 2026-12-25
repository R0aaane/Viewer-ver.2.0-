from __future__ import annotations

from datetime import datetime
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, StrictInt

from server.services.pdf_listing import MyList, SortMode


MediaKind = Literal["image", "pdf", "folder"]


class HealthResponse(BaseModel):
    ok: bool = True
    service: str
    version: str
    latestKnownVersion: str | None = None
    clientVersions: list[str] = Field(default_factory=list)
    updateVersion: str | None = None
    updateUrl: str | None = None


class TagDto(BaseModel):
    tagId: str
    name: str
    category: str


class TagInput(BaseModel):
    name: str
    category: str


class TagListResponse(BaseModel):
    items: list[TagDto]


class ItemTagsResponse(BaseModel):
    epoch: str | None = None
    version: int | None = None
    mediaId: str
    items: list[TagDto]


class ResolvedIdentityDto(BaseModel):
    mediaId: str | None = None
    aliases: list[str] = Field(default_factory=list)
    normalizedPath: str | None = None
    relativePathHint: str | None = None
    sizeBytes: int | None = None
    modifiedEpochMs: int | None = None


class AddItemTagsRequest(BaseModel):
    expectedEpoch: str | None = None
    expectedVersion: int | None = Field(None, ge=0)
    tags: list[TagInput] = Field(default_factory=list)
    tag: TagInput | None = None
    identity: ResolvedIdentityDto | None = None


class AddItemTagsResponse(BaseModel):
    epoch: str | None = None
    version: int | None = None
    ok: bool = True
    mediaId: str


class DeleteItemTagsRequest(BaseModel):
    expectedEpoch: str | None = None
    expectedVersion: int | None = Field(None, ge=0)
    tagIds: list[str] = Field(default_factory=list)


class MergeTagMasterRequest(BaseModel):
    tagIds: list[str] = Field(min_length=1)
    category: str
    targetName: str = Field(min_length=1)


class FavoriteListResponse(BaseModel):
    items: list[str] = Field(default_factory=list)


class RatingListResponse(BaseModel):
    items: dict[str, int] = Field(default_factory=dict)


class SetFavoriteRequest(BaseModel):
    expectedEpoch: str | None = None
    expectedVersion: int | None = Field(None, ge=0)
    isFavorite: bool
    identity: ResolvedIdentityDto | None = None


class SetRatingRequest(BaseModel):
    rating: int | None = None
    identity: ResolvedIdentityDto | None = None


class MessageResponse(BaseModel):
    ok: bool = True
    message: str


class MediaStatsDto(BaseModel):
    addedAt: datetime
    lastViewedAt: datetime | None = None
    viewCount: int = 0


class MediaActivityDto(BaseModel):
    mediaId: str
    folderRaw: str
    viewedAt: datetime
    lastPage: int | None = None


class MediaActivityListResponse(BaseModel):
    items: list[MediaActivityDto]


class RecordMediaActivityRequest(BaseModel):
    lastPage: int | None = None
    totalPages: int | None = None
    identity: ResolvedIdentityDto | None = None


class ReadingProgressDto(BaseModel):
    mediaId: str
    title: str
    folderRaw: str
    currentPage: int
    totalPages: int | None = None
    progress: float = 0.0
    lastReadAt: datetime
    updatedAt: datetime
    thumbnailUrl: str | None = None
    isBookmarked: bool = False


class ReadingProgressListResponse(BaseModel):
    items: list[ReadingProgressDto]


class UpdateReadingProgressRequest(BaseModel):
    currentPage: int | None = None
    totalPages: int | None = None
    progress: float | None = None
    lastReadAt: datetime | None = None
    updatedAt: datetime | None = None
    isBookmarked: bool | None = None
    identity: ResolvedIdentityDto | None = None


class MediaItemDto(BaseModel):
    mediaId: str
    displayName: str
    folderRaw: str
    kind: Literal["image", "pdf"]
    fullPath: str
    sizeBytes: int | None = None
    modifiedAt: datetime | None = None
    mimeType: str | None = None
    etag: str | None = None
    stats: MediaStatsDto | None = None
    tags: list[TagDto] | None = None


class FavoriteMediaListResponse(BaseModel):
    items: list[MediaItemDto] = Field(default_factory=list)


class SavePdfRangeBookmarkRequest(BaseModel):
    mediaId: str = Field(min_length=1)
    title: str = Field(min_length=1)
    firstPage: int = Field(gt=0, le=2147483647, strict=True)
    lastPage: int = Field(gt=0, le=2147483647, strict=True)
    identity: ResolvedIdentityDto | None = None


class PdfRangeBookmarkDto(BaseModel):
    id: str
    title: str
    firstPage: int
    lastPage: int
    sourceTitle: str
    hasCopy: bool
    media: MediaItemDto | None


class PdfRangeBookmarksResponse(BaseModel):
    items: list[PdfRangeBookmarkDto]


class SearchResponse(BaseModel):
    items: list[MediaItemDto]
    total: int
    limit: int
    offset: int


class GalleryTagFilter(BaseModel):
    category: Literal["artist", "series", "character"]
    name: str = Field(max_length=500)


class LibraryPdfsRequest(BaseModel):
    folderRaw: str
    q: str | None = None
    artist: str | None = None
    series: str | None = None
    character: str | None = None
    name: str | None = None
    untagged: bool = False
    sort: SortMode = "newest"
    myList: MyList | None = None
    rating: int | None = None
    tags: list[GalleryTagFilter] = Field(default_factory=list, max_length=10)
    limit: int = Field(default=10, ge=1, le=1000)
    offset: int = Field(default=0, ge=0)
    selectedIds: list[str] = Field(default_factory=list, max_length=10000)
    includeSeries: bool = False


class LibraryPdfsResponse(BaseModel):
    items: list[MediaItemDto]
    total: int
    offset: int
    selected: list[MediaItemDto]
    seriesNames: list[str]


class LibraryHomeResponse(BaseModel):
    items: list[MediaItemDto]
    total: int
    unreadCount: int
    recentCount: int
    seriesNames: list[str]


class HitomiSearchResultDto(BaseModel):
    galleryId: int
    title: str
    type: str | None = None
    language: str | None = None
    date: str | None = None
    artists: list[str] = Field(default_factory=list)
    groups: list[str] = Field(default_factory=list)
    series: list[str] = Field(default_factory=list)
    characters: list[str] = Field(default_factory=list)
    tags: list[str] = Field(default_factory=list)
    galleryUrl: str
    thumbnailUrl: str | None = None
    thumbnailUrls: list[str] = Field(default_factory=list)


class HitomiSearchResponse(BaseModel):
    items: list[HitomiSearchResultDto]
    total: int
    limit: int
    offset: int


class HitomiGalleryRef(BaseModel):
    galleryId: int = Field(gt=0)
    title: str = Field(default="", max_length=4096)


class HitomiImportedRequest(BaseModel):
    items: list[HitomiGalleryRef] = Field(max_length=500)


class HitomiImportedResponse(BaseModel):
    galleryIds: list[int]


class RescanRequest(BaseModel):
    folderRaw: str | None = None


class OrganizeLibraryRequest(BaseModel):
    folderRaw: str


class OrganizeLibraryResponse(BaseModel):
    ok: bool = True
    moved: dict[str, str] = Field(default_factory=dict)
    movedCount: int = 0
    rescannedCount: int = 0


class DownloadUrlRequest(BaseModel):
    requestId: str | None = None
    folderRaw: str
    url: str = ""
    urls: list[str] = Field(default_factory=list)
    cookieFilePath: str | None = None
    cookieMode: Literal['auto', 'none', 'project_kemono', 'project_coomer', 'project_combined', 'custom'] = 'auto'
    urlListFilePath: str | None = None
    sites: list[str] = Field(default_factory=list)
    favoritePosts: bool = False
    favoriteUserServices: list[str] = Field(default_factory=list)
    mediaType: Literal["images", "videos", "images_videos", "all"] = "all"
    parallelDownloads: int = 6
    inline: bool = False
    content: bool = False
    comments: bool = False
    saveJson: bool = False
    overwrite: bool = False
    verbose: bool = False
    convertHitomiToPdf: bool = True
    preferHitomiOriginal: bool = False
    artistTag: str | None = None
    seriesTag: str | None = None
    freeTags: list[str] = Field(default_factory=list)
    characterTags: list[str] = Field(default_factory=list)
    targetCollection: str | None = None
    organizeAfterImport: bool = False


class DownloadUrlResponse(BaseModel):
    ok: bool = True
    importedCount: int
    skippedCount: int
    failedCount: int
    taggedCount: int = 0
    organizedCount: int = 0
    rescannedCount: int = 0
    logLines: list[str] = Field(default_factory=list)
    targetCollection: str | None = None


class DownloadUrlStatusResponse(BaseModel):
    ok: bool = True
    requestId: str
    status: str
    total: int = 0
    completed: int = 0
    success: int = 0
    failed: int = 0
    skipped: int = 0
    currentFile: str | None = None
    state: Literal["running", "completed", "failed", "unknown"] = "unknown"
    # What total and completed count. Launcher batches restart the file counts.
    unit: Literal["file", "batch"] = "file"
    batch: int = 0
    batchCount: int = 0
    error: str | None = None
    result: DownloadUrlResponse | None = None


class RenameSideDto(BaseModel):
    mediaId: str | None = None
    path: str | None = None
    folderRaw: str | None = None
    displayName: str | None = None
    normalizedPath: str | None = None
    relativePathHint: str | None = None
    sizeBytes: int | None = None
    modifiedEpochMs: int | None = None


class RenameRequest(BaseModel):
    oldMediaId: str | None = None
    newMediaId: str | None = None
    oldPath: str | None = None
    newPath: str | None = None
    before: RenameSideDto | None = None
    after: RenameSideDto | None = None


class DeleteItemRequest(BaseModel):
    mediaId: str | None = None
    path: str | None = None
    folderRaw: str | None = None
    displayName: str | None = None
    hardDelete: bool = False
    normalizedPath: str | None = None
    relativePathHint: str | None = None
    sizeBytes: int | None = None
    modifiedEpochMs: int | None = None


class DeleteRequest(BaseModel):
    mediaId: str | None = None
    path: str | None = None
    folderRaw: str | None = None
    displayName: str | None = None
    hardDelete: bool = False
    items: list[DeleteItemRequest] = Field(default_factory=list)


class FolderDto(BaseModel):
    folderRaw: str
    displayName: str
    lastScannedAt: datetime | None = None


class FolderListResponse(BaseModel):
    items: list[FolderDto]


class FolderEntryDto(BaseModel):
    entryId: str
    displayName: str
    folderRaw: str
    kind: MediaKind
    mediaId: str | None = None
    fullPath: str | None = None
    mimeType: str | None = None
    sizeBytes: int | None = None
    modifiedAt: datetime | None = None


class FolderChildrenResponse(BaseModel):
    items: list[FolderEntryDto]
    total: int
    limit: int
    offset: int


class PdfPageEdit(BaseModel):
    model_config = ConfigDict(extra='forbid')
    page: StrictInt = Field(ge=1)
    rotation: StrictInt = Field(default=0)


class EditPdfRequest(BaseModel):
    model_config = ConfigDict(extra='forbid')
    revision: str = Field(pattern=r'^[0-9a-f]{64}$')
    pages: list[PdfPageEdit] = Field(min_length=1, max_length=10000)


class RestorePdfRequest(BaseModel):
    model_config = ConfigDict(extra='forbid')
    revision: str = Field(pattern=r'^[0-9a-f]{64}$')
    backupId: str = Field(pattern=r'^[0-9a-f]{32}$')


class MediaMetaResponse(BaseModel):
    mediaId: str
    displayName: str
    kind: Literal["image", "pdf"]
    mimeType: str | None = None
    sizeBytes: int | None = None
    modifiedAt: datetime | None = None
    etag: str | None = None
    supportsRange: bool = True
    pageCount: int | None = None
    stats: MediaStatsDto | None = None
