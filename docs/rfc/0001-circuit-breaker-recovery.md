# RFC 0001 — Recuperação do circuit breaker HTTP

- **Status:** implementado no código; testes verdes; **deploy pendente**
- **Data:** 30/11/2026
- **Contexto:** incidente de indisponibilidade do Telegram (23/11–30/11) e
  OOM-kill do daemon/BOINC na madrugada
- **Arquivos de planejamento relacionados:** [`docs/ROADMAP.md`](../ROADMAP.md),
  [`docs/prd/PRD-roadmap.md`](../prd/PRD-roadmap.md). Não havia RFC neste
  repositório; este é o primeiro documento com esse formato.

---

## 1. Problema

`StdHttpAdapter` mantém um circuit breaker por host
(`adapters/http/circuit_breakers.nim`). O comportamento anterior:

- depois de `maxFailures` (3) falhas consecutivas, o breaker abre;
- o estado só voltava a `csClosed` quando **um request real** chegava e o
  cooldown de 60 s já tinha passado;
- não havia probe controlado: vários chamadores podiam atravessar o cooldown
  juntos e inundar um host que ainda estava se recuperando;
- não havia como o operador forçar a recuperação sem reiniciar o daemon.

Na prática, uma sequência de DNS quebrado, HTTP 502 e timeouts de deadline
abriu o breaker do `api.telegram.org`. Como o canal Telegram só voltava a
tentar quando uma nova mensagem chegava, o breaker podia permanecer aberto
por tempo indeterminado — e o operador não tinha uma saída manual.

## 2. Objetivo

1. **Recuperação automática:** passado o cooldown, admitir **um único probe**.
   Se ele responder, fechar o circuito; se falhar, reabrir e reiniciar o
   cooldown.
2. **Recuperação manual:** `donkey ctl breaker reset <host>` via IPC, sem
   reiniciar o daemon.
3. **Não transformar resposta do host em falha:** 429 (flood control), 409
   (conflito de polling) e corpo grande demais significam que o host
   respondeu; devem **liberar** o probe e manter o circuito fechado.

## 3. Modelo de estados

`CircuitBreaker` ganhou `probeInFlight: bool` e transições puras em
`core/reliability.nim`:

| Estado | `allowsRequest(now)` | Efeito |
|---|---|---|
| `csClosed` | sempre `true` | nada |
| `csOpen` | `now - lastFailure > resetTimeout` → `true` | passa para `csHalfOpen`, zera `failCount`, marca `probeInFlight` |
| `csOpen` | dentro do cooldown → `false` | falha rápida |
| `csHalfOpen` | `not probeInFlight` → `true` | marca `probeInFlight`; os demais chamadores falham rápido |
| `csHalfOpen` | `probeInFlight` → `false` | não deixa outro chamador pegar carona no probe |

Transições de resultado:

- `noteSuccess()`: `csClosed`, `failCount = 0`, `probeInFlight = false`.
- `noteFailure(now)`:
  - em `csHalfOpen`: reabre (`csOpen`), `failCount = maxFailures`,
    `probeInFlight = false`, reinicia o cooldown;
  - em `csClosed`: incrementa `failCount`; abre ao atingir `maxFailures`;
  - em `csOpen`: atualiza `lastFailure` (estende o cooldown).
- `resetCircuitBreaker()`: volta ao estado inicial fechado (usado pelo reset
  manual).

O cooldown usa comparação estrita (`>`), então o probe só é admitido
**depois** de `resetTimeout` segundos completos.

### Por que um probe único

Sem `probeInFlight`, dez chamadores que chegam no mesmo instante após o
cooldown fariam dez requests contra um host ainda instável — exatamente o
comportamento de estouro que o breaker existe para evitar. O probe único
transforma a recuperação numa decisão controlada: ou o host voltou, ou o
cooldown recomeça.

### Respostas que não são falha de host

Em `std_http.nim`, os caminhos abaixo passaram a chamar `recordSuccess(host)`
antes de retornar/retentar:

- **429** — flood control: o host respondeu; o chamador trata o `retry_after`;
- **409** — conflito de polling (Telegram): retry com backoff, sem contar
  contra o breaker; ao esgotar, libera o probe;
- **corpo acima do limite** (`BodyTooLargeError`): o host respondeu; outra
  tentativa leria o mesmo excesso.

Sem isso, um probe bem-sucedido que recebesse 429 ficaria com
`probeInFlight = true` e bloquearia todos os demais requests até o próximo
cooldown.

## 4. Reset manual

Novo comando IPC (uma requisição/resposta JSON por conexão):

```
{"cmd":"breaker_reset","host":"api.telegram.org"}
→ {"ok":true,"data":{"host":"api.telegram.org","reset":true}}
→ {"ok":false,"error":"could not reset breaker for <host>"}
```

Fluxo no `ctl`:

```
donkey ctl breaker reset api.telegram.org
```

- `ctl_handler.ctlBreakerReset` → `ipcClient.queryBreakerReset` (socket Unix);
- `ipc_server` recebe `ResetProvider` (closure `resetCircuit(host)` montada em
  `donkey.nim`);
- `resetCircuit` fecha o breaker imediatamente se o host já é rastreado.
  Um host sem breaker devolve `false`; o próximo request cria um breaker novo
  já fechado, então o efeito prático é o mesmo.

O parâmetro `resetFn` é opcional (`nil` por padrão), então chamadas antigas de
`startIpcServer` continuam válidas.

## 5. Arquivos alterados

