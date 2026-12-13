# Gravador de fixtures A2A (E15.0)

Grava conversas reais entre o **cliente oficial** do protocolo A2A
(`a2a-sdk` em Python) e um servidor de exemplo também do SDK, nas duas
versões do protocolo que o Donkey fala (1.0 e 0.3). Os arquivos gerados
em `tests/fixtures/a2a/` são a fonte dos testes do cliente do Donkey
(E15.1): nenhum teste depende de rede, e nenhuma fixture é editada à
mão — para corrigir uma suposição, regra-se a fixture.

Decisão R4 da PRD Rede: SDK oficial em ambiente isolado, nada publicado;
a gravação é este script do repositório, reexecutável.

## O que é gravado

Um arquivo por caso e por versão do protocolo —
`tests/fixtures/a2a/v<protocolo>-<versão-do-sdk>-<caso>.json` — com
cabeçalho (`recorded_at`, `sdk`, `protocol_version`, `case`) e a lista
de trocas HTTP `{request, response}` na ordem em que aconteceram.

| Caso | Comportamento do servidor de exemplo |
|---|---|
| `hello` | tarefa completa na hora, com o texto ecoado num artifact |
| `slow` | `SendMessage` volta a tarefa em `TASK_STATE_WORKING`; o gravador faz polling com `GetTask`/`tasks/get` até completar |
| `fail` | a tarefa termina em `TASK_STATE_FAILED` |
| `direct` | a resposta é uma Message direta, sem tarefa |
| `refusal` (só 0.3) | um servidor **só-0.3** (SDK antigo, segundo venv) recebendo o método 1.0 `SendMessage`: recusa `-32601 Method not found` — a que dispara o fallback legado do cliente do Donkey |

O prefixo do texto (`slow`, `fail`, `direct`) escolhe o comportamento —
ver `agent_server.py`.

## Como regravar

Pré-requisito: Python 3.11+ (testado em 3.14) com `venv`/`pip` — ou
[uv](https://docs.astral.sh/uv/) (`~/.local/bin` no PATH desta máquina).

```sh
# venv isolado (nada sai do diretório dev/a2a/.venv)
python3 -m venv dev/a2a/.venv
dev/a2a/.venv/bin/pip install -r dev/a2a/requirements.txt

# ou, com uv:
uv venv dev/a2a/.venv
uv pip install --python dev/a2a/.venv/bin/python -r dev/a2a/requirements.txt

# gravar (sobe o servidor em 127.0.0.1:41241, conversa, derruba o servidor)
dev/a2a/.venv/bin/python dev/a2a/record.py --port 41241
```

O caso `refusal` pede um **segundo** venv, com o SDK antigo — o SDK novo
não tem servidor só-0.3 (o compat dele traduz para dentro):

```sh
uv venv dev/a2a/.venv-v03
uv pip install --python dev/a2a/.venv-v03/bin/python -r dev/a2a/requirements-v0.3server.txt
# com pip: python3 -m venv dev/a2a/.venv-v03 && dev/a2a/.venv-v03/bin/pip install -r dev/a2a/requirements-v0.3server.txt
```

Sem esse venv o gravador pula o `refusal` com um aviso (os outros casos
regravam normalmente); `A2A_V03_PYTHON` aponta para outro interpretador.

O script imprime um `gravado ...` por arquivo. Fixtures antigas de uma
versão anterior do SDK ficam no diretório até você decidir apagá-las —
o nome do arquivo diz a versão, e os testes apontam para um arquivo
específico.

## O cliente oficial contra o servidor do Donkey (E15.2)

`verify_server.py` é o caminho inverso: o cliente oficial busca o card
publicado pelo Donkey, manda um `SendMessage` não-streaming e consulta a
tarefa com `GetTask`. O servidor é `donkey_test_server.nim` — mínimo de
propósito (só card + RPC sobre o `handleRpc` real, turno ecoando, sem
autenticação, loopback); não é um modo de operação do daemon.

```sh
nim c --mm:orc -u:withPostgres --out:/tmp/donkey-a2a-test-server dev/a2a/donkey_test_server.nim
/tmp/donkey-a2a-test-server 41261 &
dev/a2a/.venv/bin/python dev/a2a/verify_server.py --url http://127.0.0.1:41261
```

O script falha (exit != 0) se o card não parsear no cliente oficial, se a
tarefa não concluir, ou se o texto ecoado não voltar; as trocas viram
`tests/fixtures/a2a/server-v1.0-<sdk>-official-client.json`, que o teste
`t_a2a_server` lê. Conferido em 12/12/2026: card aceito, turno concluído
— nenhuma divergência de formato entre o card do Donkey e o que o SDK
oficial espera.

## Notas de gravação (pegadinhas encontradas)

- O cliente oficial é orientado a streaming (`send_message` devolve um
  iterator de eventos); com `ClientConfig(streaming=False)` ele usa o
  transporte JSON-RPC não-streaming — o mesmo fio que o Donkey fala.
  Forçar a versão do protocolo é filtrar `supported_interfaces` do card
  antes de `create_client` (o campo é um repeated field de protobuf:
  limpa e recoloca).
- A troca HTTP é registrada por um `httpx` transport que delega ao real
  e guarda pedido/resposta — é esse fio, e não o objeto já parseado pelo
  cliente, que entra na fixture.
- O servidor `slow` completa ~2s depois da resposta inicial: é o estado
  `TASK_STATE_WORKING` visto pelo polling que a fixture guarda.
