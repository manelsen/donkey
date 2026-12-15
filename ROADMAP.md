# ROADMAP — Donkey

> **Fonte única de verdade** para o que está pendente no Donkey.
> Atualizado em 15/12/2026, sobre `master` em `60eedade`.
>
> Os antigos `docs/ROADMAP.md`, `docs/prd/*`, `docs/relatorios/PRD-*`, `docs/rfc/*`
> e o `PRD.md` da mineração do Hermes foram consolidados neste arquivo e
> removidos. O histórico completo continua no git; referências a épicos (E1–E39)
> e RFCs em comentários de código são históricas.

## 1. Execução programática de ferramentas — PTC (E37–E39)

**Estado:** fase 1 mergeada em `master` pela pilha #380 → #381 → #382 → #384
(docs, contrato puro, ponte por arquivos, persistência de dados).

Entregue:

- `domain/tools/ptc_pure.nim`: decisão token → allowlist → orçamento, wire
  format JSON em arquivo, resumo de erros e stub Python.
- `app/ptc_bridge.nim`: ponte por arquivos no workspace, token `0600`,
  orçamento de 50 chamadas, despacho pelo `executeNativeTool` do turno.
- `execute_code` com `with_tools: true` (Python na fase 1), allowlist só de
  leitura e `.ptc-state/state.json` persistindo dados entre execuções one-shot.

Decisões P1–P6 implementadas na fase 1:

- **P1** — transporte por arquivos no workspace (`.ptc/requests`/`responses`),
  não socket; o workspace é a única superfície comum OCI + Wasm.
- **P2** — mesmo `executeNativeTool` e os mesmos portões (allowlist da sessão,
  aprovação, restrição de subagente) para chamadas do script.
- **P3** — allowlist v1 só de leitura: `web_search`, `web_fetch`, `read_file`,
  `find`, `grep`, `inspect_image`, `current_time`.
- **P4** — opt-in por chamada: `execute_code` ganha `with_tools: true`.
- **P5** — orçamento de 50 chamadas por execução, token `0600` no workspace,
  resumo de erros no resultado final e timeout do `execute_code`.
- **P6** — persistência só de dados por ora; kernel vivo em container mínimo
  próprio fica para depois.

**Pendências:**

- **E39 (fase 2):** escrita/`bash` dentro do script com aprovação, kernel vivo
  em container mínimo sob demanda (nunca no processo do daemon nem dentro do
  computador da pessoa) e stub JS.

## 2. WhatsApp via GOWA (E30–E32)

**Estado:** E30–E32 mergeadas em #379, com fixtures **provisórias** derivadas
da spec oficial do GOWA v9.10.0.

**Pendências:**

- Re-gravar tráfego real com número pareado, mantendo os mesmos nomes de
  arquivo de `tests/fixtures/gowa/v9.10.0/`; até lá o parser é tolerante a
  campo ausente e os testes citam a fonte de cada fixture.
- **BSUID (WA-009):** responder com `recipient` (sem `to`) quando o remetente
  vier só como BSUID; templates de autenticação continuam exigindo telefone
  (erro 131062). O adapter ainda envia sempre com `to`.

## 3. Itens abertos das frentes já concluídas

Nenhum está agendado.

| Item | Frente | Limite atual |
|---|---|---|
| Teams: edição de mensagens | E2 | arquivos e cartões com botões entram e saem; falta editar mensagens |
| MCP sampling por HTTP | E5 | só servidores stdio podem pedir sampling |
| Skill novo de usuário | E5 | ferramentas aparecem a partir da mensagem seguinte (listagem em segundo plano) |
| IRC sem arquivos | 2ª rodada | o protocolo não carrega arquivos; só links |
| Fila de mensagens mortas para ferramentas | 2ª rodada | só envios entram na fila; falha de ferramenta volta ao modelo no mesmo turno |
| Resposta longa reenviada pela fila | 2ª rodada | resposta dividida que falhou no meio volta inteira e pode repetir pedaços |
| Revisão de memória | E7.4 | revisão cuida só de skills; fatos ficam no MAGMA |
| Jornada como grafo | E7.7 | só em texto (`ctl` e TUI) |
| Custo nos insights | E7.8 | sem tabela de preços; `/insights` e `ctl insights` mostram tokens |
| Canal como processo | E12.3 | só IRC, Mattermost e Discord; Slack (Socket Mode), QQ oficial, ntfy, SimpleX e BlueBubbles ainda são thread supervisionada e um `Defect` derruba o daemon |
| A2A sem streaming e sem arquivos | E13.4 | só texto; `SendStreamingMessage`, push e partes de arquivo não existem; agente remoto que segura `SendMessage` >30 s estoura o prazo |
| A2A como identidade própria | E13.4 | agente pareado age como a pessoa que o pareou, sem identidade de permissões menores |

