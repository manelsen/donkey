# PRD Computador — linha de base do despachante (E26.0)

Conferido no master em 13/12/2026 (pós-E25). Decisão C4: **sim** — um
processo separado fica com o Docker; o daemon não fala mais com o runtime
de containers (C-I5). Esta base inventaria quem chama o Docker hoje.

## Quem chama o Docker hoje

Três chamadores executam o CLI (`docker`/`podman`, escolhido por
`[sandbox] runtime` ou `DONKEY_BROWSER_RUNTIME`) como **filhos do daemon**:

1. **`execute_code` (OCI)** — `infra/sandbox/code_runner.runNamedOciProcess`
   spawna o CLI diretamente (`AsyncProcessRef`), **um por vez**
   (`ociRunActive`, atomic). O argv vem do construtor puro
   `domain/tools/code_pure.buildOciCodeArgv`: `--rm --network=none
   --read-only --cap-drop=ALL --memory=512m --pids-limit=128
   --ulimit nofile=256`, workspace do paddock montado em `/workspace`.
   Ambiente do CLI preserva `DOCKER_HOST`/`DOCKER_CONFIG`/`XDG_RUNTIME_DIR`
   (o despejo de segredos é filtrado por allowlist — mas quem fala com o
   socket é o daemon).
2. **`bash` (modo OCI)** — `app/sandbox.buildOciCmd` monta o argv (mesma
   família de endurecimento), executado via `ProcessRuntimePort`
   (`adapters/process`), que spawna o CLI como filho do daemon. Rede e
   rootfs gravável só em `--dev-mode` (validação de política no boot).
3. **Navegador em container (E25.1)** — `adapters/tools/browser.spawnBrowser`
   faz `docker rm -f` best-effort (`execCmdEx`) e `startProcess(docker run
   --rm …)` em primeiro plano; derrubar o cliente + `rm -f` para o
   container. CDP publicado em loopback; `--add-host` quando o proxy
   conferido (E25.2) está ligado.

Somente leitura (não executam containers): o `doctor` (`docker info`) e o
`setup_wizard` (`findExe`) — sondas de presença, sem socket de escrita.

## O que o despachante precisa cobrir (E26.1)

Operações com parâmetros **fixos no despachante** (o pedido nunca injeta
argv flag): 

- `runOnce` — sandbox efêmero (`execute_code` e `bash`): o pedido leva
  imagem, montagens e comando já validados pelos construtores puros de
  hoje; entrada/saída por valor (stdin/stdout/stderr + exit code).
- `startBrowser` / `stopBrowser` / `inspectBrowser` — container nomeado de
  longa duração do navegador: hoje o daemon segura o cliente `docker run`
  como `Process` só para derrubá-lo; com o despachante, quem segura é ele.
- Endurecimento (C3) aplicado **no despachante** a partir do tipo da
  operação (templates), não do pedido: caps/seccomp/read-only/tmpfs/limites
  iguais aos de hoje.

Transporte: socket Unix do operator (diretório de estado), JSON por
conexão, um pedido por operação. Sem a env `DONKEY_DISPATCH_SOCKET`, o
caminho direto de hoje continua (desenvolvimento) — com a env ligada, o
daemon **não** executa `docker`/`podman` (E26.2: falha fechada se o
despachante não responder).

## Fora desta base

- O ciclo de vida por pessoa (E27) e o portão (E28) usam as mesmas
  operações; nenhum chamador novo de Docker surge fora do despachante.
- `donkey` como PID 1 em container (compose) não muda: o despachante é um
  segundo processo do mesmo binário (`donkey dispatch`), iniciado pelo
  operador/supervisor junto do daemon.
