from fastapi import FastAPI
from fastapi.testclient import TestClient

from server.web_static import NO_CACHE_HEADER_VALUE, mount_web_build


def _write_build(tmp_path):
    (tmp_path / "index.html").write_text("<html><body>web app</body></html>", encoding="utf-8")
    (tmp_path / "main.dart.js").write_text("console.log('ok');", encoding="utf-8")


def test_mount_web_build_serves_index_and_assets(tmp_path):
    _write_build(tmp_path)
    app = FastAPI()

    mounted = mount_web_build(app, tmp_path)

    assert mounted is True
    client = TestClient(app)
    index_response = client.get("/")
    assert index_response.status_code == 200
    assert "web app" in index_response.text

    asset_response = client.get("/main.dart.js")
    assert asset_response.status_code == 200
    assert "console.log" in asset_response.text


def test_mount_web_build_marks_entry_files_as_no_cache(tmp_path):
    _write_build(tmp_path)
    app = FastAPI()
    mount_web_build(app, tmp_path)

    client = TestClient(app)

    index_response = client.get("/")
    assert index_response.headers["cache-control"] == NO_CACHE_HEADER_VALUE
    assert "clear-site-data" not in index_response.headers

    main_response = client.get("/main.dart.js")
    assert main_response.headers["cache-control"] == "no-cache"
    assert "clear-site-data" not in main_response.headers

    etag = main_response.headers["etag"]
    unchanged = client.get("/main.dart.js", headers={"If-None-Match": etag})
    assert unchanged.status_code == 304

    (tmp_path / "main.dart.js").write_text("console.log('new build');", encoding="utf-8")
    changed = client.get("/main.dart.js", headers={"If-None-Match": etag})
    assert changed.status_code == 200
    assert "new build" in changed.text


def test_web_bundle_supports_gzip_and_conditional_requests(tmp_path):
    _write_build(tmp_path)
    source = "console.log('ok');" * 500
    (tmp_path / "main.dart.js").write_text(source, encoding="utf-8")
    app = FastAPI()
    mount_web_build(app, tmp_path)
    client = TestClient(app)

    compressed = client.get("/main.dart.js", headers={"Accept-Encoding": "gzip"})
    plain = client.get("/main.dart.js", headers={"Accept-Encoding": "identity"})
    assert compressed.headers["content-encoding"] == "gzip"
    assert "content-encoding" not in plain.headers
    assert compressed.text == plain.text == source
    assert compressed.headers["etag"] == plain.headers["etag"]

    cached = client.get(
        "/main.dart.js",
        headers={"Accept-Encoding": "gzip", "If-None-Match": compressed.headers["etag"]},
    )
    assert cached.status_code == 304
    assert "accept-encoding" in cached.headers["vary"].lower()
    ranged = client.get("/main.dart.js", headers={"Range": "bytes=0-9", "Accept-Encoding": "gzip"})
    assert ranged.status_code == 206
    assert "content-encoding" not in ranged.headers
    assert ranged.text == source[:10]


def test_bundled_fonts_are_compressed_and_revalidated(tmp_path):
    _write_build(tmp_path)
    fonts = tmp_path / "assets" / "assets" / "fonts"
    fonts.mkdir(parents=True)
    source = b"\x00\x01\x00\x00" + b"glyph" * 1000
    (fonts / "NotoSansJP-Regular.ttf").write_bytes(source)
    app = FastAPI()
    mount_web_build(app, tmp_path)
    client = TestClient(app)
    url = "/assets/assets/fonts/NotoSansJP-Regular.ttf"

    first = client.get(url, headers={"Accept-Encoding": "gzip"})
    assert first.headers["content-encoding"] == "gzip"
    assert first.headers["cache-control"] == "private, no-cache"
    assert first.content == source
    cached = client.get(
        url, headers={"Accept-Encoding": "gzip", "If-None-Match": first.headers["etag"]}
    )
    assert cached.status_code == 304


def test_mount_web_build_falls_back_for_spa_routes(tmp_path):
    _write_build(tmp_path)
    app = FastAPI()
    mount_web_build(app, tmp_path)

    client = TestClient(app)
    response = client.get("/viewer/item/123")

    assert response.status_code == 200
    assert "web app" in response.text
    assert response.headers["cache-control"] == NO_CACHE_HEADER_VALUE


def test_mount_web_build_keeps_api_like_paths_as_404(tmp_path):
    _write_build(tmp_path)
    app = FastAPI()
    mount_web_build(app, tmp_path)

    client = TestClient(app)
    response = client.get("/media/unknown/path")

    assert response.status_code == 404
    assert "web app" not in response.text


def test_mount_web_build_returns_false_when_build_is_missing(tmp_path):
    app = FastAPI()

    mounted = mount_web_build(app, tmp_path)

    assert mounted is False
