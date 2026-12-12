"""Gravador de fixtures A2A (PRD Rede, E15.0; decisão R4).

Sobe o servidor de exemplo do SDK oficial, conversa com ele pelo cliente
oficial (não-streaming, JSON-RPC) nas versões de protocolo 1.0 e 0.3, e
grava cada troca HTTP (pedido e resposta, já como JSON) em
``tests/fixtures/a2a/<versao>-<sdk>-<caso>.json`` — com a versão do SDK e
a data da gravação no cabeçalho. Nenhum teste lê a rede: os testes leem
estes arquivos, e regravar é rodar este script de novo (ver README.md).
"""

import argparse
import asyncio
import contextlib
import json
import subprocess
import sys
import time
import uuid
from datetime import datetime, timezone
from pathlib import Path

import httpx

import a2a
from a2a.client import A2ACardResolver, ClientConfig, create_client
from a2a.types import GetTaskRequest, Message, Part, Role, SendMessageRequest, TaskState

ROOT = Path(__file__).resolve().parent
FIXTURES = ROOT.parent.parent / 'tests' / 'fixtures' / 'a2a'
SDK_VERSION = '(desconhecida)'
try:
    from importlib.metadata import version as pkg_version

    SDK_VERSION = pkg_version('a2a-sdk')
except Exception:
    pass


class RecordingTransport(httpx.AsyncBaseTransport):
    """Delega ao transporte real e guarda cada troca, em ordem."""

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


async def wait_for_card(base_url: str, timeout: float = 30.0) -> None:
    deadline = time.monotonic() + timeout
    async with httpx.AsyncClient() as client:
        while time.monotonic() < deadline:
            try:
                resp = await client.get(base_url + '/.well-known/agent-card.json')
                if resp.status_code == 200:
                    return
            except httpx.HTTPError:
                pass
            await asyncio.sleep(0.25)
    raise RuntimeError(f'servidor não respondeu em {base_url} dentro de {timeout}s')


def _message(text: str, task_id: str | None = None) -> Message:
    return Message(
        role=Role.ROLE_USER,
        message_id=str(uuid.uuid4()),
        parts=[Part(text=text)],
        task_id=task_id,
        context_id='fixture-context',
    )


def _task_id_of_event(event) -> str | None:
    """O StreamResponse agrega eventos; o id está na tarefa ou na mensagem."""
    for attr in ('task', 'message', 'status_update', 'artifact_update'):
        value = getattr(event, attr, None)
        if value is None:
            continue
        inner = getattr(value, 'task', None) if attr.endswith('update') else value
        target = inner if inner is not None else value
        task_id = getattr(target, 'id', None) or getattr(target, 'task_id', None)
        if task_id:
            return task_id
    return None


async def record_case(client, kind: str, text: str) -> str | None:
    """Roda um caso e devolve o id da tarefa, se houver."""
    task_id = None
    async for event in client.send_message(
        SendMessageRequest(message=_message(text))
    ):
        found = _task_id_of_event(event)
        if found:
            task_id = found
    if kind == 'slow' and task_id:
        # Polling até concluir — cada GetTask é uma troca gravada.
        for _ in range(24):
            task = await client.get_task(GetTaskRequest(id=task_id))
            state_name = TaskState.Name(task.status.state)
            if state_name in ('TASK_STATE_COMPLETED', 'TASK_STATE_FAILED'):
                break
            await asyncio.sleep(0.5)
    return task_id


