# PRD Execução programática de ferramentas: o script chama as ferramentas, só o resultado volta

> **Situação em 14/12/2026:** proposta executada autonomamente a pedido do
> mantenedor (pilha de PRs para revisão): PRD (esta), protocolo puro e a
> primeira fatia funcional. Decisões P1–P6 abaixo são **propostas do executor
> para revisão** — nenhuma toca invariante existente sem o desenho dizer.
>
> **Depende de:** [PRD Computador por pessoa](PRD-computador-por-pessoa.md)
> (o sandbox do `execute_code` e, depois, o computador persistente) e
> [PRD Aprovação acessível](PRD-aprovacao-acessivel.md) (as chamadas de dentro
> do script passam pelos mesmos portões de aprovação das chamadas diretas).
>
> **Modelo de referência:** o *Programmatic Tool Calling* (PTC) do Hermes
> Agent — conferido no código deles em 14/12 (ver linha de base).

## 1. Visão

Hoje, uma cadeia como “busca na web, lê as páginas, cruza com os arquivos
locais e me diz a conclusão” custa um turno de inferência **por elo**: cada
resultado intermediário volta ao modelo, gasta contexto e pede a próxima
chamada. O script que o modelo escreve no `execute_code` roda cego: não
consegue chamar ferramenta nenhuma.

Na execução programática, o script **chama as ferramentas de dentro**, via
RPC de volta ao daemon, e só o que ele imprimir volta ao modelo. A cadeia
inteira colapsa num turno; os payloads intermediários nunca entram no
contexto (o que também serve ao E33, contexto econômico).

## 2. Contexto (conferido em 14/12/2026)

- **Donkey hoje:** `execute_code` = script one-shot no sandbox OCI
  (`--network=none`, workspace montado rw, rootfs read-only) ou Wasm, via
  `app/tools/code_tools` → `infra/sandbox/code_runner`, com aprovação,
  timeout e teto de saída. Sem canal de volta: nenhum socket, nenhuma
  chamada de ferramenta de dentro do script.
- **Hermes (PTC):** a ferramenta `execute_code` gera stubs Python só para
  uma allowlist (`web_search`, `web_extract`, `read_file`, `write_file`,
  `search_files`, `patch`, `terminal` ∩ ferramentas da sessão). As chamadas
  voltam por RPC — socket Unix para um kernel persistente por conversa no
  backend local, ou **arquivos de requisição sondados** nos remotos — por um
  pipeline único: token → allowlist → orçamento de chamadas → despacho →
  log. Só o stdout volta (teto com spill paginável); padrão de 300 s e
  50 chamadas; erros de ferramenta dentro do script são **superficados no
  resultado final** para um script que ignora o erro não reportar sucesso.
- **Peças do Donkey que já existem:** o despacho único `executeNativeTool`
  (todos os portões num lugar só), o `FsRuntimePort` (o workspace é a
  superfície comum sandbox↔daemon), o padrão de servidor no laço
  (gateway/screen) e o computador persistente por pessoa (E27) como palco
  natural da fase 2.

## 3. Decisões (propostas para revisão)

| # | Decisão |
|---|---|
| P1 | **Transporte por arquivos no workspace, não socket.** O sandbox OCI roda `--network=none`; o workspace montado é a única superfície comum (e a única que o Wasm também tem). O script escreve requisições em `.ptc/requests/<id>.json`, o daemon sonda no laço, despacha e escreve `.ptc/responses/<id>.json`. É o transporte “poll” do Hermes — o mesmo que eles usam nos backends remotos. |
| P2 | **Mesmo despacho, mesmos portões.** Toda chamada do script entra por `executeNativeTool` com o `NativeCtx`/`SessionState` do turno: allowlist da sessão, subagente restrito, aprovações (o script bloqueia na resposta até a pessoa decidir) e registro valem igual. O RPC não abre caminho nenhum novo para ferramenta. |
| P3 | **Allowlist v1 só de leitura:** `web_search`, `web_fetch`, `read_file`, `find`, `grep`, `inspect_image`, `current_time` ∩ ferramentas da sessão (∩ `allowedTools` se subagente restrito). Escrita/`terminal`/`bash` ficam para a fase 2, com o desenho de aprovação avaliado. |
| P4 | **Opt-in por chamada:** `execute_code` ganha `with_tools: true`. Sem ele, o comportamento de hoje não muda em nada a forma (o script roda como sempre, sem `.ptc`). |
| P5 | **Limites espelhando o Hermes:** orçamento de 50 chamadas por execução (recusas não consomem), token por execução em arquivo `0600` dentro do `.ptc` (nunca em argv/env), timeout é o do `execute_code`, e o resultado final carrega o resumo de erros das chamadas que falharam — script que ignora erro não finge sucesso. |
| P6 | **Persistência só de dados por ora (decidido 14/12); kernel vivo depois, fora do computador:** o stub mantém um `state` (dict JSON) persistido em `.ptc-state/state.json` no workspace entre execuções one-shot — pegada ociosa zero, sem processo residente. O kernel vivo (variáveis em memória entre execuções), quando houver uso real que o justifique, roda num **container mínimo só com o interpretador**, um por pessoa, sob demanda e com desligamento por ociosidade — nunca dentro do computador da pessoa (a pegada dele é do computador, não do script) e nunca como processo do daemon no host (código do modelo só em sandbox). Escrita com aprovação e stub JS completam a fase 2; o protocolo de arquivos não muda. |

