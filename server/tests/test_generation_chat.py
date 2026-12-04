import copy
import io
import json
import time
import unittest
import uuid
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest.mock import Mock, patch

from fastapi import FastAPI, File, Form, UploadFile
from fastapi.testclient import TestClient
from PIL import Image
import requests

from server.api.routes_generation_chat import router
from server.services.generated_library import GeneratedLibrary
from server.services.generation_chat import GenerationChat
from server.services.generation_chat_planner import GenerationChatPlanner, Intent, ROLES
from server.services.generation_jobs import GenerationJobs, JobConflict
from server.services.gpu_coordinator import free_comfy
from server.tests.test_routes_generated import serve


class FixturePlanner:
    def __init__(self):
        self.contexts = []
        self.described = []

    def describe(self, reference, payload, progress):
        self.described.append((reference['source'], reference['page'], reference['target']))
        return {role: [role + ' description'] for role in ROLES} | {'warnings': []}

    def plan(self, context, progress):
        self.contexts.append(context)
        message = context['request']
        def changes(**values):
            return dict.fromkeys(ROLES) | values
        if message == 'どの人？':
            return Intent(reply='確認', question='ページ内の人物を指定してください', changes=changes(),
                          preset='', settings={}, negative=None)
        if message == '不正なモデル':
            return Intent(reply='案', question='', changes=changes(character='girl'),
                          preset='txt2img', settings={'checkpoint': 'unknown.safetensors'}, negative=None)
        if message == '画風だけ変更':
            return Intent(reply='画風を変更しました', question='', changes=changes(style='watercolor'),
                          preset='txt2img', settings={}, negative=None)
        return Intent(reply='生成案です', question='', changes={
            'character': 'black-haired girl', 'style': 'soft ink', 'pose': 'reaching out',
            'scene': 'quiet beach', 'constraints': 'keep blue eyes',
        }, preset='txt2img', settings={'steps': 24}, negative='blurry')