## 4. Atualização em VPS com pouca memória (E14)

- **E14.1** — correção do reset de circuit breaker está em `master`; falta
  publicar/implantar na VPS e validar checksum, `ctl status`, um turno completo,
  `ctl breaker reset` e `--rollback`.
- **E14.2** — reproduzir o OOM do build no limite da VPS (951 MiB de RAM,
  2 GiB de swap); o ensaio local com Nim 2.4.2/GCC 13.3.0 passou e não
  reproduziu o OOM.
- **E14.3** — validar convivência com BOINC (limites de cgroup e preferências);
  depende de janela/aprovação do operador.
- **E14.4** — limites de turnos, JSON e orçamento HTTP já aplicados e
  verificados localmente.

## 5. Contexto econômico (E33–E36)

- D1 (heap devolvido ao kernel, #288), P1/P3 (orçamento de memória e cauda do
  transcript, #290/#291) e P4 (retenção de sessões, #301/#307) aplicados.
- **P2/E34 pendente de confirmação/aplicação:** `readContext` uma vez por turno
  e reutilização do `UserContext`; hoje ainda há múltiplas chamadas
  (`orchestrator`, `session_bootstrap`, `memory_agent`).

## 6. Memória — texto como verdade (RFC 0003)

Implementado: ledger append-only (E1), backfill/reindex e inversão de
autoridade (E2), abstenção no recall por `DONKEY_RECALL_MIN_SCORE` (E3),
dedupe determinístico e contador de acesso (E4.1/E4.2).

**Pendências de desenho/decisão:**

- **E4.3** — esquecimento por frequência usando `memory/access.json` (os dados
  já existem; a política não foi decidida).
- **Etapa 4** — transformar `MEMORY.md` de dump em índice legível gerado do
  store; reescrita recursiva por LLM continua descartada.

## 7. Pendências fora do código

- Revogar a chave da OpenRouter que foi exposta em conversa e conferir o uso
  desde então.
- Ativar o Backtrail: `donkey ctl secret set PERPLEXITY_API_KEY` e reiniciar
  (falta só a chave; a Perplexity confirmou em 14/12/2026 que não treina com
  os dados da API).
- Testar streaming do Bedrock com credenciais reais da AWS.
- BSUID (WA-009): follow-up de código listado em §2.

## 8. Decidido não fazer

| Item | Motivo |
|---|---|
| Plugins carregados no processo | MCP (local/remoto, OAuth) e skills Deno em sandbox são o sistema de extensão; nada de código de terceiro no processo |
| Geração de imagem | fora do escopo do assistente |
| OAuth de provider (assinaturas em vez de chave) | recusado em 18/11/2026; não há device-code flow, token store nem refresh |
| Dashboard web | gestão fica na TUI |
| Replay de traço | traço não guarda conteúdo; exportação via OpenTelemetry |
| Bots isolados (usuários/memória por bot) | multi-bot é só fachada; isolamento total seria uma instância por cliente |
| `-d:useMalloc` (D2) | medido; só reabrir se o pico de heap voltar a subir |
| Podman no lugar de Docker (D3) | economiza RAM no host, não no Donkey, e exige userns |

## 9. Regras de execução

- TDD com vermelho visível; um PR por história; merge só com CI verde e
  revisão respondida; nenhuma linha de atribuição de IA.
- Antes do primeiro push: suíte completa, build e `bash scripts/check_boundaries.sh`
  verdes. Nas correções de revisão: testes dos arquivos tocados + build.
- Todo comando em segundo plano tem limite de tempo (`timeout`).
- Arquitetura hexagonal: `domain/` puro, sem I/O nem exceções; I/O falível
  retorna `Result[T, string]`; `try/except` só em adapter; `isOkOr: discard`
  proibido em caminho operacional; Chronos em vez de asyncdispatch.
- O que não chega ao daemon não conta.
