"""Local generation conversations and their immutable reference snapshots."""
import hashlib
import json
import logging
import secrets
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing

from server.services.generation_chat_planner import ROLES
from server.services.generation_chat_workflows import (
    catalog, choose_workflow, compatible_workflows, installed_reference_workflows, prepare_workflow,
)
from server.services.generation_jobs import JobConflict
from server.services.image_prompt_service import normalize_prompt_image

logger = logging.getLogger(__name__)
_BUSY = ('planning', 'submitting')
_IMAGE_LIMIT = 10 * 1024 * 1024
_MAX_TURNS = 100


class GenerationChat:
    def __init__(self, jobs, planner):
        self.jobs = jobs
        self.planner = planner
        self.executor = ThreadPoolExecutor(max_workers=1, thread_name_prefix='generation-chat')
        with closing(self.jobs.library.connect()) as db, db:
            db.executescript("""
                CREATE TABLE IF NOT EXISTS generation_chat_sessions (
                    id TEXT PRIMARY KEY, revision INTEGER NOT NULL,
                    updated REAL NOT NULL, body TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS generation_chat_images (
                    digest TEXT PRIMARY KEY, image BLOB NOT NULL
                );
                CREATE TABLE IF NOT EXISTS generation_chat_descriptions (
                    digest TEXT NOT NULL, focus TEXT NOT NULL, body TEXT NOT NULL,
                    PRIMARY KEY (digest, focus)
                );
                CREATE TABLE IF NOT EXISTS generation_chat_loras (
                    artist TEXT NOT NULL, family TEXT NOT NULL, body TEXT NOT NULL,
                    PRIMARY KEY (artist, family)
                );
            """)
            for row in db.execute("""
                SELECT * FROM generation_chat_sessions
                WHERE json_extract(body, '$.turns[#-1].state') IN ('planning', 'submitting')
            """).fetchall():
                body = json.loads(row['body'])
                turn = body['turns'][-1]
                turn.update(state='ready' if turn['state'] == 'submitting' else 'failed',
                            error='ローカルワーカーが再起動しました。もう一度お試しください')
                self._save(db, row['id'], body)

    def close(self):
        self.executor.shutdown(wait=True)

    def list(self, before=None):
        with closing(self.jobs.library.connect()) as db:
            rows = db.execute("""
                SELECT id, updated, json_extract(body, '$.title') AS title
                FROM generation_chat_sessions WHERE updated < ? ORDER BY updated DESC LIMIT 50
            """, (before if before is not None else float('inf'),))
            return [dict(row) for row in rows]

    def create(self):
        identifier = uuid.uuid4().hex
        body = {'title': '新しい会話', 'references': {}, 'turns': []}
        with closing(self.jobs.library.connect()) as db, db:
            db.execute('INSERT INTO generation_chat_sessions VALUES (?, 0, ?, ?)',
                       (identifier, time.time(), json.dumps(body)))
        return self.get(identifier)

    def get(self, identifier):
        with closing(self.jobs.library.connect()) as db:
            row, body = self._read(db, identifier)
            ids = [turn['jobId'] for turn in body['turns'] if 'jobId' in turn]
            if ids:
                marks = ','.join('?' for _ in ids)
                records = db.execute(f'SELECT * FROM generation_jobs WHERE id IN ({marks})', ids)
                jobs = {record['id']: self.jobs._public(record) for record in records}
                for turn in body['turns']:
                    if 'jobId' in turn:
                        turn['job'] = jobs.get(turn['jobId'])
            return body | {'id': identifier, 'revision': row['revision']}

    @staticmethod
    def _read(db, identifier, revision=None, *, editable=False):
        row = db.execute('SELECT * FROM generation_chat_sessions WHERE id=?', (identifier,)).fetchone()
        if row is None:
            raise KeyError(identifier)
        body = json.loads(row['body'])
        if revision is not None and row['revision'] != revision:
            raise JobConflict('会話が更新されています。読み直してから操作してください')
        if editable and body['turns'] and body['turns'][-1]['state'] in _BUSY:
            raise JobConflict('解析または生成準備が終わるまでお待ちください')
        return row, body

    @staticmethod
    def _save(db, identifier, body):
        db.execute('UPDATE generation_chat_sessions SET revision=revision+1, updated=?, body=? WHERE id=?',
                   (time.time(), json.dumps(body, ensure_ascii=False, allow_nan=False), identifier))

    def reference(self, identifier, revision, role, metadata, payload):
        if len(payload) > _IMAGE_LIMIT:
            raise ValueError('参照画像は10 MBまでです')
        metadata = dict(metadata)
        metadata['authors'] = list(dict.fromkeys(author.strip() for author in metadata['authors'] if author.strip()))
        if metadata['author'] is not None:
            metadata['author'] = metadata['author'].strip()
        image = normalize_prompt_image(payload)
        digest = hashlib.sha256(image).hexdigest()
        if metadata['author'] and metadata['author'] not in metadata['authors']:
            raise ValueError('参照元の作者タグから選択してください')
        with closing(self.jobs.library.connect()) as db, db:
            db.execute('BEGIN IMMEDIATE')
            _, body = self._read(db, identifier, revision, editable=True)
            db.execute('INSERT OR IGNORE INTO generation_chat_images (digest, image) VALUES (?, ?)', (digest, image))
            body['references'][role] = metadata | {'digest': digest}
            self._save(db, identifier, body)
        return self.get(identifier)

    def remove_reference(self, identifier, revision, role):
        with closing(self.jobs.library.connect()) as db, db:
            db.execute('BEGIN IMMEDIATE')
            _, body = self._read(db, identifier, revision, editable=True)
            body['references'].pop(role, None)
            self._save(db, identifier, body)
        return self.get(identifier)

    def select_author(self, identifier, revision, author):
        with closing(self.jobs.library.connect()) as db, db:
            db.execute('BEGIN IMMEDIATE')
            _, body = self._read(db, identifier, revision, editable=True)
            style = body['references'].get('style')
            if not style or (author and author not in style['authors']):
                raise ValueError('画風の参照元から作者を選んでください')
            style['author'] = author
            self._save(db, identifier, body)
        return self.get(identifier)

    def loras(self):
        options = {}
        for workflow in catalog(self.jobs.presets).values():
            choices = workflow['parameters'].get(workflow['loraKey'], {}).get('choices', [])
            if choices:
                options.setdefault(workflow['family'], set()).update(choices)
        with closing(self.jobs.library.connect()) as db:
            mappings = [json.loads(row['body']) for row in db.execute(
                'SELECT body FROM generation_chat_loras ORDER BY artist, family')]
        return {'options': {family: sorted(names) for family, names in options.items()}, 'items': mappings}

    def save_lora(self, data):
        data['artist'] = data['artist'].strip()
        if not data['artist']:
            raise ValueError('作者タグを入力してください')
        if data['lora'] not in self.loras()['options'].get(data['family'], []):
            raise ValueError('このモデル系列で使用可能なLoRAを選んでください')
        with closing(self.jobs.library.connect()) as db, db:
            db.execute('INSERT OR REPLACE INTO generation_chat_loras VALUES (?, ?, ?)',
                       (data['artist'].casefold(), data['family'], json.dumps(data, ensure_ascii=False)))
        return self.loras()

    def remove_lora(self, artist, family):
        with closing(self.jobs.library.connect()) as db, db:
            db.execute('DELETE FROM generation_chat_loras WHERE artist=? AND family=?',
                       (artist.strip().casefold(), family))
        return self.loras()

    def has_reference_workflow(self, roles):
        return any(workflow['references'] and set(workflow['references']) <= set(roles)
                   for workflow in catalog(self.jobs.presets).values())

    @staticmethod
    def _check_available(db):
        if db.execute("""
            SELECT 1 FROM generation_chat_sessions
            WHERE json_extract(body, '$.turns[#-1].state') IN ('planning', 'submitting')
            LIMIT 1
        """).fetchone():
            raise JobConflict('別の会話で解析または生成を準備中です')

    def send(self, identifier, revision, message, request_id):
        message = message.strip()
        if not message:
            raise ValueError('生成したい内容を入力してください')
        with closing(self.jobs.library.connect()) as db, db:
            db.execute('BEGIN IMMEDIATE')
            _, body = self._read(db, identifier)
            previous_request = next((turn for turn in body['turns'] if turn['id'] == request_id), None)
            if previous_request:
                if previous_request['message'] != message:
                    raise JobConflict('同じ送信IDの内容が変更されています')
                return self.get(identifier)
            self._read(db, identifier, revision, editable=True)
            self._check_available(db)
            if len(body['turns']) >= _MAX_TURNS:
                raise ValueError('この会話の上限に達しました。新しい会話を始めてください')
            if not body['turns']:
                body['title'] = message[:60]
            body['turns'].append({'id': request_id, 'message': message,
                                  'state': 'planning', 'stage': 'queued'})
            self._save(db, identifier, body)
        self.executor.submit(self._run_plan, identifier, request_id)
        return self.get(identifier)

    def _update_turn(self, identifier, turn_id, **changes):
        with closing(self.jobs.library.connect()) as db, db:
            db.execute('BEGIN IMMEDIATE')
            _, body = self._read(db, identifier)
            turn = body['turns'][-1]
            if turn['id'] != turn_id:
                raise JobConflict('生成案が更新されています')
            if all(turn.get(key) == value for key, value in changes.items()):
                return
            turn.update(changes)
            self._save(db, identifier, body)

    def _describe(self, reference, progress):
        digest = reference['digest']
        target = reference['target']
        with closing(self.jobs.library.connect()) as db:
            cached = db.execute('SELECT body FROM generation_chat_descriptions WHERE digest=? AND focus=?',
                                (digest, target)).fetchone()
            if cached is not None:
                return json.loads(cached['body'])
            payload = db.execute('SELECT image FROM generation_chat_images WHERE digest=?', (digest,)).fetchone()['image']
        result = self.planner.describe(reference, payload, progress)
        with closing(self.jobs.library.connect()) as db, db:
            db.execute('INSERT OR REPLACE INTO generation_chat_descriptions VALUES (?, ?, ?)',
                       (digest, target, json.dumps(result, ensure_ascii=False)))
        return result

    def _run_plan(self, identifier, turn_id):
        def progress(stage):
            self._update_turn(identifier, turn_id, stage=stage)

        try:
            with closing(self.jobs.library.connect()) as db:
                _, body = self._read(db, identifier)
                style = body['references'].get('style', {})
                author = style.get('author')
                if author is None and len(style.get('authors', [])) > 1:
                    self._update_turn(identifier, turn_id, state='question',
                                      reply='画風の参照に複数の作者タグがあります。画風の欄で作者を選び、指示をもう一度送ってください。')
                    return
                if author is None:
                    author = next(iter(style.get('authors', [])), '')
                mappings = {row['family']: json.loads(row['body']) for row in db.execute(
                    'SELECT family, body FROM generation_chat_loras WHERE artist=?', (author.casefold(),))}
            references = {}
            for role, ref in body['references'].items():
                progress('analyzing_' + role)
                description = self._describe(ref, progress)
                references[role] = {
                    'title': ref['title'], 'page': ref['page'], 'target': ref['target'],
                    'description': description[role][:24], 'warnings': description['warnings'][:5],
                }
                if role == 'style':
                    references[role]['author'] = author
            workflows = catalog(self.jobs.presets)
            history = body['turns'][:-1]
            previous = next((turn['plan'] for turn in reversed(history) if 'plan' in turn), {})
            eligible = installed_reference_workflows(
                self.jobs, compatible_workflows(workflows, references.keys(), mappings),
            )
            if not eligible:
                raise ValueError('利用できる生成プリセットがありません。ComfyUIとプリセット設定を確認してください')
            context = {
                'request': body['turns'][-1]['message'],
                'history': [{'user': turn['message'][:600], 'assistant': turn.get('reply', '')[:400]}
                            for turn in history[-5:]],
                'currentConditions': previous.get('conditions', {}),
                'reviewedPositive': previous.get('parameters', {}).get('positive')
                if 'positive' in previous.get('manual', []) else None,
                'currentPreset': previous.get('preset', ''),
                'currentSettings': {key: value for key, value in previous.get('parameters', {}).items()
                                    if key in _PLANNER_SETTINGS},
                'references': references,
                'referenceChanges': [role for role in ROLES if
                                     body['references'].get(role) != previous.get('references', {}).get(role)],
                'presets': [_planner_preset(workflow) for workflow, _ in list(eligible.values())[:12]],
            }
            intent = self.planner.plan(context, progress)
            if intent.question:
                self._update_turn(identifier, turn_id, state='question', reply=intent.question)
                return
            if intent.preset and intent.preset not in eligible:
                raise ValueError('AIが利用できないプリセットを選びました。もう一度お試しください')
            workflow, mapping = choose_workflow(eligible, intent.preset, previous.get('preset'), intent.settings)
            plan = self._make_plan(body, previous, intent, workflow, mapping, author)
            self._update_turn(identifier, turn_id, state='ready', reply=intent.reply, plan=plan)
        except (ValueError, OSError, TimeoutError, JobConflict) as exc:
            self._update_turn(identifier, turn_id, state='failed', error=str(exc)[:400])
        except Exception:
            logger.exception('Generation chat planning failed')
            self._update_turn(identifier, turn_id, state='failed', error='生成案を準備できませんでした')

    def _make_plan(self, body, previous, intent, workflow, mapping, author):
        previous_conditions = previous.get('conditions', {})
        changes = intent.changed_conditions()
        conditions = {role: changes.get(role, previous_conditions.get(role, '')).strip() for role in ROLES}
        parts = [value.rstrip(' .,') for value in conditions.values() if value.strip(' .,')]
        if mapping and mapping['trigger'].strip():
            parts.append(mapping['trigger'].strip())
        if not parts:
            raise ValueError('画像の内容を組み立てられませんでした。描きたい人物や場面を指定してください')
        specs = workflow['parameters']
        image_keys = {binding['parameter'] for binding in workflow['references'].values()}
        editable = {key: spec for key, spec in specs.items() if key not in image_keys and key != workflow['loraKey']}
        values = {key: spec['default'] for key, spec in specs.items()}
        if previous.get('family') == workflow['family']:
            for key, value in previous['parameters'].items():
                if key in editable:
                    try:
                        values[key] = _validate_setting(self.jobs.presets, key, editable[key], value)
                    except ValueError:
                        pass  # A compatible preset can still have different parameter limits.
        for key, value in intent.settings.items():
            if key not in editable or key not in _PLANNER_SETTINGS:
                raise ValueError('AIがこのプリセットで変更できない設定を返しました')
            values[key] = _validate_setting(self.jobs.presets, key, editable[key], value)
        values['positive'] = (', ' if workflow['promptFormat'] == 'tags' else '. ').join(parts)
        if intent.negative is not None and 'negative' in values:
            values['negative'] = intent.negative
        if 'seed' in specs and 'seed' not in intent.settings and 'seed' not in previous.get('manual', []):
            seed = specs['seed']
            step = seed.get('step', 1)
            values['seed'] = seed['min'] + secrets.randbelow((seed['max'] - seed['min']) // step + 1) * step
        if mapping:
            values[workflow['loraKey']] = mapping['lora']
            for key, strength in workflow['loraSettings'].items():
                values[key] = mapping[strength]
        for key in image_keys:
            del values[key]
        # Image placeholders in the registered preset are replaced only on approval.
        graph = self.jobs.presets.build(workflow['id'], values)
        return {'conditions': conditions, 'references': body['references'], 'preset': workflow['id'],
                'family': workflow['family'],
                'name': workflow['name'], 'parameters': values, 'editable': editable,
                'techniques': {role: workflow['references'].get(role, {}).get('kind', 'description')
                               for role in body['references']},
                'author': author, 'lora': mapping, 'manual': previous.get('manual', []),
                'graphHash': _digest([graph, workflow['references']])}

    def approve(self, identifier, turn_id, revision, edits):
        with closing(self.jobs.library.connect()) as db, db:
            db.execute('BEGIN IMMEDIATE')
            _, body = self._read(db, identifier)
            turn = next((item for item in body['turns'] if item['id'] == turn_id), None)
            if turn and (turn['state'] == 'submitting' or 'jobId' in turn):
                return self.get(identifier)
            self._read(db, identifier, revision, editable=True)
            self._check_available(db)
            if not turn or turn is not body['turns'][-1] or turn['state'] != 'ready':
                raise JobConflict('最新の生成案を確認してください')
            plan = turn['plan']
            if plan['references'] != body['references']:
                raise JobConflict('参照条件が変わりました。指示を送って生成案を更新してください')
            if edits.keys() - plan['editable'].keys():
                raise ValueError('この生成案では変更できない設定があります')
            values = dict(plan['parameters'])
            for key, value in edits.items():
                values[key] = _validate_setting(self.jobs.presets, key, plan['editable'][key], value)
            if not values['positive'].strip():
                raise ValueError('プロンプトを入力してください')
            turn.update(state='submitting', stage='preparing_generation', error=None, draftEdits=edits)
            self._save(db, identifier, body)
        self.executor.submit(self._run_submit, identifier, turn_id, values, list(edits))
        return self.get(identifier)

    def _run_submit(self, identifier, turn_id, values, manual):
        try:
            with closing(self.jobs.library.connect()) as db:
                _, body = self._read(db, identifier)
                plan = body['turns'][-1]['plan']
                workflow = catalog(self.jobs.presets).get(plan['preset'])
                if (workflow is None or _digest([
                        self.jobs.presets.build(plan['preset'], plan['parameters']), workflow['references'],
                    ])
                        != plan['graphHash']):
                    raise ValueError('ワークフローが変更されました。指示を送って生成案を更新してください')
                images = {}
                for role in workflow['references']:
                    digest = plan['references'][role]['digest']
                    row = db.execute('SELECT image FROM generation_chat_images WHERE digest=?', (digest,)).fetchone()
                    images[role] = (digest, row['image'])
            parameters = dict(values)
            expected_graph = prepare_workflow(self.jobs, workflow, parameters, images)

            def link(db, job_id):
                _, session = self._read(db, identifier)
                turn = session['turns'][-1]
                if turn['id'] != turn_id or turn['state'] != 'submitting':
                    raise JobConflict('生成案が更新されています')
                saved = db.execute('SELECT workflow FROM generation_jobs WHERE id=?', (job_id,)).fetchone()
                if json.loads(saved['workflow']) != expected_graph:
                    raise JobConflict('送信中にワークフローが変更されました。生成案を更新してください')
                turn['plan'].update(parameters=values, manual=sorted(set(turn['plan']['manual']) | set(manual)))
                turn.update(state='submitted', jobId=job_id)
                turn.pop('draftEdits', None)
                self._save(db, identifier, session)

            self.jobs.create('chat-' + identifier + '-' + turn_id, plan['preset'], parameters, on_created=link)
        except (ValueError, OSError, TimeoutError, JobConflict) as exc:
            self._update_turn(identifier, turn_id, state='ready', error=str(exc)[:400])
        except Exception:
            logger.exception('Generation chat submission failed')
            self._update_turn(identifier, turn_id, state='ready', error='生成を送信できませんでした')


def _validate_setting(presets, key, spec, value):
    if (spec['type'] == 'integer' and type(value) is float and value.is_integer()):
        value = int(value)
    return presets.validate(key, spec, value)


def _digest(graph):
    return hashlib.sha256(json.dumps(graph, sort_keys=True).encode()).hexdigest()


_PLANNER_SETTINGS = {'checkpoint', 'steps', 'width', 'height', 'cfg', 'seed',
                     'sampler', 'sampler_name', 'scheduler', 'batch', 'batch_size'}


def _planner_preset(workflow):
    return {key: workflow[key] for key in ('id', 'name', 'family', 'promptFormat')} | {
        'settings': {key: ({'default': spec['default'], 'choices': spec['choices'][:12]}
                          if 'choices' in spec else
                          {name: spec[name] for name in ('default', 'min', 'max', 'step') if name in spec})
                     for key, spec in workflow['parameters'].items()
                     if key in _PLANNER_SETTINGS},
    }
