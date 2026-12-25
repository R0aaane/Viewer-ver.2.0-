import gzip
import tempfile
import unittest
from pathlib import Path

from fastapi import FastAPI, Response
from fastapi.responses import FileResponse, JSONResponse, StreamingResponse
from fastapi.testclient import TestClient

from server.core.json_gzip import JsonGzipMiddleware


class JsonGzipTest(unittest.TestCase):
    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        big = b"x" * 5000
        json_file = Path(temp.name) / "manifest.json"
        json_file.write_text('{"a": "' + "b" * 5000 + '"}', encoding="utf-8")
        app = FastAPI()
        app.add_middleware(JsonGzipMiddleware)
        app.get("/list")(lambda: {"items": ["作品"] * 1000})
        app.get("/small")(lambda: {"ok": True})
        app.get("/error")(lambda: JSONResponse({"detail": "x" * 3000}, status_code=400))
        app.get("/image")(lambda: Response(big, media_type="image/webp"))
        app.get("/pdf")(lambda: Response(big, media_type="application/pdf"))
        app.get("/range")(lambda: Response(big, status_code=206, media_type="application/json"))
        app.get("/file")(lambda: FileResponse(json_file, media_type="application/json"))
        app.get("/stream")(
            lambda: StreamingResponse(iter([big, big]), media_type="application/json")
        )
        app.get("/etag")(lambda: JSONResponse({"a": "b" * 5000}, headers={"ETag": '"1"'}))
        app.get("/events")(
            lambda: StreamingResponse(iter([b"data: 1\n\n"]), media_type="text/event-stream")
        )
        self.http = TestClient(app)

    def raw(self, path: str, encoding: str = "gzip"):
        with self.http.stream("GET", path, headers={"Accept-Encoding": encoding}) as response:
            return response, b"".join(response.iter_raw())

    def test_json_is_compressed(self) -> None:
        for path, status in (("/list", 200), ("/error", 400)):
            response, body = self.raw(path)
            plain, plain_body = self.raw(path, "identity")
            self.assertEqual(response.status_code, status)
            self.assertEqual(response.headers["content-encoding"], "gzip")
            self.assertEqual(int(response.headers["content-length"]), len(body))
            self.assertIn("Accept-Encoding", response.headers["vary"])
            self.assertEqual(gzip.decompress(body), plain_body)
            self.assertNotIn("content-encoding", plain.headers)
            self.assertLess(len(body), len(plain_body) // 5)

    def test_everything_else_is_untouched(self) -> None:
        for path in ("/small", "/image", "/pdf", "/range", "/file", "/stream", "/etag", "/events"):
            with self.subTest(path):
                response, body = self.raw(path)
                plain, plain_body = self.raw(path, "identity")
                self.assertEqual(body, plain_body)
                self.assertNotIn("content-encoding", response.headers)
                self.assertEqual(
                    response.headers.get("content-length"), plain.headers.get("content-length")
                )


if __name__ == "__main__":
    unittest.main()
