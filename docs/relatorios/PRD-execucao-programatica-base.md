# PRD Execução programática — linha de base (E37.0)

> Conferência em 14/12/2026 no GitHub do Hermes Agent (main) e no master do
> Donkey pós-#379. Fontes do Hermes: `tools/code_execution_tool.py`,
> `tools/code_execution_rpc.py`, `tools/code_execution_env.py` (lidos na
> íntegra o pipeline e os limites).

## O modelo do Hermes (PTC)

- A ferramenta `execute_code` recebe um script Python do modelo. Um módulo
  stub gerado (`hermes_tools.py`) expõe só `SANDBOX_ALLOWED_TOOLS ∩
  ferramentas habilitadas da sessão`: `web_search`, `web_extract`,
  `read_file`, `write_file`, `search_files`, `patch`, `terminal`.
- Transporte local: socket Unix (loopback TCP no Windows) para um **kernel
  persistente por conversa**; remoto: **arquivos de requisição** escritos
  no sandbox e sondados pelo host (`_rpc_poll_loop`), respostas em arquivos
  irmãos. Os dois compartilham `_handle_rpc_request`.
- Pipeline por chamada: token (constante, `secrets.compare_digest`, vazio
  falha fechado) → allowlist → orçamento (padrão 50) → despacho pelo mesmo
  `handle_function_call` das chamadas diretas → log com prévia de args.
  Recusas não consomem orçamento. `terminal` tem parâmetros bloqueados
  (`background`, `pty`, `notify`…) vindos do script.
- Só o `stdout` volta: teto de 50 KB (40% cabeça/60% cauda, marcador com
  contagens) e o resto derramado num arquivo `0600` paginável — “recuperar
  em vez de re-executar”. Erros das chamadas feitas e ignoradas pelo script
  são **superficados no resultado final** (`tool_errors_since`, até 5).
- Timeout padrão 300 s; stderr teto de 10 KB; spill com teto próprio.

## O Donkey hoje

- `execute_code` (`app/tools/code_tools` → `infra/sandbox/code_runner`):
  one-shot OCI (`--network=none`, workspace montado rw, rootfs read-only,
  tmpfs `/tmp`) ou Wasm (só workspace + scratch, sem rede por construção).
  Linguagens: Python, JavaScript e shell (default por linguagem em
  `domain/tools/code_pure`). Aprovação, timeout e tetos já existem na
  camada do handler; o script não tem canal de volta nenhum.
- Despacho único: `executeNativeTool` (async) com `NativeCtx` (que carrega
  `tools` da sessão e `restrictTools`/`allowedTools` de subagente) e
  `SessionState` — tudo o que a ponte precisa para despachar “como se fosse
  o turno”.
- Superfície comum sandbox↔daemon já posta: o workspace montado rw. Um
  diretório `.ptc/` dentro dele é legível/escritível dos dois lados, nos
  dois modos (OCI e Wasm) — é o que viabiliza o transporte por arquivos sem
  rede nem socket atravessando o container.
- O computador persistente por pessoa (E27) já dá o palco da fase 2
  (kernel com estado entre execuções), sem trabalho novo de isolamento.

## Conclusão para o desenho

O transporte por arquivos (poll) é o único que cabe nos dois sandboxes sem
mexer no endurecimento (P1 do PRD). O pipeline token→allowlist→orçamento→
despacho→log do Hermes mapeia direto sobre `executeNativeTool`. A primeira
fatia fica com leitura apenas e Python apenas para o stub ser um arquivo
stdlib único, testável com o `python3` do host onde ele existir.
