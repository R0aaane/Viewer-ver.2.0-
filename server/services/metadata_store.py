from __future__ import annotations

import hashlib
import heapq
import json
import logging
import os
import posixpath
import re
import shutil
import time
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any
from urllib.parse import quote

from server.core.errors import bad_request, not_found
from server.repositories.sqlite_store import SqliteStore
from server.services.hitomi_import_match import imported_gallery_ids
from server.services.pdf_listing import (
    RECENT_ACTIVITY_LIMIT,
    SERIES_SOURCE_LIMIT,
    SORT_KEYS,
    ListedPdf,
    MyList,
    SortMode,
    filter_my_list,
    home_shelf_members,
)
from server.services.tag_alias_service import TagAliasService


logger = logging.getLogger(__name__)


def _rename_path_with_retry(source: str, target: str, *, is_folder: bool) -> None:
    for attempt in range(4):
        try:
            if is_folder:
                shutil.move(source, target)
            else:
                os.replace(source, target)
            return
        except PermissionError as error:
            sharing_violation = getattr(error, "winerror", None) in {32, 33} or (
                os.name == "nt" and error.errno in {13, 32}
            )
            if not sharing_violation or attempt == 3:
                if sharing_violation:
                    raise bad_request(
                        "対象ファイルは別のアプリで使用中です。PDFを閉じてから、もう一度名前を変更してください"
                    ) from error
                raise
            time.sleep(0.3 * (attempt + 1))


def _normalize_name(name: str) -> str:
    return name.strip().casefold()


def _normalize_path(raw: str) -> str:
    normalized = os.path.normpath(raw).replace("/", "\\")
    return normalized.casefold()


def _log_value(value: Any) -> str:
    if value is None:
        return "null"
    return json.dumps(str(value), ensure_ascii=False)


def _log_request_id(request_id: str | None) -> str:
    trimmed = str(request_id or "").strip()
    return trimmed or "-"


def _parse_datetime(raw: str | None) -> datetime | None:
    if not raw:
        return None
    try:
        return datetime.fromisoformat(raw)
    except ValueError:
        return None


_EPOCH = datetime(1970, 1, 1, tzinfo=timezone.utc)


def _epoch_us(raw: str | None) -> int | None:
    parsed = _parse_datetime(raw)
    if parsed is None:
        return None
    if parsed.tzinfo is None:
        parsed = parsed.astimezone()
    return (parsed - _EPOCH) // timedelta(microseconds=1)


def _parse_epoch(raw: Any) -> int | None:
    if raw is None:
        return None
    try:
        return int(raw)
    except (TypeError, ValueError):
        return None


def _parse_float(raw: Any) -> float | None:
    if raw is None:
        return None
    try:
        return float(raw)
    except (TypeError, ValueError):
        return None


def _utcnow_iso() -> str:
    return datetime.now(tz=timezone.utc).isoformat()


def _ensure_utc_datetime(value: datetime | None) -> datetime:
    if value is None:
        return datetime.now(tz=timezone.utc)
    if value.tzinfo is None:
        return value.replace(tzinfo=timezone.utc)
    return value.astimezone(timezone.utc)


def _clamp_progress_value(value: float | None) -> float:
    if value is None:
        return 0.0
    return max(0.0, min(float(value), 1.0))


def _calc_progress_value(
    current_page: int | None,
    total_pages: int | None,
    fallback: float | None = None,
) -> float:
    if current_page is not None and current_page > 0 and total_pages is not None and total_pages > 0:
        return _clamp_progress_value(current_page / total_pages)
    return _clamp_progress_value(fallback)


def _fnv1a64_hex(source: str) -> str:
    value = 0xCBF29CE484222325
    prime = 0x100000001B3
    for unit in source.encode("utf-8"):
        value ^= unit
        value = (value * prime) & 0xFFFFFFFFFFFFFFFF
    return f"{value:016x}"


def build_media_id(
    *,
    kind: str,
    full_path: str,
    folder_raw: str,
    display_name: str,
    size_bytes: int | None,
    modified_epoch_ms: int | None,
) -> str:
    normalized_path = _normalize_path(full_path)
    normalized_folder = _normalize_path(folder_raw)
    source = "|".join(
        [
            "v1",
            kind,
            normalized_path,
            normalized_folder,
            display_name,
            str(size_bytes if size_bytes is not None else -1),
            str(modified_epoch_ms if modified_epoch_ms is not None else -1),
        ]
    )
    return f"mid_{_fnv1a64_hex(source)}"


def _sanitize_dir_name(input_value: str) -> str:
    value = input_value.strip()
    if not value:
        return "_"
    value = re.sub(r'[\\/:*?"<>|]', "_", value)
    value = re.sub(r'[\x00-\x1F]', "_", value)
    value = re.sub(r'[\. ]+$', "", value)
    return value or "_"


def _same_file(source_path: str, target_path: str) -> bool:
    if _normalize_path(source_path) == _normalize_path(target_path):
        return True

    try:
        return os.path.samefile(source_path, target_path)
    except OSError:
        pass

    if not os.path.isfile(source_path) or not os.path.isfile(target_path):
        return False

    try:
        source_stat = os.stat(source_path)
        target_stat = os.stat(target_path)
    except OSError:
        return False

    return (
        int(source_stat.st_size) == int(target_stat.st_size)
        and int(source_stat.st_mtime * 1000) == int(target_stat.st_mtime * 1000)
    )


def _resolve_available_file_path(target_path: str) -> str:
    normalized_target = os.path.normpath(target_path)
    parent_dir = os.path.dirname(normalized_target)
    stem, suffix = os.path.splitext(os.path.basename(normalized_target))

    candidate = normalized_target
    counter = 2
    while os.path.exists(candidate):
        candidate = os.path.join(parent_dir, f"{stem} ({counter}){suffix}")
        counter += 1

    return os.path.normpath(candidate)


def _pick_first_tag_name(tags: list[dict[str, Any]], category: str) -> str | None:
    for tag in tags:
        if tag.get("category") != category:
            continue
        name = str(tag.get("name") or "").strip()
        if name:
            return name
    return None


def _tag_names_for_category(tags: list[dict[str, Any]], category: str) -> list[str]:
    names: list[str] = []
    seen: set[str] = set()
    for tag in tags:
        if tag.get("category") != category:
            continue
        name = str(tag.get("name") or "").strip()
        normalized_name = _normalize_name(name)
        if not normalized_name or normalized_name in seen:
            continue
        seen.add(normalized_name)
        names.append(name)
    return names


def _basename_from_pathish(raw: Any) -> str:
    normalized = str(raw or "").strip().replace("\\", "/").rstrip("/")
    if not normalized:
        return ""
    return posixpath.basename(normalized).strip()


def _remove_empty_ancestor_dirs(*, start_dir: str, stop_at: str) -> None:
    normalized_stop = os.path.normcase(os.path.normpath(stop_at))
    current = os.path.normcase(os.path.normpath(start_dir))
    while current != normalized_stop and current.startswith(normalized_stop + "\\"):
        if not _remove_empty_dir_if_possible(current):
            break
        parent = os.path.normcase(os.path.normpath(os.path.dirname(current)))
        if parent == current:
            break
        current = parent


def _remove_empty_dir_if_possible(dir_path: str) -> bool:
    try:
        if not os.path.isdir(dir_path):
            return False
        if os.listdir(dir_path):
            return False
        os.rmdir(dir_path)
        return True
    except OSError:
        return False


def _remove_empty_legacy_author_dirs(library_root: str) -> None:
    legacy_root = os.path.join(library_root, "\u4f5c\u8005\u5225")
    if not os.path.isdir(legacy_root):
        return

    for base, _, _ in os.walk(legacy_root, topdown=False):
        _remove_empty_dir_if_possible(base)


@dataclass(frozen=True)
class SearchQuery:
    q: str | None = None
    artist: str | None = None
    series: str | None = None
    character: str | None = None
    media_type: str | None = None
    name: str | None = None
    partial: bool = False
    folder_raw: str | None = None
    limit: int = 50
    offset: int = 0
    include_tags: bool = False
    kind: str | None = None


