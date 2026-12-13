"""Servidor A2A de exemplo para gravar fixtures (PRD Rede, E15.0).

Um executor só, com o comportamento escolhido pelo texto da mensagem:

- ``slow ...``   -> tarefa fica ``working`` e completa ~2s depois (o cliente
                    vê o estado em andamento e depois concluída via polling)
- ``fail ...``   -> tarefa termina ``failed``
- ``direct ...`` -> responde com uma Message direta, sem tarefa
- qualquer outro -> tarefa completa na hora, com o texto ecoado num artifact

O servidor é o SDK oficial (a2a-sdk) falando JSON-RPC nas versões 1.0 e
0.3 (compat), com streaming desligado no card: o cliente não-streaming é
o formato que o Donkey usa, e é esse fio que o gravador registra.
"""

import argparse
import asyncio
import contextlib
import logging

import uvicorn
from fastapi import FastAPI

from a2a.server.agent_execution.agent_executor import AgentExecutor
from a2a.server.agent_execution.context import RequestContext
from a2a.server.events.event_queue import EventQueue
from a2a.server.request_handlers import DefaultRequestHandler
from a2a.server.routes import (
    add_a2a_routes_to_fastapi,
    create_agent_card_routes,
    create_jsonrpc_routes,
)
from a2a.server.tasks.inmemory_task_store import InMemoryTaskStore
from a2a.server.tasks.task_updater import TaskUpdater
from a2a.types import (
    AgentCapabilities,
    AgentCard,
    AgentInterface,
    AgentProvider,
    AgentSkill,
    Message,
    Part,
    Role,
    Task,
    TaskState,
    TaskStatus,
)

logger = logging.getLogger(__name__)


class FixtureAgentExecutor(AgentExecutor):
    """Quatro comportamentos, escolhidos pelo prefixo do texto recebido."""

    def __init__(self) -> None:
        self.running_tasks: set[str] = set()
        self.background: set[asyncio.Task] = set()

    async def cancel(self, context: RequestContext, event_queue: EventQueue) -> None:
        task_id = context.task_id
        if task_id in self.running_tasks:
            self.running_tasks.remove(task_id)
        updater = TaskUpdater(
            event_queue=event_queue,
            task_id=task_id or '',
            context_id=context.context_id or '',
        )
        await updater.cancel()

    async def execute(self, context: RequestContext, event_queue: EventQueue) -> None:
        user_message = context.message
        task_id = context.task_id
        context_id = context.context_id
        if not user_message or not task_id or not context_id:
            return

        query = context.get_user_input()

        if query.startswith('direct'):
            # Resposta sem tarefa: o SendMessage volta uma Message.
            await event_queue.enqueue_event(
                Message(
                    role=Role.ROLE_AGENT,
                    message_id=f'{task_id}-direct',
                    context_id=context_id,
                    task_id=task_id,
                    parts=[Part(text=f'direct reply: {query}')],
                )
            )
            return

        self.running_tasks.add(task_id)
        await event_queue.enqueue_event(
            Task(
                id=task_id,
                context_id=context_id,
                status=TaskStatus(state=TaskState.TASK_STATE_SUBMITTED),
                history=[user_message],
            )
        )
        updater = TaskUpdater(
            event_queue=event_queue, task_id=task_id, context_id=context_id
        )

        if query.startswith('fail'):
            working = updater.new_agent_message(parts=[Part(text='working on it')])
            await updater.start_work(message=working)
            failure = updater.new_agent_message(
                parts=[Part(text='simulated failure')]
            )
            await updater.failed(message=failure)
            self.running_tasks.discard(task_id)
            return

        working = updater.new_agent_message(parts=[Part(text='working on it')])
        await updater.start_work(message=working)

        if query.startswith('slow'):
            # Devolve o controle com a tarefa em andamento; o término chega
            # pelo store para quem fizer polling com GetTask.
            async def finish() -> None:
                await asyncio.sleep(2)
                if task_id not in self.running_tasks:
                    return
                await updater.add_artifact(
                    parts=[Part(text=f'slow reply: {query}')],
                    name='response',
                    last_chunk=True,
                )
                await updater.complete()
                self.running_tasks.discard(task_id)

            bg = asyncio.create_task(finish())
            self.background.add(bg)
            bg.add_done_callback(self.background.discard)
            return

        await updater.add_artifact(
            parts=[Part(text=f'echo: {query}')], name='response', last_chunk=True
        )
        await updater.complete()
        self.running_tasks.discard(task_id)


def build_app(host: str, port: int, compat: bool = True) -> FastAPI:
    rpc_url = f'http://{host}:{port}/a2a/jsonrpc'
    agent_card = AgentCard(
        name='A2A Fixture Agent',
        description='Agente de exemplo do gravador de fixtures do Donkey (E15.0).',
        provider=AgentProvider(organization='Donkey dev', url='http://127.0.0.1'),
        version='1.0.0',
        capabilities=AgentCapabilities(streaming=False, push_notifications=False),
        default_input_modes=['text'],
        default_output_modes=['text'],
        skills=[
            AgentSkill(
                id='fixture',
                name='Fixture Agent',
                description='Ecoa o texto; prefixos slow/fail/direct mudam o comportamento.',
                tags=['fixture'],
                examples=['hello'],
            )
        ],
        supported_interfaces=[
            AgentInterface(
                protocol_binding='JSONRPC', protocol_version='1.0', url=rpc_url
            ),
            AgentInterface(
                protocol_binding='JSONRPC', protocol_version='0.3', url=rpc_url
            ),
        ],
    )
    request_handler = DefaultRequestHandler(
        agent_executor=FixtureAgentExecutor(),
        task_store=InMemoryTaskStore(),
        agent_card=agent_card,
    )
    app = FastAPI()
    add_a2a_routes_to_fastapi(
        app,
        agent_card_routes=create_agent_card_routes(agent_card=agent_card),
        jsonrpc_routes=create_jsonrpc_routes(
            request_handler=request_handler,
            rpc_url='/a2a/jsonrpc',
            enable_v0_3_compat=compat,
        ),
    )
    return app


async def serve(host: str = '127.0.0.1', port: int = 41241, compat: bool = True) -> None:
    config = uvicorn.Config(build_app(host, port, compat), host=host, port=port)
    await uvicorn.Server(config).serve()


if __name__ == '__main__':
    logging.basicConfig(level=logging.INFO)
    parser = argparse.ArgumentParser(description='Servidor A2A de exemplo (fixtures)')
    parser.add_argument('--host', default='127.0.0.1')
    parser.add_argument('--port', type=int, default=41241)
    parser.add_argument('--no-compat', action='store_true',
                        help='desliga o modo 0.3 (para gravar a recusa do E15.1)')
    args = parser.parse_args()
    with contextlib.suppress(KeyboardInterrupt):
        asyncio.run(serve(host=args.host, port=args.port, compat=not args.no_compat))