## 4. Fora de escopo

- Kernel vivo com estado em memória entre execuções (P6: persistência de dados já entra na fase 1).
- Ferramentas de escrita/`terminal`/`bash` dentro do script (P3).
- Backends remotos (o Donkey só tem sandbox local/Docker por despachante).
- Mudar o tool loop das chamadas diretas (uma chamada por turno continua o caminho normal).

## 5. Quality gates

Os de sempre (`CLAUDE.md`). Mais:

- **Nenhum teste precisa de Docker/Wasm reais**: o pipeline da ponte é testado com despacho falso sobre arquivos num diretório temporário.
- O script de exemplo dos testes roda num Python de verdade **só onde o interpretador existe** — o teste pula limpo quando não há (o stub é Python puro, stdlib apenas).
- **Nenhum segredo atravessa**: o token da ponte é o único segredo novo, vive num arquivo `0600` dentro do workspace da execução e morre com ela; env do sandbox continua a dos mínimos de hoje.

## 6. Invariantes

- **PTC-I1 – Nada sai sem portão.** Chamada de dentro do script passa pelos mesmos portões (allowlist da sessão, aprovação, restrições de subagente) que a chamada direta; o RPC não é um atalho.
- **PTC-I2 – O intermediário não vaza.** Só o stdout do script volta ao modelo; respostas de ferramentas ficam nos arquivos do run e são apagadas com ele. O log do run guarda ferramenta+args (prévia curta) e erro — nunca o payload inteiro.
- **PTC-I3 – Token ou nada.** Requisição sem o token da execução (ou com o dir errado) é recusada sem despachar; o token não aparece em argv, log nem resultado.
- **PTC-I4 – Teto é teto.** Estourado o orçamento de chamadas, o resto do script recebe o erro nomeado, uma por uma, sem despachar — e o resultado final carrega o resumo.

## 7. Épicos e etapas

### E37 — O contrato puro

#### E37.1: Protocolo e decisão

`domain/tools/ptc_pure`: formato requisição/resposta (arquivo JSON), a decisão pura (token → allowlist → orçamento → despacha) como função sobre valores, o resumo de erros do run e o fonte do stub Python (`donkey_tools`) como constante derivada uma vez.

**Aceite:**
- [ ] Testes do puro: token errado, ferramenta fora da allowlist, orçamento estourado (recusas não consomem), resumo só com erros, stub contém o protocolo esperado.
- [ ] Commit: `feat(ptc): o contrato puro da execução programática`.

### E38 — A ponte e o stub (fase 1)

#### E38.1: A ponte no laço

`app/ptc_bridge`: sonda `.ptc/requests` no laço enquanto um `execute_code` com `with_tools` roda; despacha via `executeNativeTool` com o contexto do turno (acumula `checkpointNow`/último `newHistory`), escreve a resposta atomicamente (tmp + rename pelo `FsRuntimePort`) e apaga o `.ptc` no fim.

#### E38.2: O `execute_code` com ferramentas

`with_tools: true` no schema do `execute_code`; Python apenas na fase 1; o stub é escrito em `.ptc/donkey_tools.py` e o script do modelo ganha o preâmbulo de import. Sem a flag, nada muda. O resultado final anexa o resumo `[ptc: N chamadas, M erros]`.

**Aceite:**
- [ ] Testes: pipeline da ponte com despacho falso (token/allowlist/orçamento/erro viram resposta nomeada; sucesso consome orçamento); integração com Python real onde houver interpretador (script chama `read_file` duas vezes e imprime a conclusão; sem a flag, o mesmo script falha por não ter `tools`).
- [ ] Commit: `feat(ptc): execute_code chama ferramentas via ponte`.

### E39 — Depois (desenho, sem implementação nesta entrega)

Escrita com aprovação dentro do script, kernel vivo em container mínimo próprio (P6) e stub JS — etapas a detalhar quando a fase 1 estiver medida em uso.