class GenerationChatTests(unittest.TestCase):
    def setUp(self):
        self.tmp = TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        source = self.root / 'output'
        source.mkdir()
        self.library = GeneratedLibrary(source, self.root / 'library')
        self.preset_path = self.root / 'presets.json'
        examples = Path(__file__).resolve().parents[1] / 'config' / 'comfy_presets.example.json'
        entries = json.loads(examples.read_text(encoding='utf-8'))
        combined = copy.deepcopy(entries[1])
        combined['id'] = 'combined'
        combined['chat'] = {'family': 'sdxl', 'references': {
            'character': {'parameter': 'character_image', 'kind': 'ip_adapter'},
            'pose': {'parameter': 'pose_image', 'kind': 'controlnet'},
        }}
        combined['workflow'].update({
            '100': {'class_type': 'LoadImage', 'inputs': {'image': 'placeholder.png'}},
            '101': {'class_type': 'LoadImage', 'inputs': {'image': 'placeholder.png'}},
            '102': {'class_type': 'FixturePoseAdapter', 'inputs': {'image': ['101', 0]}},
            '103': {'class_type': 'FixtureCharacterAdapter', 'inputs': {'image': ['100', 0]}},
        })
        for role, node in [('character', '100'), ('pose', '101')]:
            combined['parameters'][role + '_image'] = {
                'node': node, 'input': 'image', 'type': 'text', 'default': 'placeholder.png',
            }
        self.preset_path.write_text(json.dumps(entries + [combined]), encoding='utf-8')
        self.lora = entries[1]['parameters']['lora']['choices'][0]
        self.planner = FixturePlanner()
        self.comfy = FastAPI()
        self.uploads = {}
        self.disabled_nodes = set()

        @self.comfy.get('/object_info/{kind}')
        def schema(kind: str):
            return {} if kind in self.disabled_nodes else {kind: {'input': {}}}

        @self.comfy.post('/upload/image')
        async def upload(image: UploadFile = File(), subfolder: str = Form(), type: str = Form()):
            self.uploads[image.filename] = await image.read()
            return {'name': image.filename, 'type': type, 'subfolder': subfolder}

    @staticmethod
    def _picture(color):
        output = io.BytesIO()
        Image.new('RGB', (9, 9), color).save(output, format='PNG')
        return output.getvalue()

    def _chat(self, port):
        jobs = GenerationJobs(self.library, f'http://127.0.0.1:{port}', self.preset_path)
        self.addCleanup(jobs.http.close)
        chat = GenerationChat(jobs, self.planner)
        self.addCleanup(chat.close)
        return chat

    def _wait(self, chat, session, state):
        deadline = time.monotonic() + 8
        while time.monotonic() < deadline:
            updated = chat.get(session['id'])
            turn = updated['turns'][-1]
            if turn['state'] not in ('planning', 'submitting'):
                self.assertEqual(turn['state'], state, turn)
                return updated, turn
            time.sleep(0.03)
        self.fail('chat operation timed out')

    def _attach(self, chat, session, role, color, *, authors=None, target='', page=1):
        return chat.reference(session['id'], session['revision'], role, {
            'source': role + '.pdf', 'title': role, 'page': page, 'target': target,
            'authors': authors or [], 'author': None,
        }, self._picture(color))

    def _send(self, chat, session, text, state='ready'):
        request_id = uuid.uuid4().hex
        chat.send(session['id'], session['revision'], text, request_id)
        replay = chat.send(session['id'], session['revision'], text, request_id)
        self.assertEqual(replay['turns'][-1]['id'], request_id)
        return self._wait(chat, session, state)

    def test_combines_independent_refs_lora_and_persisted_partial_edits(self):
        with serve(self.comfy) as port:
            chat = self._chat(port)
            session = chat.create()
            chat.save_lora({'artist': '作者A', 'family': 'sdxl', 'lora': self.lora,
                            'trigger': 'artist_token', 'modelStrength': 0.55, 'clipStrength': 0.7})
            session = self._attach(chat, session, 'character', 'red', target='左の人', page=2)
            session = self._attach(chat, session, 'style', 'green', authors=['作者A', '作者B'], page=5)
            session = self._attach(chat, session, 'pose', 'blue', page=11)
            session, _ = self._send(chat, session, '別の作者の絵柄で', 'question')
            self.assertEqual(self.planner.described, [])
            session = chat.select_author(session['id'], session['revision'], '作者A')
            session, draft = self._send(chat, session, 'この条件で描いて')
            plan = draft['plan']
            self.assertEqual(plan['preset'], 'combined')
            self.assertEqual(plan['parameters']['lora_model_strength'], 0.55)
            self.assertIn('artist_token', plan['parameters']['positive'])
            self.assertEqual(plan['techniques'], {
                'character': 'ip_adapter', 'style': 'description', 'pose': 'controlnet',
            })
            self.assertEqual(self.planner.described, [
                ('character.pdf', 2, '左の人'), ('style.pdf', 5, ''), ('pose.pdf', 11, ''),
            ])
            self.assertEqual(self.uploads, {})
            with self.assertRaises(ValueError):
                chat.approve(session['id'], draft['id'], session['revision'], {'pose_image': '../bad.png'})
            chat.approve(session['id'], draft['id'], session['revision'], {'steps': 31})
            session, submitted = self._wait(chat, session, 'submitted')
            job = chat.jobs.get(submitted['jobId'], include_parameters=True)
            self.assertEqual(job['parameters']['steps'], 31)
            self.assertTrue(job['parameters']['character_image'].startswith('pdf_viewer_chat/'))
            self.assertNotEqual(job['parameters']['pose_image'], job['parameters']['character_image'])
            self.assertEqual(len(self.uploads), 2)
            chat.approve(session['id'], draft['id'], 0, {})
            self.assertEqual(len(chat.jobs.list()), 1)

            restarted = self._chat(port)
            session, revised = self._send(restarted, session, '画風だけ変更')
            self.assertEqual(revised['plan']['conditions']['style'], 'watercolor')
            self.assertEqual(revised['plan']['conditions']['character'], plan['conditions']['character'])
            self.assertEqual(revised['plan']['conditions']['pose'], plan['conditions']['pose'])
            self.assertEqual(revised['plan']['conditions']['constraints'], plan['conditions']['constraints'])
            self.assertEqual(revised['plan']['references'], plan['references'])
            self.assertEqual(revised['plan']['parameters']['steps'], 31)
            self.assertEqual(len(self.planner.described), 3)

    def test_falls_back_on_missing_nodes_and_rejects_invalid_settings_or_stale_refs(self):
        self.disabled_nodes.add('FixturePoseAdapter')
        with serve(self.comfy) as port:
            chat = self._chat(port)
            session = self._attach(chat, chat.create(), 'style', 'green', authors=['作者A'])
            session = self._attach(chat, session, 'character', 'red')
            session = self._attach(chat, session, 'pose', 'blue')
            chat.save_lora({'artist': '作者A', 'family': 'sdxl', 'lora': self.lora,
                            'trigger': '', 'modelStrength': 0.5, 'clipStrength': 0.5})
            session, draft = self._send(chat, session, '最初の案')
            self.assertEqual(draft['plan']['preset'], 'txt2img-lora')
            self.assertEqual(draft['plan']['techniques']['pose'], 'description')
            changed = chat.remove_reference(session['id'], session['revision'], 'pose')
            with self.assertRaises(JobConflict):
                chat.approve(session['id'], draft['id'], changed['revision'], {})
            session, question = self._send(chat, changed, 'どの人？', 'question')
            self.assertIn('人物を指定', question['reply'])
            _, failed = self._send(chat, session, '不正なモデル', 'failed')
            self.assertIn('互換性', failed['error'])
            self.assertEqual(chat.jobs.list(), [])

    def test_api_requires_token_and_accepts_reference_metadata(self):
        chat = self._chat(8188)
        app = FastAPI()
        app.state.settings = SimpleNamespace(auth_token='fixture-token')
        app.state.generation_chat = chat
        app.include_router(router)
        endpoint = '/generated/chat'
        connection = TestClient(app, client=('127.0.0.1', 4000))
        self.assertEqual(connection.get(endpoint + '/sessions').status_code, 401)
        connection.headers['Authorization'] = 'Bearer fixture-token'
        session = connection.post(endpoint + '/sessions').json()
        capabilities = endpoint + '/reference-workflows'
        self.assertEqual(connection.get(capabilities, params={'roles': ['character', 'pose']}).json(),
                         {'available': True})
        self.assertEqual(connection.get(capabilities, params={'roles': 'character'}).json(),
                         {'available': False})
        response = connection.put(endpoint + '/sessions/' + session['id'] + '/references/style',
                                  data={'revision': 0, 'metadata': json.dumps({
                                      'source': 'pdf', 'page': 2, 'title': '作者PDF', 'authors': ['作者A'],
                                  })}, files={'image': ('page.png', self._picture('red'), 'image/png')})
        self.assertEqual(response.status_code, 200, response.text)
        self.assertEqual(response.json()['references']['style']['authors'], ['作者A'])
        remote = TestClient(app, client=('192.0.2.1', 4000), headers=connection.headers)
        self.assertEqual(remote.get(endpoint + '/sessions').status_code, 503)

    def test_ollama_uses_schema_and_validates_response(self):
        analysis = SimpleNamespace(model='test-instruct', num_gpu=0,
                                   url='http://127.0.0.1:11434', gpu_path=self.root / 'gpu.sqlite')
        planner = GenerationChatPlanner(analysis, 'http://127.0.0.1:8188')
        content = {'reply': '生成案', 'question': '', 'changes': dict.fromkeys(ROLES) | {'character': 'cat'},
                   'preset': '', 'settings': {}, 'negative': None}
        with patch('server.services.generation_chat_planner.requests.Session') as session:
            http = session.return_value.__enter__.return_value
            http.post.return_value.json.return_value = {'message': {'content': json.dumps(content)}}
            result = planner.plan({'request': '猫を描いて'}, lambda stage: None)
            self.assertEqual(result.changed_conditions(), {'character': 'cat'})
            self.assertIn('properties', http.post.call_args.kwargs['json']['format'])
            content['changes'] = {'invented-role': 'cat'}
            http.post.return_value.json.return_value = {'message': {'content': json.dumps(content)}}
            with self.assertRaises(ValueError):
                planner.plan({'request': '猫を描いて'}, lambda stage: None)

    def test_offline_comfy_requires_confirmed_refusal_before_gpu_handoff(self):
        http = Mock()
        http.get.side_effect = requests.ConnectTimeout('initial HTTP probe')
        with patch('server.services.gpu_coordinator.socket.create_connection',
                   side_effect=ConnectionRefusedError) as probe:
            self.assertIsNone(free_comfy(http, 'http://127.0.0.1:8188', lambda stage: None))
            probe.assert_called_once_with(('127.0.0.1', 8188), timeout=3)
        with patch('server.services.gpu_coordinator.socket.create_connection', side_effect=TimeoutError):
            with self.assertRaises(requests.ConnectTimeout):
                free_comfy(http, 'http://127.0.0.1:8188', lambda stage: None)