async def run_version(base_url: str, protocol_version: str, port: int) -> None:
    exchanges: list = []
    transport = RecordingTransport(exchanges)
    async with httpx.AsyncClient(transport=transport) as httpx_client:
        resolver = A2ACardResolver(httpx_client, base_url)
        card = await resolver.get_agent_card()
        # Força a versão do protocolo filtrando as interfaces do card
        # (repeated field de protobuf: limpa e recoloca as da versão).
        keep = [
            iface
            for iface in card.supported_interfaces
            if iface.protocol_version == protocol_version
        ]
        del card.supported_interfaces[:]
        card.supported_interfaces.extend(keep)
        config = ClientConfig(streaming=False, httpx_client=httpx_client)
        client = await create_client(card, client_config=config)
        try:
            cases = [
                ('hello', 'hello'),
                ('slow', 'slow please'),
                ('fail', 'fail please'),
                ('direct', 'direct please'),
            ]
            for kind, text in cases:
                before = len(exchanges)
                await record_case(client, kind, text)
                fixture = {
                    'recorded_at': datetime.now(timezone.utc).isoformat(),
                    'sdk': f'a2a-sdk=={SDK_VERSION}',
                    'protocol_version': protocol_version,
                    'case': kind,
                    'exchanges': exchanges[before:],
                }
                FIXTURES.mkdir(parents=True, exist_ok=True)
                out = FIXTURES / f'v{protocol_version}-{SDK_VERSION}-{kind}.json'
                out.write_text(
                    json.dumps(fixture, indent=2, ensure_ascii=False) + '\n',
                    encoding='utf-8',
                )
                print(f'gravado {out} ({len(fixture["exchanges"])} trocas)')
        finally:
            await client.close()


async def record_refusal(port: int) -> None:
    """Um servidor só-0.3 (SDK antigo, segundo venv) recebendo um
    SendMessage no fio JSON-RPC: a recusa que faz o cliente do Donkey
    cair para o legado. O pedido é cru (httpx direto) porque o cliente
    oficial, vendo o card, nunca tentaria a versão errada — quem tenta
    é o nosso cliente."""
    import os

    v03_python = os.environ.get('A2A_V03_PYTHON', str(ROOT / '.venv-v03' / 'bin' / 'python'))
    if not Path(v03_python).exists():
        print(f'pulando refusal: {v03_python} não existe '
              '(ver README: segundo venv com requirements-v0.3server.txt)')
        return
    base_url = f'http://127.0.0.1:{port}'
    server = subprocess.Popen(
        [v03_python, str(ROOT / 'agent_server_v0_3.py'), '--port', str(port)],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    try:
        await wait_for_card(base_url)
        exchanges: list = []
        transport = RecordingTransport(exchanges)
        body = {
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'SendMessage',
            'params': {'message': {'messageId': str(uuid.uuid4()),
                                   'contextId': 'fixture-context',
                                   'role': 'ROLE_USER',
                                   'parts': [{'text': 'hello'}]}},
        }
        async with httpx.AsyncClient(transport=transport) as client:
            await client.post(base_url + '/', json=body,
                              headers={'A2A-Version': '1.0'})
        fixture = {
            'recorded_at': datetime.now(timezone.utc).isoformat(),
            'sdk': 'a2a-sdk==0.3.26',
            'protocol_version': '0.3',
            'case': 'refusal',
            'note': 'servidor só-0.3 (SDK antigo) recebendo o método 1.0 '
                    'SendMessage com A2A-Version 1.0: a recusa que dispara '
                    'o fallback legado do cliente do Donkey',
            'exchanges': exchanges,
        }
        out = FIXTURES / 'v0.3-0.3.26-refusal.json'
        out.write_text(json.dumps(fixture, indent=2, ensure_ascii=False) + '\n',
                       encoding='utf-8')
        print(f'gravado {out} ({len(exchanges)} trocas)')
    finally:
        server.terminate()
        with contextlib.suppress(subprocess.TimeoutExpired):
            server.wait(timeout=5)


async def amain(port: int) -> None:
    base_url = f'http://127.0.0.1:{port}'
    server = subprocess.Popen(
        [sys.executable, str(ROOT / 'agent_server.py'), '--port', str(port)],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    try:
        await wait_for_card(base_url)
        for protocol_version in ('1.0', '0.3'):
            await run_version(base_url, protocol_version, port)
        await record_refusal(port + 1)
    finally:
        server.terminate()
        with contextlib.suppress(subprocess.TimeoutExpired):
            server.wait(timeout=5)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='Grava fixtures A2A do SDK oficial')
    parser.add_argument('--port', type=int, default=41241)
    args = parser.parse_args()
    asyncio.run(amain(args.port))
