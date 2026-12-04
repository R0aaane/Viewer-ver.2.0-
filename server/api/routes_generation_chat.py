"""Authenticated generation chat API exposed by the Windows loopback worker."""
from typing import Annotated

from fastapi import APIRouter, Depends, File, Form, HTTPException, Query, Request, UploadFile
from PIL import Image
from pydantic import BaseModel, ConfigDict, Field, StringConstraints

from server.services.auth_service import require_bearer_token
from server.services.generation_chat_planner import Role
from server.services.generation_jobs import JobConflict

router = APIRouter(prefix='/generated/chat', tags=['generation chat'],
                   dependencies=[Depends(require_bearer_token)])
Identifier = Annotated[str, StringConstraints(pattern=r'^[0-9a-f]{32}$')]
ShortText = Annotated[str, StringConstraints(min_length=1, max_length=160)]


def service_for(request: Request):
    service = getattr(request.app.state, 'generation_chat', None)
    if service is None or not request.client or request.client.host not in ('127.0.0.1', '::1'):
        raise HTTPException(503, 'このPCの生成ワーカーで対話型画像生成を利用できます')
    return service


def call(operation, *args):
    try:
        return operation(*args)
    except JobConflict as exc:
        raise HTTPException(409, str(exc)) from exc
    except KeyError as exc:
        raise HTTPException(404, '会話が見つかりません') from exc
    except (ValueError, OSError, Image.DecompressionBombError) as exc:
        detail = str(exc) if isinstance(exc, ValueError) else 'ローカルの参照画像または設定を読み取れません'
        raise HTTPException(422, detail) from exc


class Revision(BaseModel):
    model_config = ConfigDict(extra='forbid')
    revision: int = Field(ge=0)


class Message(Revision):
    text: str = Field(min_length=1, max_length=4000)
    requestId: Identifier


class Approval(Revision):
    parameters: dict[str, str | float | int] = Field(default_factory=dict, max_length=64)


class AuthorChoice(Revision):
    author: str = Field(max_length=160)


class Reference(BaseModel):
    model_config = ConfigDict(extra='forbid')
    source: str = Field(min_length=1, max_length=2048)
    title: ShortText
    page: int = Field(ge=1, le=100000)
    target: str = Field(default='', max_length=300)
    authors: list[ShortText] = Field(default_factory=list, max_length=50)
    author: str | None = Field(default=None, max_length=160)


class Lora(BaseModel):
    model_config = ConfigDict(extra='forbid', allow_inf_nan=False)
    artist: ShortText
    family: ShortText
    lora: str = Field(min_length=1, max_length=500)
    trigger: str = Field(default='', max_length=400)
    modelStrength: float = Field(default=0.8, ge=-2, le=2)
    clipStrength: float = Field(default=0.8, ge=-2, le=2)


@router.get('/sessions')
def sessions(before: float | None = Query(None, gt=0), service=Depends(service_for)):
    return {'items': service.list(before)}


@router.post('/sessions', status_code=201)
def new_session(service=Depends(service_for)):
    return service.create()


@router.get('/sessions/{identifier}')
def session(identifier: Identifier, service=Depends(service_for)):
    return call(service.get, identifier)


@router.post('/sessions/{identifier}/messages', status_code=202)
def send(identifier: Identifier, body: Message, service=Depends(service_for)):
    return call(service.send, identifier, body.revision, body.text, body.requestId)


@router.post('/sessions/{identifier}/turns/{turn}/approve', status_code=202)
def approve(identifier: Identifier, turn: Identifier, body: Approval, service=Depends(service_for)):
    return call(service.approve, identifier, turn, body.revision, body.parameters)


@router.put('/sessions/{identifier}/references/{role}')
def reference(identifier: Identifier, role: Role,
              revision: int = Form(ge=0), metadata: str = Form(max_length=14000),
              image: UploadFile = File(), service=Depends(service_for)):
    with image.file:
        content = image.file.read(10 * 1024 * 1024 + 1)
    ref = call(Reference.model_validate_json, metadata)
    return call(service.reference, identifier, revision, role, ref.model_dump(), content)


@router.delete('/sessions/{identifier}/references/{role}')
def remove_reference(identifier: Identifier, role: Role, revision: int = Query(ge=0),
                     service=Depends(service_for)):
    return call(service.remove_reference, identifier, revision, role)


@router.put('/sessions/{identifier}/style-author')
def choose_author(identifier: Identifier, body: AuthorChoice, service=Depends(service_for)):
    return call(service.select_author, identifier, body.revision, body.author)


@router.get('/loras')
def loras(service=Depends(service_for)):
    return call(service.loras)


@router.get('/reference-workflows')
def reference_workflows(roles: list[Role] = Query(max_length=5), service=Depends(service_for)):
    return {'available': call(service.has_reference_workflow, roles)}


@router.put('/loras')
def save_lora(body: Lora, service=Depends(service_for)):
    return call(service.save_lora, body.model_dump())


@router.delete('/loras')
def remove_lora(artist: ShortText, family: ShortText, service=Depends(service_for)):
    return call(service.remove_lora, artist, family)
