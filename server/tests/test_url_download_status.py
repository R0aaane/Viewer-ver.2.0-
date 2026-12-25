import asyncio
import json
import os
import socket
import tempfile
import threading
import time
import unittest
from types import SimpleNamespace

import uvicorn
from fastapi import FastAPI
from fastapi.testclient import TestClient

from server import main
from server.api import routes_actions
from server.api.routes_actions import router
from server.services.auth_service import require_bearer_token
from server.services.private_access import PrivateAccessMiddleware
from server.services.url_download_service import (
    UrlDownloadError,
    UrlDownloadOptions,
    UrlDownloadResult,
    UrlDownloadService,
)


class _Downloads:
    def __init__(self, action) -> None:
        self.action = action

    async def download_url(self, *, on_event, destination_folder, **_):
        return await self.action(on_event)


def _app(folder, action) -> FastAPI:
    app = FastAPI()
    app.add_middleware(PrivateAccessMiddleware, allowed_networks=['127.0.0.0/8'], allowed_origins=[])
    app.middleware('http')(main.record_client_app_version)
    app.include_router(router)
    app.state.settings = SimpleNamespace(media_roots=[folder], auth_token='test')
    app.state.url_download_service = _Downloads(action)
    app.dependency_overrides[require_bearer_token] = lambda: None
    return app


class UrlDownloadStatusTest(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.folder = directory.name

    def client(self, action) -> TestClient:
        return TestClient(
            _app(self.folder, action), client=('127.0.0.1', 1), raise_server_exceptions=False
        )

    def post(self, client, request_id='r1', **body):
        return client.post('/download-url', json={
            'requestId': request_id, 'folderRaw': self.folder, 'url': 'https://example.test/1', **body,
        })

    def status(self, client, request_id='r1'):
        return client.get('/download-url/status', params={'requestId': request_id}).json()

    def test_completed_import_keeps_final_counts(self) -> None:
        async def action(on_event):
            return UrlDownloadResult(skipped_count=2, failed_count=1, total_count=3, completed_count=3)

        client = self.client(action)
        response = self.post(client).json()
        status = self.status(client)
        self.assertEqual((status['state'], status['status']), ('completed', '完了'))
        self.assertEqual(status['result'], response)
        self.assertEqual((status['skipped'], status['failed'], status['total']), (2, 1, 3))

    def test_unknown_request_keeps_the_existing_answer(self) -> None:
        status = self.status(self.client(None), 'missing')
        self.assertEqual((status['state'], status['status']), ('unknown', 'ホスト応答待ち'))

    def test_every_failure_is_recorded(self) -> None:
        async def rejected(on_event):
            raise UrlDownloadError('download failed')

        async def crashed(on_event):
            raise RuntimeError('boom')

        client = self.client(rejected)
        self.assertEqual(self.post(client).status_code, 400)
        status = self.status(client)
        self.assertEqual((status['state'], status['status']), ('failed', '失敗: download failed'))

        client = self.client(crashed)
        self.assertEqual(self.post(client).status_code, 500)
        self.assertEqual((self.status(client)['state'], self.status(client)['error']), ('failed', 'boom'))

        for body in ({'url': ''}, {'folderRaw': os.path.join(self.folder, 'missing')}):
            with self.subTest(body=body):
                self.assertEqual(self.post(client, 'r2', **body).status_code, 400)
                self.assertEqual(self.status(client, 'r2')['state'], 'failed')

    def test_only_old_finished_records_are_dropped(self) -> None:
        request = SimpleNamespace(app=SimpleNamespace(state=SimpleNamespace()))
        put = routes_actions._set_url_download_status
        put(request, 'running', status='x')
        for index in range(routes_actions._MAX_FINISHED_URL_DOWNLOADS + 5):
            put(request, f'done-{index}', status='x', state='completed')
        store = request.app.state.url_download_statuses
        self.assertIn('running', store)
        self.assertNotIn('done-4', store)
        self.assertIn('done-5', store)
        self.assertEqual(len(store), routes_actions._MAX_FINISHED_URL_DOWNLOADS + 1)

    def test_import_finishes_after_the_browser_disconnects(self) -> None:
        started = threading.Event()
        release = threading.Event()

        async def action(on_event):
            await on_event({'status': 'downloading', 'total': 12, 'completed': 5})
            started.set()
            while not release.is_set():
                await asyncio.sleep(0.01)
            return UrlDownloadResult(skipped_count=12, total_count=12, completed_count=12)

        server = uvicorn.Server(uvicorn.Config(_app(self.folder, action), port=0, log_level='error'))
        thread = threading.Thread(target=server.run)
        thread.start()
        try:
            while not server.started:
                time.sleep(0.01)
            port = server.servers[0].sockets[0].getsockname()[1]
            body = json.dumps({
                'requestId': 'gone', 'folderRaw': self.folder, 'url': 'https://example.test/1',
            }).encode()
            browser = socket.create_connection(('127.0.0.1', port))
            browser.sendall(
                b'POST /download-url HTTP/1.1\r\nHost: localhost\r\n'
                b'Content-Type: application/json\r\nContent-Length: '
                + str(len(body)).encode() + b'\r\n\r\n' + body
            )
            self.assertTrue(started.wait(5))
            browser.close()
            time.sleep(0.3)
            status = self.fetch(port)
            self.assertEqual((status['state'], status['completed'], status['total']), ('running', 5, 12))
            release.set()
            deadline = time.monotonic() + 5
            while self.fetch(port)['state'] == 'running' and time.monotonic() < deadline:
                time.sleep(0.02)
            status = self.fetch(port)
            self.assertEqual((status['state'], status['result']['skippedCount']), ('completed', 12))
        finally:
            release.set()
            server.should_exit = True
            thread.join(10)

    def fetch(self, port):
        with socket.create_connection(('127.0.0.1', port)) as connection:
            connection.sendall(
                b'GET /download-url/status?requestId=gone HTTP/1.1\r\n'
                b'Host: localhost\r\nConnection: close\r\n\r\n'
            )
            data = b''.join(iter(lambda: connection.recv(65536), b''))
        return json.loads(data.split(b'\r\n\r\n', 1)[1])


class BatchProgressTest(unittest.IsolatedAsyncioTestCase):
    async def test_batches_label_their_events_without_changing_existing_fields(self) -> None:
        class Service(UrlDownloadService):
            async def _run_with_launcher(self, *, on_event, **_):
                on_event({'type': 'progress', 'total': 40, 'completed': 3, 'status': 'downloading'})
                return UrlDownloadResult(imported_count=1)

        events: list[dict] = []
        await Service()._run_launcher_batches(
            launcher_urls=['a', 'b', 'c'],
            destination_folder='unused',
            options=UrlDownloadOptions(parallel_downloads=2),
            has_favorite_sources=False,
            on_event=events.append,
        )
        self.assertEqual(
            [(e.get('unit'), e['batch'], e['batch_count'], e['total'], e['completed'], e['status']) for e in events],
            [('batch', 1, 2, 2, 0, 'URL batch 1/2'), (None, 1, 2, 40, 3, 'downloading'),
             ('batch', 2, 2, 2, 1, 'URL batch 2/2'), (None, 2, 2, 40, 3, 'downloading')],
        )


if __name__ == '__main__':
    unittest.main()