| Arquivo | Mudança |
|---|---|
| `src/donkey/core/reliability.nim` | `DefaultMaxFailures`, `DefaultResetTimeoutSec`, `newCircuitBreaker`, `allowsRequest`, `noteSuccess`, `noteFailure`, `resetCircuitBreaker`, campo `probeInFlight` |
| `src/donkey/adapters/http/circuit_breakers.nim` | usa as transições puras; novo `resetCircuit(name): bool` |
| `src/donkey/adapters/http/std_http.nim` | 429/409/corpo grande liberam o probe com `recordSuccess` |
| `src/donkey/adapters/ipc/client.nim` | `queryBreakerReset` |
| `src/donkey/app/ipc_server.nim` | `ResetProvider`, comando `breaker_reset`, parâmetro `resetFn` |
| `src/donkey/ports/ipc.nim` | documentação do protocolo |
| `src/donkey/ctl_handler.nim` | `ctlBreakerReset` e branch `ctl breaker reset <host>` |
| `src/donkey.nim` | monta `ipcResetFn` com `resetCircuit` e passa ao servidor IPC |
| `src/donkey/app/cli_help.nim` | linha de ajuda do comando |
| `README.md`, `docs/ARCHITECTURE.md` | nota operacional |

## 6. Testes

Adicionados/atualizados:

- `tests/core/t_reliability.nim`
  - cooldown admite **um** probe e sucesso fecha;
  - probe que falha reabre e reinicia o cooldown;
  - `resetCircuitBreaker` limpa falhas, estado e probe.
- `tests/app/t_ipc_server.nim`
  - `breaker_reset` encaminha o host ao `ResetProvider`;
  - host ausente e host recusado devolvem `ok:false`.
- `tests/http/t_deadline_transport.nim`
  - um 429 conta como host que respondeu e zera o `failCount`.
- `tests/app/t_cli_help.nim`
  - o help lista `ctl breaker reset <host>`.

Resultado da verificação nesta VPS:

| Verificação | Resultado |
|---|---|
| `tests/core/t_reliability.nim` | verde |
| `tests/app/t_ipc_server.nim` | verde |
| `tests/http/t_deadline_transport.nim` | verde |
| `tests/app/t_cli_help.nim` | verde |
| `tests/architecture/t_domain_purity.nim` | verde |
| `scripts/check_boundaries.sh` | verde (precisa de `rg` no `PATH`) |
| `tests/app/t_ctl_handler.nim` | não executado (build interrompido para liberar RAM) |
| `nim c src/donkey.nim` (build completo) | **OOM-killed (exit 137)** nesta VPS |

## 7. Limite desta VPS e deploy

A VPS tem 951 MiB de RAM, ~266 MiB livres e 2 GiB de swap; o build completo do
daemon (92 mil linhas + SQLite amalgamation) foi morto pelo kernel. `nim check`
também foi interrompido manualmente para não competir por memória.

Portanto:

- **Não** rodar `nim c src/donkey.nim` nesta máquina enquanto o daemon e o
  BOINC estiverem ativos.
- O build/deploy deve acontecer em CI ou numa máquina com mais RAM.
- O binário em `~/.local/bin/donkey` (28/11 16:27) **não contém** estas
  mudanças; o daemon em execução ainda tem o comportamento antigo.
- Deploy: compilar, validar os testes, copiar o binário e reiniciar o serviço
  (`systemctl --user restart donkey`). Rollback: manter o binário anterior e
  restaurá-lo.

## 8. Contexto operacional — BOINC e o OOM da madrugada

O incidente que abriu o breaker terminou com o daemon morto por OOM às
05:04 UTC e o BOINC/sidock às 05:07 UTC. Inspeção (somente leitura):

- `/etc/boinc-client/global_prefs_override.xml`
  - janela `start_hour=5`, `end_hour=9` (UTC);
  - `max_cpus=2`, `max_ncpus_pct=100`, `cpu_usage_limit=100`;
  - `ram_max_used_busy_pct=70`, `ram_max_used_idle_pct=70`
    (≈ 665 MiB de 951 MiB);
  - `run_if_user_active=1`, `leave_apps_in_memory=0`.
- `/etc/systemd/system/boinc-client.service.d/override.conf`
  - `CPUQuota=50%`, `Nice=19`, `IOSchedulingClass=idle`;
  - **sem** `MemoryHigh`/`MemoryMax`.

Leitura: a CPU já está limitada a 50% de um núcleo pelo cgroup; o risco real é
RAM. O limite de 70% do BOINC deixa pouco espaço para o daemon, e não há teto
de memória no cgroup para impedir que o BOINC cresça até o OOM killer matar o
processo errado (o daemon).

**Proposta (não aplicada, aguarda aprovação):**

1. Cgroup do BOINC:
   ```
   MemoryHigh=256M
   MemoryMax=384M
   MemorySwapMax=512M
   ```
2. Preferências do BOINC: `ram_max_used_busy_pct` e `ram_max_used_idle_pct`
   para 25–30, e `max_cpus=1` (a cota de CPU já é 0,5 núcleo; duas tarefas só
   dobram a RAM).
3. Alternativa: encurtar a janela (ex.: 05–07 UTC) ou desabilitar BOINC nesta
   VPS, se ele não for necessário.

## 9. Alternativas descartadas

- **Só aumentar o cooldown:** não resolve o bloqueio indefinido; só adia.
- **Deixar o primeiro request após o cooldown como probe, sem
  `probeInFlight`:** permite estouro simultâneo; foi o comportamento anterior.
- **Reset apenas por reinício do daemon:** caro e interrompe todos os canais;
  o IPC resolve sem downtime.
- **Reabrir o breaker em 429:** flood control não é falha de host e abriria o
  circuito justamente quando o host está saudável.
