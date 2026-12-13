"""Servidor A2A só-0.3, com o SDK antigo (a2a-sdk 0.3.x) — só para gravar
a recusa (E15.1): um servidor 0.3 puro recebendo o método 1.0 SendMessage.

O resto do gravador usa o SDK novo (1.4.1) com o modo compat; este script
roda num segundo venv (requirements-v0.3server.txt) porque o SDK novo não
tem mais servidor só-0.3 — o compat dele traduz para dentro.
"""

import argparse
import asyncio
import contextlib
import logging

import uvicorn

from a2a.server.agent_execution import AgentExecutor
from a2a.server.agent_execution.context import RequestContext
from a2a.server.apps import A2AStarletteApplication
from a2a.server.events.event_queue import EventQueue
from a2a.server.request_handlers import DefaultRequestHandler
from a2a.server.tasks import InMemoryTaskStore
from a2a.server.tasks.task_updater import TaskUpdater
from a2a.types import (
    AgentCapabilities,
    AgentCard,
    AgentSkill,
    Part,
    Task,
    TaskState,
    TaskStatus,
)


class EchoExecutor(AgentExecutor):
    async def execute(self, context: RequestContext, event_queue: EventQueue) -> None:
        user_message = context.message
        task_id = context.task_id
        context_id = context.context_id
        if not user_message or not task_id or not context_id:
            return
        await event_queue.enqueue_event(
            Task(
                id=task_id,
                context_id=context_id,
                status=TaskStatus(state=TaskState.submitted),
                history=[user_message],
            )
        )
        updater = TaskUpdater(event_queue, task_id, context_id)
        await updater.start_work()
        await updater.add_artifact(
            parts=[Part(text=f'echo: {context.get_user_input()}')],
            name='response',
            last_chunk=True,
        )
        await updater.complete()

    async def cancel(self, context: RequestContext, event_queue: EventQueue) -> None:
        updater = TaskUpdater(
            event_queue, context.task_id or '', context.context_id or ''
        )
        await updater.cancel()


def build_app(host: str, port: int):
    agent_card = AgentCard(
        name='A2A Fixture Agent (protocol 0.3)',
        description='Servidor só-0.3 para gravar a recusa do E15.1.',
        url=f'http://{host}:{port}/',
        version='1.0.0',
        capabilities=AgentCapabilities(streaming=False, push_notifications=False),
        default_input_modes=['text'],
        default_output_modes=['text'],
        skills=[
            AgentSkill(
                id='fixture',
                name='Fixture Agent',
                description='Ecoa o texto.',
                tags=['fixture'],
                examples=['hello'],
            )
        ],
    )
    request_handler = DefaultRequestHandler(
        agent_executor=EchoExecutor(),
        task_store=InMemoryTaskStore(),
    )
    return A2AStarletteApplication(
        agent_card=agent_card, http_handler=request_handler
    ).build()


async def serve(host: str = '127.0.0.1', port: int = 41251) -> None:
    config = uvicorn.Config(build_app(host, port), host=host, port=port)
    await uvicorn.Server(config).serve()


if __name__ == '__main__':
    logging.basicConfig(level=logging.INFO)
    parser = argparse.ArgumentParser(description='Servidor A2A só-0.3 (recusa)')
    parser.add_argument('--host', default='127.0.0.1')
    parser.add_argument('--port', type=int, default=41251)
    args = parser.parse_args()
    with contextlib.suppress(KeyboardInterrupt):
        asyncio.run(serve(host=args.host, port=args.port))
