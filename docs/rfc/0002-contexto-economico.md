# RFC 0002 — Contexto econômico: heap devolvido e o custo por turno

- **Status:** parte 1 implementada e em produção (PR #288, `master`
  `be6ed9f7`); partes 2 a 4 propostas no
  [PRD Contexto econômico](../prd/PRD-contexto-economico.md)
- **Data:** 08/12/2026
- **Contexto:** daemon ocioso com ~124 MiB de heap tocado (28 residentes +
  96 em swap) e pico de ~198 MiB numa VPS de 951 MiB; e um prompt que cresce
  com o histórico
- **Arquivos de planejamento relacionados:**
  [`docs/prd/PRD-contexto-economico.md`](../prd/PRD-contexto-economico.md),
  [`docs/prd/PRD-roadmap.md`](../prd/PRD-roadmap.md)

---

## 1. Problema

Dois custos cresciam com o tempo de uso, medidos nesta instalação.

**1.1 Memória do processo.** O daemon ocioso mantinha 124 MiB de heap
tocado, 96 MiB deles em swap, com pico de 198 MiB. A causa não era retenção
de dados — 1 sessão restaurada, `sessions.json` de 36 KB, `magma.sqlite` de
4,8 MB —, e sim o alocador: o glibc mantém um heap por thread, e o daemon
roda com 13 threads (8 workers HTTP, cada um com o seu laço Chronos). As
páginas liberadas não voltam ao kernel.

**1.2 Custo por turno.** A cada turno o daemon monta `memoryMd` com todos
os nós de memória (220 KB hoje, 101 nós) e, quando a busca semântica não
devolve nada, injeta o texto inteiro no prompt — ~55 mil tokens. E para
descobrir as 5 mensagens mais recentes, lê o transcript inteiro (5,8 MB):
24 ms por chamada, crescendo com o histórico.

## 2. Objetivo

Que o custo de um turno acompanhe a pergunta, não o tamanho do histórico, e
que a memória do processo volte ao tamanho do conjunto vivo — sem mudar
nada do que a pessoa vê.

## 3. Medições

Todas reproduzíveis nesta VPS, com os comandos ao lado.

| Grandeza | Comando | Resultado |
|---|---|---|
| Heap tocado (antes) | `grep -E 'RssAnon\|VmSwap' /proc/<pid>/status` | 28 MiB + 96 MiB de swap |
| Pico do cgroup (antes) | `systemctl --user show donkey -p MemoryPeak` | 177–198 MiB |
| Pico do cgroup (depois) | idem, após #288 e um turno com o radar | **71 MiB** |
| Swap (depois) | idem | **2 MiB** |
| `memoryMd` por turno | `readContext` + nós `memory` no grafo | 220 KB (101 nós, mediana 1,9 KB) |
| Transcript maior | `ls -laS ~/.donkey/paddocks/*/sessions/` | 5.933.142 bytes, 316 linhas |
| Leitura completa × cauda | programa de apoio, 20 iterações | **24 ms** × **<1 ms** |
| Alocação da mesma chamada | `VmRSS` antes/depois, processos separados | **17,9 MB** × **1,1 MB** |
| Saída das duas rotas | hash do texto, transcript real | **idêntica** (18.843 bytes) |
| Alocador do Nim × glibc | A/B com 200k strings | 48 MB → 48 MB × 47 MB → **4 MB** |
| `docker` × `podman` | `MemoryCurrent` por cgroup | 60 MB + 27 MB × 0 ocioso |

## 4. O que foi feito (parte 1)

PR #288, em `master`:

- **`deploy/app.service.template`** e
  **`src/donkey/app/service_handler.nim`**: a unit gerada carrega
  `MALLOC_ARENA_MAX=2` e `MALLOC_TRIM_THRESHOLD_=131072`. Dois caminhos
  geram a unit, então há um teste de deriva (`tests/app/t_service_unit.nim`)
  que falha quando eles divergem.
- **`src/donkey/infra/allocator.nim`**: `trimHeap()` chama `malloc_trim(0)`.
  A resolução é por **referência fraca** — `dlsym` exigiria `GLIBC_2.34` e
  o CI tem piso 2.28; a imagem Docker é musl, que não tem o símbolo.
  Verificado nas duas: glibc devolve 64 MiB (`malloc_trim@GLIBC_2.2.5`),
  musl resolve para 0 e o link não quebra.
