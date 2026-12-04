"""Select only registered workflows and bind image inputs on the local worker."""
from urllib.parse import quote

import requests

from server.services.generation_chat_planner import ROLES

_TECHNOLOGIES = {'controlnet', 'ip_adapter', 'image'}


def catalog(presets):
    result = {}
    for public in presets.public():
        identifier = public['id']
        entry = presets.entries[identifier]
        specs = public['parameters']
        if specs.get('positive', {}).get('type') != 'text':
            continue
        metadata = entry.get('chat', {})
        if not isinstance(metadata, dict) or metadata.get('enabled', True) is not True:
            continue
        # Existing local txt2img presets predate capability declarations.
        family = metadata.get(
            'family', 'sdxl' if identifier in {'txt2img', 'txt2img-lora', 'local-txt2img-lora'} else identifier,
        )
        prompt_format = metadata.get('promptFormat', 'tags')
        references = metadata.get('references', {})
        if not isinstance(family, str) or not family or prompt_format not in ('tags', 'prose'):
            continue
        if not isinstance(references, dict) or not all(
            _valid_binding(entry, role, binding) for role, binding in references.items()
        ):
            continue
        if len({entry['parameters'][b['parameter']]['node'] for b in references.values()}) != len(references):
            continue
        lora_settings = {}
        lora_key = None
        for key, spec in entry['parameters'].items():
            if entry['workflow'][str(spec['node'])]['class_type'] in ('LoraLoader', 'LoraLoaderModelOnly'):
                if spec['input'] in ('strength_model', 'strength_clip'):
                    lora_settings[key] = 'modelStrength' if spec['input'] == 'strength_model' else 'clipStrength'
                if spec['input'] == 'lora_name' and spec['type'] == 'choice':
                    lora_key = key
        result[identifier] = public | {'family': family, 'promptFormat': prompt_format,
                                       'references': references, 'loraKey': lora_key, 'loraSettings': lora_settings}
    return result


def _valid_binding(entry, role, binding):
    if role not in ROLES or not isinstance(binding, dict) or binding.get('kind') not in _TECHNOLOGIES:
        return False
    parameter = binding.get('parameter')
    spec = entry['parameters'].get(parameter) if isinstance(parameter, str) else None
    if parameter in {'positive', 'negative', 'lora_name'} or not spec or spec['type'] != 'text' or spec['input'] != 'image':
        return False
    return entry['workflow'][str(spec['node'])]['class_type'] == 'LoadImage'


def compatible_workflows(workflows, reference_roles, mappings):
    compatible = {}
    for key, workflow in workflows.items():
        specs = workflow['parameters']
        bindings = set(workflow['references'])
        if not bindings <= reference_roles:
            continue
        loras = specs.get(workflow['loraKey'], {}).get('choices', [])
        mapping = mappings.get(workflow['family'])
        if loras and (not mapping or mapping['lora'] not in loras):
            continue
        compatible[key] = (workflow, mapping if loras else None)
    return compatible


def choose_workflow(candidates, requested, previous, settings):
    family = candidates[requested][0]['family'] if requested else None
    previous_family = candidates[previous][0]['family'] if previous in candidates else None
    compatible = [
        item for item in candidates.values()
        if (family is None or item[0]['family'] == family)
        and all(is_supported_setting(item[0], key, value) for key, value in settings.items())
    ]
    if not compatible:
        raise ValueError('参照条件と互換性のある生成プリセットが見つかりません')
    def score(item):
        workflow, mapping = item
        return (workflow['family'] == previous_family, len(workflow['references']) + bool(mapping), bool(mapping),
                workflow['id'] == requested, workflow['id'] == previous)
    return max(compatible, key=score)


def is_supported_setting(workflow, key, value):
    spec = workflow['parameters'].get(key)
    return spec is not None and (
        spec['type'] != 'choice' or value in spec['choices']
    )


def installed_reference_workflows(jobs, candidates):
    eligible = {}
    with requests.Session() as http:
        http.trust_env = False
        observed, offline = {}, False
        for key, (workflow, mapping) in candidates.items():
            if not workflow['references']:
                eligible[key] = (workflow, mapping)
                continue
            if offline:
                continue
            try:
                values = {workflow['loraKey']: mapping['lora']} if mapping else {}
                graph = jobs.presets.build(key, values)
                validate_installed(http, jobs.url, graph, observed)
            except requests.RequestException:
                offline = True
                continue
            except (ValueError, TypeError):
                continue
            eligible[key] = (workflow, mapping)
    return eligible


def validate_installed(http, url, graph, observed=None):
    # ComfyUI's schema exposes node availability and selectable local files.
    if observed is None:
        observed = {}
    for node in graph.values():
        kind = node['class_type']
        if kind not in observed:
            result = http.get(url + '/object_info/' + quote(kind, safe=''), timeout=(3, 15))
            result.raise_for_status()
            schema = result.json().get(kind)
            if schema is None:
                raise ValueError(f'ComfyUIに必要なノードがありません（{kind}）')
            if schema.get('api_node') is True:
                raise ValueError(f'ローカル生成には外部APIノードを使用できません（{kind}）')
            observed[kind] = schema.get('input', {})
        schema = observed[kind]
        choices = dict(schema.get('required', {})) | dict(schema.get('optional', {}))
        for name, value in node['inputs'].items():
            field = choices.get(name, [])
            # Image uploads are validated by the local API after registration.
            if (kind != 'LoadImage' or name != 'image') and field and isinstance(value, str):
                options = field[0]
                if isinstance(options, list) and value not in options:
                    raise ValueError(f'ComfyUIで選択できない設定です（{kind}.{name}）')


def register_images(http, url, images):
    paths = {}
    for role, (digest, payload) in images.items():
        filename = f'{digest}.png'
        response = http.post(
            url + '/upload/image',
            files={'image': (filename, payload, 'image/png')},
            data={'type': 'input', 'subfolder': 'pdf_viewer_chat', 'overwrite': 'true'},
            timeout=(3, 15),
        )
        response.raise_for_status()
        saved = response.json()
        if (saved.get('name'), saved.get('subfolder'), saved.get('type')) != (
            filename, 'pdf_viewer_chat', 'input',
        ):
            raise ValueError('ComfyUIが参照画像の保存先を確認できませんでした')
        paths[role] = 'pdf_viewer_chat/' + filename
    return paths


def prepare_workflow(jobs, workflow, parameters, images):
    try:
        with requests.Session() as http:
            http.trust_env = False
            observed = {}
            validate_installed(http, jobs.url, jobs.presets.build(workflow['id'], parameters), observed)
            for role, path in register_images(http, jobs.url, images).items():
                parameters[workflow['references'][role]['parameter']] = path
            graph = jobs.presets.build(workflow['id'], parameters)
            validate_installed(http, jobs.url, graph, observed)
            return graph
    except requests.RequestException as exc:
        raise ValueError('ComfyUIの接続と参照ワークフローを確認してください') from exc