class MetadataStore:
    def __init__(
        self,
        sqlite_store: SqliteStore,
        *,
        tag_alias_service: TagAliasService | None = None,
    ) -> None:
        self._db = sqlite_store
        self._tag_aliases = tag_alias_service or TagAliasService()

    def list_indexed_folders(self) -> list[dict[str, Any]]:
        rows = self._db.list_indexed_folders()
        return [
            {
                "folderRaw": row["folder_raw"],
                "displayName": row["display_name"],
                "lastScannedAt": _parse_datetime(row["last_scanned_at"]),
            }
            for row in rows
        ]

    def get_media(
        self,
        media_id: str,
        *,
        identity: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        resolved_media_id = self.resolve_media_id(media_id, identity=identity)
        row = self._db.get_media_record(resolved_media_id)
        if row is None:
            raise not_found("Media was not found")
        return self._row_to_media_dict(row)

    def seed_missing_media_stats(self) -> int:
        media_ids = [
            str(row["media_id"])
            for row in self._db.list_media_records(include_deleted=False)
            if str(row.get("kind") or "") == "pdf"
        ]
        unique_ids = list(dict.fromkeys(media_ids))
        if not unique_ids:
            return 0
        existing = self._db.list_media_stats(unique_ids)
        self._db.ensure_media_stats(unique_ids, added_at=_utcnow_iso())
        return max(0, len(unique_ids) - len(existing))

    def get_media_stats(
        self,
        media_id: str,
        *,
        identity: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        resolved_media_id = self.resolve_media_id(media_id, identity=identity)
        stats_map = self._ensure_stats_for_media_ids([resolved_media_id])
        stats = stats_map.get(resolved_media_id)
        if stats is None:
            raise not_found("Media stats were not found")
        return stats

    def record_media_view(
        self,
        media_id: str,
        *,
        identity: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        media = self.get_media(media_id, identity=identity)
        if media["kind"] != "pdf":
            raise bad_request("Viewer stats are only available for PDF media")
        resolved_media_id = str(media["mediaId"])
        now = _utcnow_iso()
        row = self._db.increment_media_view(
            resolved_media_id,
            viewed_at=now,
            added_at=now,
        )
        return self._stats_row_to_dict(row) or {
            "addedAt": _parse_datetime(now),
            "lastViewedAt": _parse_datetime(now),
            "viewCount": 1,
        }

    def list_recent_media_activity(self, *, limit: int = 24) -> list[dict[str, Any]]:
        normalized_limit = max(1, min(limit, 200))
        items_by_media_id: dict[str, dict[str, Any]] = {}
        for entry in self.list_recent_reading_progress(limit=normalized_limit):
            items_by_media_id[str(entry["mediaId"])] = {
                "mediaId": str(entry["mediaId"]),
                "folderRaw": str(entry["folderRaw"]),
                "viewedAt": entry["lastReadAt"],
                "lastPage": int(entry["currentPage"]),
            }

        for row in self._db.list_media_activity(limit=max(normalized_limit * 4, normalized_limit)):
            media_id = str(row.get("media_id") or "").strip()
            if not media_id or media_id in items_by_media_id:
                continue
            media = self._db.get_media_record(media_id)
            if media is None or bool(media.get("is_deleted")):
                continue
            viewed_at = _parse_datetime(row.get("last_viewed_at"))
            if viewed_at is None:
                continue
            last_page = _parse_epoch(row.get("last_page"))
            items_by_media_id[media_id] = {
                "mediaId": media_id,
                "folderRaw": str(row.get("folder_raw") or media.get("folder_raw") or ""),
                "viewedAt": viewed_at,
                "lastPage": last_page if last_page is not None and last_page > 0 else None,
            }

        items = list(items_by_media_id.values())
        items.sort(key=lambda entry: entry["viewedAt"], reverse=True)
        return items[:normalized_limit]

    def get_reading_progress(
        self,
        media_id: str | None,
        *,
        identity: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        media = self.resolve_media_record(media_id, identity=identity)
        if str(media.get("kind") or "") != "pdf":
            raise bad_request("Reading progress is only available for PDF media")
        row = self._db.get_reading_progress(str(media["media_id"]))
        if row is None:
            raise not_found("Reading progress was not found")
        return self._reading_progress_row_to_dict(media, row)

    def upsert_reading_progress(
        self,
        media_id: str | None,
        *,
        identity: dict[str, Any] | None = None,
        current_page: int | None = None,
        total_pages: int | None = None,
        progress: float | None = None,
        last_read_at: datetime | None = None,
        updated_at: datetime | None = None,
        is_bookmarked: bool | None = None,
    ) -> dict[str, Any]:
        media = self.resolve_media_record(media_id, identity=identity)
        if str(media.get("kind") or "") != "pdf":
            raise bad_request("Reading progress is only available for PDF media")

        resolved_media_id = str(media["media_id"])
        existing = self._db.get_reading_progress(resolved_media_id)
        existing_current_page = _parse_epoch(existing.get("current_page")) if existing else None
        existing_total_pages = _parse_epoch(existing.get("total_pages")) if existing else None
        existing_progress = _parse_float(existing.get("progress")) if existing else None
        existing_last_read_at = (
            _parse_datetime(existing.get("last_read_at")) if existing else None
        )
        existing_updated_at = (
            _parse_datetime(existing.get("updated_at")) if existing else None
        )

        normalized_total_pages = (
            max(1, int(total_pages)) if total_pages is not None and int(total_pages) > 0 else None
        )
        normalized_current_page = (
            max(1, int(current_page))
            if current_page is not None
            else (existing_current_page if existing_current_page is not None and existing_current_page > 0 else 1)
        )
        incoming_last_read_at = _ensure_utc_datetime(
            last_read_at or updated_at or datetime.now(tz=timezone.utc)
        )
        incoming_updated_at = _ensure_utc_datetime(
            updated_at or last_read_at or datetime.now(tz=timezone.utc)
        )

        if (
            existing is not None
            and existing_updated_at is not None
            and incoming_updated_at < existing_updated_at
        ):
            merged_total_pages = existing_total_pages
            if (merged_total_pages is None or merged_total_pages <= 0) and normalized_total_pages is not None:
                merged_total_pages = normalized_total_pages
            merged_current_page = existing_current_page if existing_current_page is not None and existing_current_page > 0 else 1
            if merged_total_pages is not None and merged_current_page > merged_total_pages:
                merged_current_page = merged_total_pages
            merged_progress = _calc_progress_value(
                merged_current_page,
                merged_total_pages,
                existing_progress,
            )
            merged_last_read_at = existing_last_read_at or incoming_last_read_at
            merged_updated_at = existing_updated_at
        else:
            merged_total_pages = normalized_total_pages
            if merged_total_pages is None and existing_total_pages is not None and existing_total_pages > 0:
                merged_total_pages = existing_total_pages
            merged_current_page = normalized_current_page
            if merged_total_pages is not None and merged_current_page > merged_total_pages:
                merged_current_page = merged_total_pages
            merged_progress = _calc_progress_value(
                merged_current_page,
                merged_total_pages,
                progress,
            )
            merged_last_read_at = incoming_last_read_at
            merged_updated_at = incoming_updated_at

        row = self._db.upsert_reading_progress(
            resolved_media_id,
            current_page=merged_current_page,
            total_pages=merged_total_pages,
            progress=merged_progress,
            last_read_at=_ensure_utc_datetime(merged_last_read_at).isoformat(),
            updated_at=_ensure_utc_datetime(merged_updated_at).isoformat(),
            is_bookmarked=is_bookmarked,
        )
        return self._reading_progress_row_to_dict(media, row)

    def list_recent_reading_progress(self, *, limit: int = 24) -> list[dict[str, Any]]:
        rows = self._db.list_reading_progress(limit=max(1, min(limit, 5000)))
        items: list[dict[str, Any]] = []
        for row in rows:
            media_id = str(row.get("media_id") or "").strip()
            if not media_id:
                continue
            media = self._db.get_media_record(media_id)
            if media is None:
                continue
            items.append(self._reading_progress_row_to_dict(media, row))
        return items

    def record_media_activity(
        self,
        media_id: str | None,
        *,
        identity: dict[str, Any] | None = None,
        last_page: int | None = None,
        total_pages: int | None = None,
    ) -> dict[str, Any]:
        media = self.resolve_media_record(media_id, identity=identity)
        if str(media.get("kind") or "") != "pdf":
            now = _utcnow_iso()
            row = self._db.upsert_media_activity(
                str(media["media_id"]),
                viewed_at=now,
                last_page=None,
            )
            viewed_at = _parse_datetime(row.get("last_viewed_at")) or _parse_datetime(now)
            return {
                "mediaId": str(media["media_id"]),
                "folderRaw": str(media.get("folder_raw") or ""),
                "viewedAt": viewed_at,
                "lastPage": None,
            }

        now = datetime.now(tz=timezone.utc)
        progress_item = self.upsert_reading_progress(
            str(media["media_id"]),
            current_page=last_page,
            total_pages=total_pages,
            last_read_at=now,
            updated_at=now,
        )
        return {
            "mediaId": str(progress_item["mediaId"]),
            "folderRaw": str(progress_item["folderRaw"]),
            "viewedAt": progress_item["lastReadAt"],
            "lastPage": int(progress_item["currentPage"]),
        }

    def list_tag_master(
        self,
        *,
        category: str | None = None,
        contains: str | None = None,
        limit: int = 200,
    ) -> list[dict[str, Any]]:
        rows = self._db.list_tag_master()
        filtered: list[dict[str, Any]] = []
        contains_value = str(contains or "").strip()

        for row in rows:
            if category and row["category"] != category:
                continue
            if contains_value and not self._tag_aliases.matches_contains(
                str(row["category"]),
                str(row["name"]),
                contains_value,
            ):
                continue
            filtered.append(
                {
                    "tagId": row["tag_id"],
                    "name": row["name"],
                    "category": row["category"],
                }
            )
            if len(filtered) >= limit:
                break

        return filtered

    def delete_tag_master(self, tag_id: str) -> int:
        existing = self._db.get_tag_master(tag_id)
        if existing is None:
            raise not_found("Tag was not found")
        return self._db.delete_tag_master(tag_id)

    def merge_tag_master(
        self,
        *,
        tag_ids: list[str],
        category: str,
        target_name: str,
    ) -> dict[str, str]:
        normalized_category = str(category or "").strip()
        normalized_target_name = str(target_name or "").strip()
        source_ids = list(
            dict.fromkeys(
                str(tag_id).strip()
                for tag_id in tag_ids
                if str(tag_id).strip()
            )
        )
        if not source_ids or not normalized_category or not normalized_target_name:
            raise bad_request("tagIds, category and targetName are required")

        for tag_id in source_ids:
            source = self._db.get_tag_master(tag_id)
            if source is None:
                raise not_found("Tag was not found")
            if str(source["category"]) != normalized_category:
                raise bad_request("All tags must have the same category")

        target_tag_id = self.ensure_exact_tag_id(
            category=normalized_category,
            raw_name=normalized_target_name,
            request_id="tag-master-merge",
        )
        if target_tag_id is None:
            raise bad_request("targetName is required")

        for source_id in source_ids:
            if source_id == target_tag_id:
                continue
            for media_id in self._db.list_media_ids_for_tag(source_id):
                self._db.add_media_tag_link(media_id, target_tag_id)
            self._db.delete_tag_master(source_id)

        target = self._db.get_tag_master(target_tag_id)
        if target is None:
            raise not_found("Target tag was not found")
        return {
            "tagId": str(target["tag_id"]),
            "name": str(target["name"]),
            "category": str(target["category"]),
        }

    def backfill_configured_tag_aliases(self) -> dict[str, int]:
        if not self._tag_aliases.is_configured:
            return {"removedAliasCount": 0, "migratedLinkCount": 0}

        removed_alias_count = 0
        migrated_link_count = 0
        for row in self._db.list_tag_master():
            category = str(row.get("category") or "").strip()
            current_name = str(row.get("name") or "").strip()
            canonical_name = self._tag_aliases.canonicalize_name(category, current_name)
            if not category or not current_name or not canonical_name:
                continue
            if canonical_name == current_name:
                continue

            canonical_tag_id = self.ensure_exact_tag_id(
                category=category,
                raw_name=canonical_name,
                request_id="tag-alias-backfill",
            )
            if canonical_tag_id is None:
                continue

            alias_tag_id = str(row["tag_id"])
            if canonical_tag_id == alias_tag_id:
                continue

            media_ids = self._db.list_media_ids_for_tag(alias_tag_id)
            for media_id in media_ids:
                self._db.add_media_tag_link(media_id, canonical_tag_id)
            migrated_link_count += len(media_ids)
            removed_alias_count += self._db.delete_tag_master(alias_tag_id)

        return {
            "removedAliasCount": removed_alias_count,
            "migratedLinkCount": migrated_link_count,
        }

    def resolve_media_record(
        self,
        media_id: str | None,
        *,
        identity: dict[str, Any] | None = None,
    ) -> dict[str, Any]:
        if media_id:
            record = self._db.get_media_record(media_id)
            if record is not None:
                return record

        normalized_path = None
        aliases: list[str] = []
        if identity:
            normalized_path = identity.get("normalizedPath") or identity.get("normalized_path")
            raw_aliases = identity.get("aliases") or []
            aliases = [str(alias).strip() for alias in raw_aliases if str(alias).strip()]

        if normalized_path:
            record = self._db.get_media_record_by_normalized_path(str(normalized_path))
            if record is not None:
                return record

        for alias in aliases:
            record = self._db.get_media_record_by_path(alias)
            if record is not None:
                return record

            record = self._db.get_media_record_by_normalized_path(_normalize_path(alias))
            if record is not None:
                return record

        hinted = self._resolve_media_record_from_identity_hints(identity)
        if hinted is not None:
            return hinted

        raise not_found("Media was not found")

    def _resolve_media_record_from_identity_hints(
        self,
        identity: dict[str, Any] | None,
    ) -> dict[str, Any] | None:
        if not identity:
            return None

        candidate_names: list[str] = []
        seen_names: set[str] = set()

        def add_candidate(raw: Any) -> None:
            candidate = _basename_from_pathish(raw)
            normalized = _normalize_name(candidate)
            if not normalized or normalized in seen_names:
                return
            seen_names.add(normalized)
            candidate_names.append(candidate)

        add_candidate(identity.get("relativePathHint") or identity.get("relative_path_hint"))
        for alias in identity.get("aliases") or []:
            add_candidate(alias)

        if not candidate_names:
            return None

        size_bytes = _parse_epoch(identity.get("sizeBytes"))
        modified_epoch_ms = _parse_epoch(identity.get("modifiedEpochMs"))
        rows = self._db.list_media_records(include_deleted=False)

        def matches_for_name(display_name: str) -> list[dict[str, Any]]:
            return [
                row
                for row in rows
                if not bool(row.get("is_deleted"))
                and str(row.get("display_name") or "").strip() == display_name
            ]

        for candidate_name in candidate_names:
            matches = matches_for_name(candidate_name)
            if not matches:
                continue

            exact_matches = [
                row
                for row in matches
                if (size_bytes is None or _parse_epoch(row.get("size_bytes")) == size_bytes)
                and (
                    modified_epoch_ms is None
                    or _parse_epoch(row.get("modified_epoch_ms")) == modified_epoch_ms
                )
            ]
            if len(exact_matches) == 1:
                return exact_matches[0]

            if size_bytes is not None:
                size_matches = [
                    row
                    for row in matches
                    if _parse_epoch(row.get("size_bytes")) == size_bytes
                ]
                if len(size_matches) == 1:
                    return size_matches[0]

            if modified_epoch_ms is not None:
                modified_matches = [
                    row
                    for row in matches
                    if _parse_epoch(row.get("modified_epoch_ms")) == modified_epoch_ms
                ]
                if len(modified_matches) == 1:
                    return modified_matches[0]

            if len(matches) == 1:
                return matches[0]

        return None

    def resolve_media_id(
        self,
        media_id: str | None,
        *,
        identity: dict[str, Any] | None = None,
    ) -> str:
        return self.resolve_media_record(media_id, identity=identity)["media_id"]

    def get_tags_for_media(
        self,
        media_id: str,
        *,
        identity: dict[str, Any] | None = None,
    ) -> list[dict[str, Any]]:
        resolved_media_id = self.resolve_media_id(media_id, identity=identity)
        return [
            {
                "tagId": row["tag_id"],
                "name": row["name"],
                "category": row["category"],
            }
            for row in self._db.list_tags_for_media(resolved_media_id)
        ]

    def list_favorite_media_ids(self) -> list[str]:
        return self._db.list_favorite_media_ids()

    def list_favorite_media_items(self) -> list[dict[str, Any]]:
        items = [
            self._row_to_media_dict(row)
            for row in self._db.list_favorite_media_records()
            if row["kind"] in {"image", "pdf"}
        ]
        return self._attach_stats_to_media_items(items)

    def set_media_favorite(
        self,
        media_id: str,
        is_favorite: bool,
        *,
        identity: dict[str, Any] | None = None,
    ) -> str:
        resolved_media_id = self.resolve_media_id(media_id, identity=identity)
        self._db.set_media_favorite(resolved_media_id, is_favorite, _utcnow_iso())
        return resolved_media_id

    def list_media_ratings(self) -> dict[str, int]:
        return self._db.list_media_ratings()

    def list_pdf_range_bookmarks(self) -> list[dict[str, Any]]:
        copies = []
        for row in self._db.list_pdf_range_bookmark_copies():
            source = self._db.get_media_record(row["source_id"])
            copies.append({
                "id": row["bookmark_id"],
                "title": row["title"],
                "firstPage": row["first_page"],
                "lastPage": row["last_page"],
                "sourceTitle": row["source_title"],
                "hasCopy": True,
                "media": self._row_to_media_dict(source) if source and not source["is_deleted"] else None,
            })
        return copies + [
            {
                "id": str(row["bookmark_id"]),
                "title": row["title"],
                "firstPage": row["first_page"],
                "lastPage": row["last_page"],
                "sourceTitle": row["display_name"],
                "hasCopy": False,
                "media": self._row_to_media_dict(row),
            }
            for row in self._db.list_pdf_range_bookmarks()
        ]

    def save_pdf_range_bookmark(
        self, media_id: str, title: str, first_page: int, last_page: int,
        *, identity: dict[str, Any] | None = None, copy_pdf,
    ) -> None:
        record = self.resolve_media_record(media_id, identity=identity)
        if record["is_deleted"] or record["kind"] != "pdf":
            raise not_found("PDF was not found")
        try:
            stat = Path(record["full_path"]).stat()
        except OSError as error:
            raise not_found("PDF was not found") from error
        identity_bytes = json.dumps(
            [record["media_id"], title, first_page, last_page, stat.st_size, stat.st_mtime_ns],
        ).encode("utf-8")
        key = hashlib.sha256(identity_bytes).hexdigest()
        if self._db.get_pdf_range_bookmark_asset(key, thumbnail=True) is None:
            self._copy_pdf_range_bookmark(key, record, title, first_page, last_page, copy_pdf)

    def _copy_pdf_range_bookmark(
        self, key, record, title, first_page, last_page, copy_pdf, *, legacy_id=None,
    ):
        pdf, thumbnail = copy_pdf(record["full_path"], first_page, last_page)
        self._db.save_pdf_range_bookmark_copy((
            key, record["media_id"], record["display_name"], title, first_page, last_page,
            _utcnow_iso(), pdf, thumbnail,
        ), legacy_id=legacy_id)

    def get_pdf_range_bookmark_asset(self, bookmark_id: str, *, thumbnail: bool, copy_pdf) -> bytes:
        asset = self._db.get_pdf_range_bookmark_asset(bookmark_id, thumbnail=thumbnail)
        if asset is None and not thumbnail:
            legacy = self._db.list_pdf_range_bookmarks(bookmark_id)
            if legacy:
                row = legacy[0]
                self._copy_pdf_range_bookmark(
                    bookmark_id, row, row["title"], row["first_page"], row["last_page"], copy_pdf,
                    legacy_id=bookmark_id,
                )
                asset = self._db.get_pdf_range_bookmark_asset(bookmark_id, thumbnail=False)
        if asset is None:
            raise not_found("Bookmark was not found")
        return asset

    def remove_pdf_range_bookmark(self, bookmark_id: str) -> None:
        self._db.remove_pdf_range_bookmark(bookmark_id)

    def list_rated_media_items(self, rating: int) -> list[dict[str, Any]]:
        items = [
            self._row_to_media_dict(row)
            for row in self._db.list_rated_media_records(rating)
            if row["kind"] in {"image", "pdf"}
        ]
        return self._attach_stats_to_media_items(items)

    def set_media_rating(
        self,
        media_id: str,
        rating: int | None,
        *,
        identity: dict[str, Any] | None = None,
    ) -> str:
        if rating is not None and rating not in (3, 4, 5):
            raise bad_request("Rating must be 3, 4, 5, or null")
        resolved_media_id = self.resolve_media_id(media_id, identity=identity)
        self._db.set_media_rating(resolved_media_id, rating, _utcnow_iso())
        return resolved_media_id

    def ensure_exact_tag_id(
        self,
        *,
        category: str,
        raw_name: str,
        request_id: str | None = None,
    ) -> str | None:
        resolved_request_id = _log_request_id(request_id)
        normalized_category = str(category or "").strip()
        raw_value = str(raw_name or "")
        incoming_name = raw_value.strip()
        name = self._tag_aliases.canonicalize_name(normalized_category, incoming_name)
        normalized_name = _normalize_name(name) if name else ""
        logger.info(
            '[TAG][RESOLVE][req:%s] category=%s rawName=%s canonicalName=%s normalizedName=%s lookup=exact',
            resolved_request_id,
            _log_value(normalized_category),
            _log_value(raw_value),
            _log_value(name),
            _log_value(normalized_name),
        )
        if not normalized_category or not name or not normalized_name:
            logger.info(
                '[TAG][RESOLVE][req:%s] category=%s rawName=%s canonicalName=%s normalizedName=%s found=false skipped=true reason=empty',
                resolved_request_id,
                _log_value(normalized_category),
                _log_value(raw_value),
                _log_value(name),
                _log_value(normalized_name),
            )
            return None

        try:
            existing = self._db.find_tag_exact(
                category=normalized_category,
                normalized_name=normalized_name,
            )
        except Exception:
            logger.exception(
                '[TAG][RESOLVE][req:%s] category=%s rawName=%s normalizedName=%s found=error',
                resolved_request_id,
                _log_value(normalized_category),
                _log_value(raw_value),
                _log_value(normalized_name),
            )
            raise
        if existing is not None:
            logger.info(
                '[TAG][RESOLVE][req:%s] category=%s rawName=%s normalizedName=%s found=true tagId=%s',
                resolved_request_id,
                _log_value(normalized_category),
                _log_value(raw_value),
                _log_value(normalized_name),
                _log_value(existing['tag_id']),
            )
            return str(existing['tag_id'])

        tag_id = f"{normalized_category}:{_fnv1a64_hex(f'{normalized_category}|{normalized_name}')[:12]}"
        logger.info(
            '[TAG][RESOLVE][req:%s] category=%s rawName=%s normalizedName=%s found=false action=create',
            resolved_request_id,
            _log_value(normalized_category),
            _log_value(raw_value),
            _log_value(normalized_name),
        )
        try:
            self._db.insert_tag(tag_id, name, normalized_category, normalized_name)
            logger.info(
                '[TAG][CREATE][req:%s] category=%s name=%s tagId=%s success=true',
                resolved_request_id,
                _log_value(normalized_category),
                _log_value(name),
                _log_value(tag_id),
            )
        except Exception:
            logger.exception(
                '[TAG][CREATE][req:%s] category=%s name=%s tagId=%s success=false',
                resolved_request_id,
                _log_value(normalized_category),
                _log_value(name),
                _log_value(tag_id),
            )
            raise
        inserted = self._db.find_tag_exact(
            category=normalized_category,
            normalized_name=normalized_name,
        )
        resolved_tag_id = str(inserted['tag_id']) if inserted is not None else tag_id
        logger.info(
            '[TAG][CREATE][req:%s] category=%s name=%s tagId=%s verified=true',
            resolved_request_id,
            _log_value(normalized_category),
            _log_value(name),
            _log_value(resolved_tag_id),
        )
        return resolved_tag_id

    def add_tags_to_media(
        self,
        media_id: str,
        tags: list[dict[str, str]],
        *,
        identity: dict[str, Any] | None = None,
        request_id: str | None = None,
    ) -> str:
        resolved_request_id = _log_request_id(request_id)
        resolved_media_id = self.resolve_media_id(media_id, identity=identity)
        success_count = 0
        failure_count = 0

        for tag in tags:
            category = str(tag.get('category') or '')
            name = str(tag.get('name') or '')
            try:
                tag_id = self.ensure_exact_tag_id(
                    category=category,
                    raw_name=name,
                    request_id=request_id,
                )
            except Exception:
                failure_count += 1
                logger.exception(
                    '[TAG][ATTACH][req:%s] itemId=%s category=%s name=%s success=false stage=resolve',
                    resolved_request_id,
                    _log_value(resolved_media_id),
                    _log_value(category),
                    _log_value(name),
                )
                raise
            if tag_id is None:
                logger.info(
                    '[TAG][ATTACH][req:%s] itemId=%s category=%s name=%s success=false skipped=true reason=empty',
                    resolved_request_id,
                    _log_value(resolved_media_id),
                    _log_value(category),
                    _log_value(name),
                )
                continue
            try:
                self._db.add_media_tag_link(resolved_media_id, tag_id)
                success_count += 1
                logger.info(
                    '[TAG][ATTACH][req:%s] itemId=%s tagId=%s category=%s name=%s success=true',
                    resolved_request_id,
                    _log_value(resolved_media_id),
                    _log_value(tag_id),
                    _log_value(category),
                    _log_value(name.strip()),
                )
            except Exception:
                failure_count += 1
                logger.exception(
                    '[TAG][ATTACH][req:%s] itemId=%s tagId=%s category=%s name=%s success=false',
                    resolved_request_id,
                    _log_value(resolved_media_id),
                    _log_value(tag_id),
                    _log_value(category),
                    _log_value(name),
                )
                raise

        logger.info(
            '[UPLOAD][RESULT][req:%s] itemId=%s tagAttachSuccessCount=%s tagAttachFailureCount=%s',
            resolved_request_id,
            _log_value(resolved_media_id),
            success_count,
            failure_count,
        )
        return resolved_media_id

    def replace_tags_for_media(
        self,
        media_id: str,
        tags: list[dict[str, str]],
        *,
        identity: dict[str, Any] | None = None,
    ) -> str:
        resolved_media_id = self.resolve_media_id(media_id, identity=identity)

        existing = [row["tag_id"] for row in self._db.list_tags_for_media(resolved_media_id)]
        if existing:
            self._db.remove_media_tag_links(resolved_media_id, existing)

        if tags:
            self.add_tags_to_media(resolved_media_id, tags)

        return resolved_media_id

    def remove_tags_from_media(
        self,
        media_id: str,
        tag_ids: list[str],
        *,
        identity: dict[str, Any] | None = None,
    ) -> str:
        resolved_media_id = self.resolve_media_id(media_id, identity=identity)
        self._db.remove_media_tag_links(resolved_media_id, tag_ids)
        return resolved_media_id

    def search_media(self, query: SearchQuery) -> tuple[list[dict[str, Any]], int]:
        folder_prefix = _normalize_path(query.folder_raw) if query.folder_raw else None
        if (
            query.kind in {"image", "pdf"}
            and (not query.media_type or _normalize_name(query.media_type) == query.kind)
            and not any((query.q, query.artist, query.series, query.character, query.name))
        ):
            rows, total = self._db.page_media_records_by_kind(
                kind=query.kind, folder_prefix=folder_prefix, limit=query.limit, offset=query.offset
            )
        else:
            criteria = self._search_criteria(query, folder_prefix)
            rows, total = (
                self._db.search_media_records(**criteria, limit=query.limit, offset=query.offset)
                if criteria is not None
                else ([], 0)
            )
        sliced = [self._row_to_media_dict(row) for row in rows]
        if query.include_tags:
            self._attach_tags_to_media_items(sliced)
        return self._attach_stats_to_media_items(sliced), total

    def list_imported_hitomi_ids(self, candidates: list[tuple[int, str]]) -> set[int]:
        if not candidates:
            return set()
        return imported_gallery_ids(candidates, self._db.list_media_names())

    def _list_pdfs(self, criteria: dict[str, Any]) -> list[ListedPdf]:
        rows = self._db.list_matching_media_with_stats(**criteria)
        now_iso = _utcnow_iso()
        now = _epoch_us(now_iso)
        # Listing a PDF for the first time dates it, as the plain search does.
        self._db.ensure_media_stats(
            [row["media_id"] for row in rows if row["added_at"] is None], added_at=now_iso
        )
        reading = {
            row["media_id"]: row
            for row in self._db.list_reading_progress(limit=RECENT_ACTIVITY_LIMIT)
        }
        pdfs: list[ListedPdf] = []
        for row in rows:
            modified = _epoch_us(row["modified_at"])
            added = now if row["added_at"] is None else _epoch_us(row["added_at"])
            has_stats = added is not None
            if added is None:
                added = modified if modified is not None else now
            progress = reading.get(row["media_id"])
            read = None
            if progress is not None:
                read = _epoch_us(progress["last_read_at"]) or _epoch_us(progress["updated_at"]) or now
            pdfs.append(
                ListedPdf(
                    media_id=row["media_id"],
                    display_name=row["display_name"],
                    modified_ms=(modified or 0) // 1000,
                    added=added,
                    stats_viewed=_epoch_us(row["last_viewed_at"]) if has_stats else None,
                    stats_count=(row["view_count"] or 0) if has_stats else 0,
                    read=read,
                    bookmarked=progress is not None and bool(progress["is_bookmarked"]),
                )
            )
        return pdfs

    def _series_names(self, pdfs: list[ListedPdf]) -> list[str]:
        media_ids = [pdf.media_id for pdf in pdfs[:SERIES_SOURCE_LIMIT]]
        tags = self._db.list_tag_links_for_media_ids(media_ids)
        names = (
            tag["name"].strip()
            for media_id in media_ids
            for tag in tags.get(media_id, [])
            if tag["category"] == "series"
        )
        return list(dict.fromkeys(name for name in names if name))

    def _media_ids_with_tag(self, category: str, name: str) -> set[str]:
        wanted = name.strip().lower()
        return {
            media_id
            for tag in self._db.list_tag_master()
            if tag["category"] == category and tag["name"].strip().lower() == wanted
            for media_id in self._db.list_media_ids_for_tag(tag["tag_id"])
        }

    def _media_items(self, media_ids: list[str]) -> list[dict[str, Any]]:
        rows = self._db.list_media_records_by_ids(media_ids)
        return self._attach_stats_to_media_items([self._row_to_media_dict(row) for row in rows])

    def _attach_tags_to_media_items(self, items: list[dict[str, Any]]) -> None:
        tags_by_media_id = self._db.list_tag_links_for_media_ids(
            [item["mediaId"] for item in items]
        )
        for item in items:
            item["tags"] = [
                {"tagId": tag["tag_id"], "name": tag["name"], "category": tag["category"]}
                for tag in tags_by_media_id.get(item["mediaId"], [])
            ]

    def list_library_pdfs(
        self,
        query: SearchQuery,
        *,
        untagged: bool = False,
        sort: SortMode = "newest",
        my_list: MyList | None = None,
        rating: int | None = None,
        tags: list[tuple[str, str]] | None = None,
        selected_ids: list[str] | None = None,
        include_series: bool = False,
    ) -> dict[str, Any]:
        """Return one page of the Web viewer's PDF list.

        An offset past the end returns the last page. "selected" holds those of
        selected_ids that are anywhere in the list, not only on this page.
        """
        folder_prefix = _normalize_path(query.folder_raw) if query.folder_raw else None
        if untagged:
            criteria = {"folder_prefix": folder_prefix, "kinds": ["pdf"], "untagged": True}
        else:
            criteria = self._search_criteria(query, folder_prefix)
        pdfs = self._list_pdfs(criteria) if criteria is not None else []
        if my_list is not None:
            pdfs = filter_my_list(
                pdfs,
                my_list,
                favorites=set(self._db.list_favorite_media_ids()),
                ratings=self._db.list_media_ratings(),
                rating=rating,
            )
        for category, name in tags or []:
            tagged = self._media_ids_with_tag(category, name)
            pdfs = [pdf for pdf in pdfs if pdf.media_id in tagged]
        pdfs.sort(key=SORT_KEYS[sort])

        total = len(pdfs)
        offset = query.offset
        if offset >= total:
            offset = max(0, total - 1) // query.limit * query.limit
        items = self._media_items([pdf.media_id for pdf in pdfs[offset : offset + query.limit]])
        self._attach_tags_to_media_items(items)
        selected = set(selected_ids or [])
        return {
            "items": items,
            "total": total,
            "offset": offset,
            "selected": self._media_items(
                [pdf.media_id for pdf in pdfs if pdf.media_id in selected] if selected else []
            ),
            "seriesNames": self._series_names(pdfs) if include_series else [],
        }

    def get_library_home(self, folder_raw: str) -> dict[str, Any]:
        """Return what the Web viewer's home needs without the whole library."""
        pdfs = self._list_pdfs(
            {"folder_prefix": _normalize_path(folder_raw), "kinds": ["pdf"]}
        )
        listed = {*self._db.list_favorite_media_ids(), *self._db.list_media_ratings()}
        recent_cutoff = _epoch_us(_utcnow_iso()) - 7 * 24 * 60 * 60 * 1_000_000
        return {
            "items": self._media_items(
                [pdf.media_id for pdf in home_shelf_members(pdfs, listed)]
            ),
            "total": len(pdfs),
            "unreadCount": sum(pdf.is_unread for pdf in pdfs),
            "recentCount": sum(pdf.added > recent_cutoff for pdf in pdfs),
            "seriesNames": self._series_names(
                heapq.nsmallest(SERIES_SOURCE_LIMIT, pdfs, key=lambda pdf: pdf.order)
            ),
        }

    def list_untagged(
        self,
        *,
        folder_raw: str | None = None,
        limit: int = 50,
        offset: int = 0,
    ) -> tuple[list[dict[str, Any]], int]:
        folder_prefix = _normalize_path(folder_raw) if folder_raw else None
        rows, total = self._db.search_media_records(
            folder_prefix=folder_prefix,
            kinds=["image", "pdf"],
            untagged=True,
            limit=limit,
            offset=offset,
        )
        sliced = [self._row_to_media_dict(row) for row in rows]
        return self._attach_stats_to_media_items(sliced), total

    def list_folder_children(
        self,
        folder_raw: str,
        *,
        limit: int,
        offset: int,
    ) -> tuple[list[dict[str, Any]], int]:
        folder_path = os.path.normpath(folder_raw)
        folder_norm = _normalize_path(folder_path)
        rows = self._db.list_media_records(folder_prefix=folder_norm, include_deleted=False)

        seen_folders: dict[str, dict[str, Any]] = {}
        files: list[dict[str, Any]] = []

        for row in rows:
            full_path = os.path.normpath(row["full_path"])
            try:
                relative = os.path.relpath(full_path, folder_path)
            except ValueError:
                continue

            if relative in {".", ""}:
                continue

            parts = Path(relative).parts
            if len(parts) > 1:
                child_folder = os.path.normpath(os.path.join(folder_path, parts[0]))
                seen_folders.setdefault(
                    _normalize_path(child_folder),
                    {
                        "entryId": child_folder,
                        "displayName": parts[0],
                        "folderRaw": folder_path,
                        "kind": "folder",
                        "mediaId": None,
                        "fullPath": child_folder,
                        "sizeBytes": None,
                        "modifiedAt": None,
                    },
                )
                continue

            files.append({"entryId": full_path, **self._row_to_media_dict(row)})

        combined = list(seen_folders.values()) + files
        combined.sort(
            key=lambda entry: (
                0 if entry["kind"] == "folder" else 1,
                entry["displayName"].casefold(),
            )
        )
        total = len(combined)
        return combined[offset : offset + limit], total

    def apply_rename(
        self,
        *,
        old_media_id: str | None,
        new_media_id: str | None,
        old_path: str | None,
        new_path: str | None,
    ) -> dict[str, Any]:
        if not old_path and not old_media_id:
            raise bad_request("oldPath or oldMediaId is required")
        if not new_path and not new_media_id:
            raise bad_request("newPath or newMediaId is required")

        current = self._db.get_media_record(old_media_id) if old_media_id else None
        if current is None and old_path:
            current = self._db.get_media_record_by_path(old_path)

        old_full_path = os.path.normpath(old_path or (current["full_path"] if current else ""))
        target_full_path = os.path.normpath(new_path or old_full_path)
        logger.info("[RENAME] request old=%s new=%s", old_full_path, target_full_path)

        if current is None:
            if not old_full_path or not os.path.exists(old_full_path):
                raise not_found("Rename target was not found")

            is_folder = os.path.isdir(old_full_path)

            if _normalize_path(old_full_path) == _normalize_path(target_full_path):
                logger.info("[MOVE] skipped same-file old=%s new=%s", old_full_path, target_full_path)
                return {
                    "entryId": target_full_path,
                    "displayName": os.path.basename(target_full_path),
                    "folderRaw": os.path.dirname(target_full_path),
                    "kind": "folder" if is_folder else "file",
                    "mediaId": None,
                    "fullPath": target_full_path,
                    "sizeBytes": None,
                    "modifiedAt": None,
                }

            if os.path.exists(target_full_path):
                logger.warning("[RENAME] failed reason=duplicate-name old=%s new=%s", old_full_path, target_full_path)
                raise bad_request("A file or folder with the same name already exists")

            self._remove_stale_path_conflict(
                normalized_full_path=_normalize_path(target_full_path),
                allowed_media_ids=set(),
            )
            target_parent = os.path.dirname(target_full_path)
            if target_parent:
                os.makedirs(target_parent, exist_ok=True)
            _rename_path_with_retry(
                old_full_path,
                target_full_path,
                is_folder=is_folder,
            )

            if not is_folder:
                logger.info("[RENAME] success old=%s new=%s", old_full_path, target_full_path)
                return {
                    "entryId": target_full_path,
                    "displayName": os.path.basename(target_full_path),
                    "folderRaw": os.path.dirname(target_full_path),
                    "kind": "file",
                    "mediaId": None,
                    "fullPath": target_full_path,
                    "sizeBytes": os.path.getsize(target_full_path),
                    "modifiedAt": None,
                }

            descendants = self._db.list_media_records(
                folder_prefix=_normalize_path(old_full_path),
                include_deleted=True,
            )
            for row in descendants:
                current_full = os.path.normpath(str(row["full_path"]))
                relative = os.path.relpath(current_full, old_full_path)
                actual_path = os.path.normpath(os.path.join(target_full_path, relative))
                folder_raw = os.path.dirname(actual_path)
                display_name = os.path.basename(actual_path)
                stat = os.stat(actual_path) if os.path.exists(actual_path) else None
                size_bytes = stat.st_size if stat else row.get("size_bytes")
                modified_epoch_ms = int(stat.st_mtime * 1000) if stat else row.get("modified_epoch_ms")
                modified_at = (
                    datetime.fromtimestamp(stat.st_mtime, tz=timezone.utc).isoformat()
                    if stat
                    else row.get("modified_at")
                )
                final_media_id = build_media_id(
                    kind=str(row["kind"]),
                    full_path=actual_path,
                    folder_raw=folder_raw,
                    display_name=display_name,
                    size_bytes=size_bytes,
                    modified_epoch_ms=modified_epoch_ms,
                )
                updated = {
                    "media_id": final_media_id,
                    "folder_raw": folder_raw,
                    "relative_hint": display_name,
                    "display_name": display_name,
                    "full_path": actual_path,
                    "normalized_full_path": _normalize_path(actual_path),
                    "kind": row["kind"],
                    "mime_type": row.get("mime_type"),
                    "size_bytes": size_bytes,
                    "modified_at": modified_at,
                    "modified_epoch_ms": modified_epoch_ms,
                    "etag": row.get("etag"),
                    "is_deleted": row.get("is_deleted", 0),
                }
                self._remove_stale_path_conflict(
                    normalized_full_path=str(updated["normalized_full_path"]),
                    allowed_media_ids={str(row["media_id"]), final_media_id},
                )
                self._db.upsert_media_record(updated)
                self._db.replace_media_id_references(str(row["media_id"]), final_media_id)
                if str(row["media_id"]) != final_media_id:
                    self._db.remove_media_record(str(row["media_id"]))

            logger.info("[RENAME] success old=%s new=%s", old_full_path, target_full_path)
            return {
                "entryId": target_full_path,
                "displayName": os.path.basename(target_full_path),
                "folderRaw": os.path.dirname(target_full_path),
                "kind": "folder",
                "mediaId": None,
                "fullPath": target_full_path,
                "sizeBytes": None,
                "modifiedAt": None,
            }

        old_full_path = os.path.normpath(old_path or current["full_path"])
        target_full_path = os.path.normpath(new_path or current["full_path"])
        if old_full_path != target_full_path and os.path.exists(old_full_path):
            if os.path.exists(target_full_path):
                if _same_file(old_full_path, target_full_path):
                    logger.info("[MOVE] skipped same-file old=%s new=%s", old_full_path, target_full_path)
                else:
                    logger.warning("[RENAME] failed reason=duplicate-name old=%s new=%s", old_full_path, target_full_path)
                    raise bad_request("A file or folder with the same name already exists")
            else:
                self._remove_stale_path_conflict(
                    normalized_full_path=_normalize_path(target_full_path),
                    allowed_media_ids={str(current["media_id"])},
                )
                target_parent = os.path.dirname(target_full_path)
                if target_parent:
                    os.makedirs(target_parent, exist_ok=True)
                _rename_path_with_retry(
                    old_full_path,
                    target_full_path,
                    is_folder=os.path.isdir(old_full_path),
                )

        actual_path = target_full_path
        kind = current["kind"]
        folder_raw = os.path.dirname(actual_path)
        display_name = os.path.basename(actual_path)
        stat = os.stat(actual_path) if os.path.exists(actual_path) else None
        size_bytes = stat.st_size if stat else current.get("size_bytes")
        modified_epoch_ms = int(stat.st_mtime * 1000) if stat else current.get("modified_epoch_ms")
        modified_at = (
            datetime.fromtimestamp(stat.st_mtime, tz=timezone.utc).isoformat()
            if stat
            else current.get("modified_at")
        )
        computed_media_id = build_media_id(
            kind=kind,
            full_path=actual_path,
            folder_raw=folder_raw,
            display_name=display_name,
            size_bytes=size_bytes,
            modified_epoch_ms=modified_epoch_ms,
        )
        if new_media_id and new_media_id != computed_media_id:
            logger.warning(
                "[RENAME] ignoring mismatched new media id old=%s provided=%s computed=%s",
                old_full_path,
                new_media_id,
                computed_media_id,
            )
        final_media_id = computed_media_id

        updated = {
            "media_id": final_media_id,
            "folder_raw": folder_raw,
            "relative_hint": display_name,
            "display_name": display_name,
            "full_path": actual_path,
            "normalized_full_path": _normalize_path(actual_path),
            "kind": kind,
            "mime_type": current.get("mime_type"),
            "size_bytes": size_bytes,
            "modified_at": modified_at,
            "modified_epoch_ms": modified_epoch_ms,
            "etag": current.get("etag"),
            "is_deleted": 0,
        }
        self._remove_stale_path_conflict(
            normalized_full_path=str(updated["normalized_full_path"]),
            allowed_media_ids={str(current["media_id"]), final_media_id},
        )
        self._db.upsert_media_record(updated)
        self._db.replace_media_id_references(current["media_id"], final_media_id)
        if current["media_id"] != final_media_id:
            self._db.remove_media_record(current["media_id"])
        logger.info("[RENAME] success old=%s new=%s", old_full_path, target_full_path)
        return self._row_to_media_dict(updated)

    def _remove_stale_path_conflict(
        self,
        *,
        normalized_full_path: str,
        allowed_media_ids: set[str],
    ) -> None:
        conflict = self._db.get_media_record_by_normalized_path(normalized_full_path)
        if conflict is None:
            return
        conflict_media_id = str(conflict["media_id"])
        if conflict_media_id in allowed_media_ids:
            return
        conflict_path = os.path.normpath(str(conflict["full_path"]))
        if os.path.exists(conflict_path):
            raise bad_request("A file or folder with the same name already exists")
        logger.info(
            "[RENAME] removing stale path conflict mediaId=%s path=%s",
            conflict_media_id,
            conflict_path,
        )
        self._db.remove_media_record(conflict_media_id)

    def apply_delete(self, items: list[dict[str, Any]], hard_delete: bool = False) -> int:
        target_ids: list[str] = []
        target_paths: list[str] = []
        deleted_count = 0

        for item in items:
            media_id = item.get("mediaId")
            path = item.get("path")
            record = self._db.get_media_record(media_id) if media_id else None
            if record is None and path:
                record = self._db.get_media_record_by_path(path)
            if record is None:
                raw_path = str(path or "").strip()
                if not raw_path or not os.path.isdir(raw_path):
                    continue

                normalized_folder = _normalize_path(raw_path)
                descendants = self._db.list_media_records(
                    folder_prefix=normalized_folder,
                    include_deleted=False,
                )
                deleted_count += 1
                target_ids.extend(str(row["media_id"]) for row in descendants)
                target_paths.extend(str(row["normalized_full_path"]) for row in descendants)

                if hard_delete and os.path.exists(raw_path):
                    shutil.rmtree(raw_path)
                continue

            target_ids.append(record["media_id"])
            target_paths.append(record["normalized_full_path"])
            deleted_count += 1
            if os.path.isdir(record["full_path"]):
                descendants = self._db.list_media_records(
                    folder_prefix=record["normalized_full_path"],
                    include_deleted=False,
                )
                target_ids.extend(str(row["media_id"]) for row in descendants)
                target_paths.extend(
                    str(row["normalized_full_path"]) for row in descendants
                )

            if hard_delete:
                full_path = record["full_path"]
                if os.path.exists(full_path):
                    if os.path.isdir(full_path):
                        shutil.rmtree(full_path)
                    else:
                        os.remove(full_path)

        if target_ids:
            deduped_ids = list(dict.fromkeys(target_ids))
            self._db.mark_deleted_by_ids(deduped_ids, is_deleted=True)
        elif target_paths:
            deduped_paths = list(dict.fromkeys(target_paths))
            self._db.mark_deleted_by_paths(deduped_paths, is_deleted=True)
        return deleted_count

    def organize_media_by_tags(
        self,
        *,
        library_root: str,
        media_ids: list[str] | None = None,
    ) -> dict[str, str]:
        moved: dict[str, str] = {}
        normalized_root = _normalize_path(library_root)
        candidate_media_ids = media_ids
        if not candidate_media_ids:
            candidate_media_ids = [
                str(row["media_id"])
                for row in self._db.list_media_records(
                    folder_prefix=normalized_root,
                    include_deleted=False,
                )
                if str(row.get("kind") or "") in {"image", "pdf"}
            ]

        for media_id in candidate_media_ids:
            current = self._db.get_media_record(media_id)
            if current is None or current.get("is_deleted"):
                continue

            source_path = os.path.normpath(current["full_path"])
            source_norm = _normalize_path(source_path)
            if source_norm != normalized_root and not source_norm.startswith(normalized_root + "\\"):
                continue

            tags = self.get_tags_for_media(current["media_id"])
            artist_names = _tag_names_for_category(tags, "artist")
            series_name = _pick_first_tag_name(tags, "series")
            destination_dir = self._calc_library_dest_dir(
                library_root=library_root,
                artist_names=artist_names,
                series_name=series_name,
            )
            file_name = os.path.basename(source_path)
            candidate_path = os.path.normpath(os.path.join(destination_dir, file_name))
            if _normalize_path(source_path) == _normalize_path(candidate_path):
                continue

            target_path = candidate_path
            if os.path.exists(candidate_path):
                if _same_file(source_path, candidate_path):
                    logger.info("[MOVE] skipped same-file old=%s new=%s", source_path, candidate_path)
                    continue
                target_path = _resolve_available_file_path(candidate_path)
                logger.info(
                    "[TAG-ORGANIZE] renamed duplicate target source=%s target=%s replacement=%s",
                    source_path,
                    candidate_path,
                    target_path,
                )

            updated = self.apply_rename(
                old_media_id=current["media_id"],
                new_media_id=None,
                old_path=source_path,
                new_path=target_path,
            )
            _remove_empty_ancestor_dirs(
                start_dir=os.path.dirname(source_path),
                stop_at=library_root,
            )
            moved[source_path] = updated["fullPath"]

        _remove_empty_legacy_author_dirs(library_root)

        return moved

    def _calc_library_dest_dir(
        self,
        *,
        library_root: str,
        artist_names: list[str],
        series_name: str | None,
    ) -> str:
        artist = _sanitize_dir_name(artist_names[0]) if len(artist_names) == 1 else None
        series = _sanitize_dir_name(series_name or "") if series_name else None

        if artist:
            return os.path.join(library_root, "\u4f5c\u8005", artist)

        if series:
            return os.path.join(library_root, "\u30b7\u30ea\u30fc\u30ba", series)

        return os.path.join(library_root, "\u4e0d\u660e")

    def _search_criteria(
        self,
        query: SearchQuery,
        folder_prefix: str | None,
    ) -> dict[str, Any] | None:
        """Translate a query for the store, or return None if nothing can match."""
        def normalized(values: list[str]) -> list[str]:
            return [name for name in map(_normalize_name, values) if name]

        def tag_names(category: str, needle: str) -> list[str]:
            return normalized(
                self._tag_aliases.equivalent_names(category, needle, partial=query.partial)
            )

        tag_filters: list[tuple[str, list[str], bool]] = []
        for category, needle in (
            ("artist", query.artist),
            ("series", query.series),
            ("character", query.character),
        ):
            if not needle:
                continue
            names = tag_names(category, needle)
            if not names:
                return None
            tag_filters.append((category, names, query.partial))

        media_type = None
        if query.media_type:
            names = tag_names("mediaType", query.media_type)
            if not names:
                return None
            media_type = (_normalize_name(query.media_type), names, query.partial)

        any_text = None
        if query.q:
            any_text = normalized(
                self._tag_aliases.equivalent_names_across_categories(query.q, partial=True)
            )
            if not any_text:
                return None

        return {
            "folder_prefix": folder_prefix,
            "kinds": [query.kind] if query.kind else ["image", "pdf"],
            "tag_filters": tag_filters,
            "media_type": media_type,
            "name": _normalize_name(query.name) if query.name else None,
            "name_partial": query.partial,
            "any_text": any_text,
        }

    def _row_to_media_dict(self, row: dict[str, Any]) -> dict[str, Any]:
        return {
            "mediaId": row["media_id"],
            "displayName": row["display_name"],
            "folderRaw": row["folder_raw"],
            "kind": row["kind"],
            "fullPath": row["full_path"],
            "sizeBytes": row["size_bytes"],
            "modifiedAt": _parse_datetime(row["modified_at"]),
            "mimeType": row["mime_type"],
            "etag": row["etag"],
            "isDeleted": bool(row["is_deleted"]),
            "modifiedEpochMs": _parse_epoch(row.get("modified_epoch_ms")),
        }

    def _reading_progress_row_to_dict(
        self,
        media: dict[str, Any],
        row: dict[str, Any],
    ) -> dict[str, Any]:
        total_pages = _parse_epoch(row.get("total_pages"))
        current_page = _parse_epoch(row.get("current_page"))
        if current_page is None or current_page < 1:
            current_page = 1
        if total_pages is not None and total_pages > 0 and current_page > total_pages:
            current_page = total_pages
        progress = _calc_progress_value(
            current_page,
            total_pages,
            _parse_float(row.get("progress")),
        )
        last_read_at = (
            _parse_datetime(row.get("last_read_at"))
            or _parse_datetime(row.get("updated_at"))
            or datetime.now(tz=timezone.utc)
        )
        updated_at = (
            _parse_datetime(row.get("updated_at"))
            or last_read_at
            or datetime.now(tz=timezone.utc)
        )
        media_id = str(media["media_id"])
        return {
            "mediaId": media_id,
            "title": str(media.get("display_name") or media_id),
            "folderRaw": str(media.get("folder_raw") or ""),
            "currentPage": current_page,
            "totalPages": total_pages if total_pages is not None and total_pages > 0 else None,
            "progress": progress,
            "lastReadAt": last_read_at,
            "updatedAt": updated_at,
            "thumbnailUrl": f"/media/{quote(media_id, safe='')}/thumb",
            "isBookmarked": bool(row.get("is_bookmarked")),
        }

    def _stats_row_to_dict(self, row: dict[str, Any] | None) -> dict[str, Any] | None:
        if row is None:
            return None
        added_at = _parse_datetime(row.get("added_at"))
        if added_at is None:
            return None
        return {
            "addedAt": added_at,
            "lastViewedAt": _parse_datetime(row.get("last_viewed_at")),
            "viewCount": _parse_epoch(row.get("view_count")) or 0,
        }

    def _ensure_stats_for_media_ids(self, media_ids: list[str]) -> dict[str, dict[str, Any]]:
        unique_ids = list(dict.fromkeys(str(media_id).strip() for media_id in media_ids if str(media_id).strip()))
        if not unique_ids:
            return {}
        self._db.ensure_media_stats(unique_ids, added_at=_utcnow_iso())
        raw_stats = self._db.list_media_stats(unique_ids)
        return {
            media_id: stats
            for media_id, stats in (
                (media_id, self._stats_row_to_dict(row))
                for media_id, row in raw_stats.items()
            )
            if stats is not None
        }

    def _attach_stats_to_media_items(
        self,
        items: list[dict[str, Any]],
    ) -> list[dict[str, Any]]:
        if not items:
            return items
        stats_by_media_id = self._ensure_stats_for_media_ids(
            [
                str(item.get("mediaId") or "")
                for item in items
                if str(item.get("kind") or "") == "pdf"
            ]
        )
        enriched: list[dict[str, Any]] = []
        for item in items:
            enriched_item = dict(item)
            media_id = str(enriched_item.get("mediaId") or "").strip()
            if media_id and str(enriched_item.get("kind") or "") == "pdf":
                enriched_item["stats"] = stats_by_media_id.get(media_id)
            else:
                enriched_item["stats"] = None
            enriched.append(enriched_item)
        return enriched