- **`src/donkey/app/heartbeat.nim`**: `registerAllocatorTrimTask`, uma
  chamada por tick (60 s); `nil` desliga. Fiação em `src/donkey.nim`.

Verificação em produção: `strace -e trace=madvise` mostra
`madvise(MADV_DONTNEED)` a cada 60 s no processo vivo. Pico 198 → 71 MiB,
swap 129 → 2 MiB, CPU inalterada (1,56% → 1,55–1,62%).

## 5. O que fica (partes 2 a 4)

Detalhado como E33–E36 no PRD. Em ordem:

1. **Contexto recente pela cauda** (E33): 24 ms → <1 ms, sem teto de
   crescimento. É o mais barato e o de efeito imediato.
2. **Um `readContext` por turno** (E34): hoje são 2 (orchestrator +
   `tkLoadCtx`), cada um com 2 queries e 220 KB de string.
3. **Orçamento de memória** (E35): `ContextMemoryNodeLimit=200` nós e
   `MemoryContentReadLimit=16 MiB` não são teto útil; o teto deve ser em
   bytes (proposta: 16 KB), e o dump só deve ser montado quando a recall
   não for substituí-lo.
4. **Retenção de sessões** (E36): 8,3 MB hoje, sem `prune`, alimentando o
   item 1 e a busca em conversas.

## 5.1 Efeito no cache de prompt

O cache do provider depende de prefixo estável. O E8.1 já separa isso:
`assembleTurnContext` ("everything that changes from one turn to the next, in
one block that goes with the person's message") põe recall, mensagens
recentes, compromissos e skills **na mensagem da pessoa**, deixando tools +
system com os mesmos bytes. Então:

- **E33 (cauda)**: saída byte-a-byte igual à anterior (hash `5623474764211039552`,
  18.843 bytes no transcript real). Não toca o caminho do cache; não há o que
  invalidar.
- **E35 (orçamento)**: também não mexe no prefixo estável. Ele reduz o bloco
  que muda a cada turno (220 KB → 16 KB), o que **diminui tokens de entrada**
  e **atrasa a compactação** — o dump antigo, além de ser pago no turno,
  ficava na história e apressava o corte.

## 6. Alternativas descartadas

- **`-d:useMalloc`** (todo o heap no glibc): resolve de verdade — medido,
  48 MB → 4 MB —, mas troca o alocador de todo o projeto. Com o pico já em
  71 MiB, é complexidade sem necessidade demonstrada. Reabrir se o pico
  voltar acima de ~120 MiB.
- **`dlsym` para `malloc_trim`**: exigiria `GLIBC_2.34`; o CI reprova acima
  de 2.28.
- **`mallopt(M_ARENA_MAX)` em código**: funcionaria sem systemd, mas o
  `when defined(musl)` não é definido para código de usuário no Nim 2.4
  (verificado) e a chamada quebraria o build da imagem Docker.
- **Podman no lugar do Docker**: economiza ~41 MiB no host e ~43 MiB por
  execução de sandbox, mas exige `--userns=keep-id` no argv de
  `buildOciCodeArgv` (rootless mapeia `--user 1001` para o subuid, e os
  arquivos do workspace sairiam com dono 166536). Ganho no host, não no
  Donkey.
- **Ajustar `vm.swappiness`**: mudaria a política da máquina, não do
  processo, e o #288 já zerou o swap do daemon.

## 7. Verificação

- Testes: `tests/app/t_service_unit.nim`, `tests/infra/t_allocator.nim`,
  `tests/app/t_heartbeat.nim` (os dois primeiros falhavam antes do código).
- CI verde no PR #288 (build, 4 shards de teste, docs, package).
- Produção: pico, swap e CPU medidos antes/depois; `madvise` confirmado.

## 8. Arquivos alterados (parte 1)

```
deploy/app.service.template
src/donkey/app/heartbeat.nim
src/donkey/app/service_handler.nim
src/donkey/infra/allocator.nim
src/donkey.nim
tests/app/t_heartbeat.nim
tests/app/t_service_unit.nim
tests/infra/t_allocator.nim
```
