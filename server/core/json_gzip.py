from __future__ import annotations

import gzip

from starlette.datastructures import Headers, MutableHeaders


class JsonGzipMiddleware:
    """Compress complete JSON answers of the API.

    Images, PDFs, ranges, streamed answers and files pass through untouched.
    """

    def __init__(self, app, minimum_size: int = 1024, compresslevel: int = 3) -> None:
        self.app = app
        self.minimum_size = minimum_size
        self.compresslevel = compresslevel

    async def __call__(self, scope, receive, send) -> None:
        if scope["type"] != "http" or "gzip" not in Headers(scope=scope).get("accept-encoding", ""):
            await self.app(scope, receive, send)
            return

        held_start = None

        async def compressing_send(message) -> None:
            nonlocal held_start
            if message["type"] == "http.response.start":
                headers = Headers(raw=message["headers"])
                if (
                    message["status"] not in (204, 206, 304)
                    and headers.get("content-type", "").split(";")[0] == "application/json"
                    and "content-encoding" not in headers
                    # Files carry a validator for their uncompressed bytes.
                    and "etag" not in headers
                ):
                    held_start = message
                    return
            elif held_start is not None:
                start, held_start = held_start, None
                body = message.get("body", b"")
                if not message.get("more_body", False) and len(body) >= self.minimum_size:
                    body = gzip.compress(body, compresslevel=self.compresslevel, mtime=0)
                    message = {**message, "body": body}
                    headers = MutableHeaders(raw=list(start["headers"]))
                    headers["Content-Encoding"] = "gzip"
                    headers["Content-Length"] = str(len(body))
                    headers.add_vary_header("Accept-Encoding")
                    start = {**start, "headers": headers.raw}
                await send(start)
            await send(message)

        await self.app(scope, receive, compressing_send)
