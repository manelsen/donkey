"""Cliente oficial contra o servidor do Donkey (PRD Rede, E15.2).

O cliente oficial (a2a-sdk) busca o card, manda um SendMessage
não-streaming e consulta a tarefa com GetTask — contra o servidor de
teste do Donkey (dev/a2a/donkey_test_server.nim, loopback). Cada troca
HTTP é gravada em tests/fixtures/a2a/server-v1.0-<sdk>-official-client.json:
são os pedidos que o cliente oficial manda ao Donkey, para os testes de
servidor (t_a2a_server) lerem a partir daqui em vez de JSON à mão.

Sai com código != 0 se o card não parsear, a tarefa não concluir, ou o
texto ecoado não voltar.
"""

import argparse
import asyncio
import json
import sys
import uuid
from datetime import datetime, timezone
from pathlib import Path

import httpx

from a2a.client import A2ACardResolver, ClientConfig, create_client
from a2a.types import GetTaskRequest, Message, Part, Role, SendMessageRequest, TaskState

ROOT = Path(__file__).resolve().parent
FIXTURES = ROOT.parent.parent / 'tests' / 'fixtures' / 'a2a'

try:
    from importlib.metadata import version as pkg_version

    SDK_VERSION = pkg_version('a2a-sdk')
except Exception:
    SDK_VERSION = '(desconhecida)'


class RecordingTransport(httpx.AsyncBaseTransport):
    def __init__(self, exchanges: list) -> None:
        self.inner = httpx.AsyncHTTPTransport()
        self.exchanges = exchanges

    async def handle_async_request(self, request: httpx.Request) -> httpx.Response:
        body = request.content.decode('utf-8', errors='replace')
        response = await self.inner.handle_async_request(request)
        await response.aread()
        self.exchanges.append(
            {
                'request': {
                    'method': request.method,
                    'url': str(request.url),
                    'body': _json_or_text(body),
                },
                'response': {
                    'status': response.status_code,
                    'body': _json_or_text(
                        response.content.decode('utf-8', errors='replace')
                    ),
                },
            }
        )
        return response


def _json_or_text(raw: str):
    try:
        return json.loads(raw)
    except (ValueError, TypeError):
        return raw


def _artifact_text(task) -> str:
    texts = []
    for artifact in task.artifacts:
        for part in artifact.parts:
            text = getattr(part, 'text', '')
            if text:
                texts.append(text)
    return '\n'.join(texts)


async def amain(base_url: str) -> int:
    exchanges: list = []
    transport = RecordingTransport(exchanges)
    async with httpx.AsyncClient(transport=transport) as httpx_client:
        resolver = A2ACardResolver(httpx_client, base_url)
        card = await resolver.get_agent_card()
        print(f'card aceito: {card.name} v{card.version}, '
              f'{len(card.supported_interfaces)} interface(s)')
        assert card.supported_interfaces, 'card sem interfaces'

        config = ClientConfig(streaming=False, httpx_client=httpx_client)
        client = await create_client(card, client_config=config)
        try:
            message = Message(
                role=Role.ROLE_USER,
                message_id=str(uuid.uuid4()),
                parts=[Part(text='hello')],
                context_id='official-client',
            )
            task_id = None
            async for event in client.send_message(
                SendMessageRequest(message=message)
            ):
                task = getattr(event, 'task', None)
                if task is not None:
                    task_id = task.id
            assert task_id, 'SendMessage não devolveu tarefa'

            task = await client.get_task(GetTaskRequest(id=task_id))
            state = TaskState.Name(task.status.state)
            print(f'GetTask: {state}')
            assert state == 'TASK_STATE_COMPLETED', f'estado inesperado: {state}'
            reply = _artifact_text(task)
            print(f'reply: {reply}')
            assert reply == 'ana leu: hello', f'texto inesperado: {reply!r}'
        finally:
            await client.close()

    fixture = {
        'recorded_at': datetime.now(timezone.utc).isoformat(),
        'sdk': f'a2a-sdk=={SDK_VERSION}',
        'protocol_version': '1.0',
        'case': 'official-client',
        'note': 'pedidos do cliente oficial (não-streaming) ao servidor do '
                'Donkey em dev/a2a/donkey_test_server.nim (E15.2)',
        'exchanges': exchanges,
    }
    FIXTURES.mkdir(parents=True, exist_ok=True)
    out = FIXTURES / f'server-v1.0-{SDK_VERSION}-official-client.json'
    out.write_text(json.dumps(fixture, indent=2, ensure_ascii=False) + '\n',
                   encoding='utf-8')
    print(f'gravado {out} ({len(exchanges)} trocas)')
    return 0


if __name__ == '__main__':
    parser = argparse.ArgumentParser(
        description='Cliente oficial contra o servidor do Donkey'
    )
    parser.add_argument('--url', default='http://127.0.0.1:41261')
    args = parser.parse_args()
    sys.exit(asyncio.run(amain(args.url)))
