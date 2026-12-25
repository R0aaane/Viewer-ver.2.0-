"""Decide which Hitomi galleries are already in the library.

The Web viewer used to make this decision in the browser, so names are handled
the way the browser did it: URL-style base names and JavaScript whitespace.
"""
from __future__ import annotations

import re
from collections.abc import Iterable


_JS_SPACE = "\t\n\v\f\r \u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff"
_TRIM = re.compile(f"^[{_JS_SPACE}\u0085]+|[{_JS_SPACE}\u0085]+\\Z")
_SEPARATORS = re.compile(f"[{_JS_SPACE}_\\-]+")
_DIGIT_RUNS = re.compile("[0-9]+")


def _root_length(path: str) -> int:
    if path.startswith("/"):
        return 1
    colon = path.find(":")
    if colon <= 0 or "/" in path[:colon]:
        return 0
    start = colon + 3 if path.startswith("//", colon + 1) else colon
    slash = path.find("/", start)
    return slash if slash > 0 else len(path)


def normalize_title(value: str) -> str:
    names = [part for part in value[_root_length(value):].split("/") if part]
    name = names[-1] if names else ""
    dot = name.rfind(".")
    if dot > 0 and name != "..":
        name = name[:dot]
    return _SEPARATORS.sub(" ", _TRIM.sub("", name).lower())


def imported_gallery_ids(
    candidates: Iterable[tuple[int, str]],
    media: Iterable[tuple[str, str]],
) -> set[int]:
    """Return candidate IDs found in media, given as (display name, full path).

    A gallery matches by its ID as a whole number in either value, or by title.
    """
    ids_by_number: dict[str, int] = {}
    ids_by_title: dict[str, set[int]] = {}
    for gallery_id, title in candidates:
        ids_by_number[str(gallery_id)] = gallery_id
        key = normalize_title(title)
        if key:
            ids_by_title.setdefault(key, set()).add(gallery_id)

    found: set[int] = set()
    for display_name, full_path in media:
        for number in _DIGIT_RUNS.findall(f"{display_name}\n{full_path}"):
            if number in ids_by_number:
                found.add(ids_by_number[number])
        if ids_by_title:
            found |= ids_by_title.get(normalize_title(display_name), set())
    return found
