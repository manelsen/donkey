# PRD Rede — E14.0: linha de base dos caminhos de saída

> Conferido em 12/12/2026 no `master` `1cc342b9`, por leitura do código
> (`adapters/http`, `adapters/network`, `app/tools`, canais e wiring).
> Pergunta desta etapa: para cada caminho de saída HTTP do daemon, **onde o
> nome é resolvido e quantas vezes** — antes de mexer no transporte (E14.1).

## Resumo: três famílias de transporte

| Família | Transporte | Quem usa |
|---|---|---|
| **A. HTTP pelo `StdHttpAdapter`** | `adapters/http/std_http.nim` → `deadline_transport` (pool de threads, Chronos + bearssl) | quase tudo: providers, canais HTTP, MCP HTTP, A2A cliente, ferramentas web/GitHub, OTLP, embeddings |
| **B. Socket direto (`std/net`)** | `sock.connect(hostname, port)` — o stdlib resolve dentro do `connect` | gateways WebSocket permanentes (Discord, Slack Socket Mode, QQ oficial, Mattermost), IRC, IMAP/SMTP do canal de e-mail |
| **C. Processo filho** | MCP stdio, skills Deno, navegador (Lightpanda/Chromium), `simplex-chat` e `signal-cli` locais | a resolução acontece **fora** do daemon (ou nem há rede: unix socket/loopback) |

O E14 mexe na família **A** (R1/R2 falam do `StdHttpAdapter`). A família B
resolve uma vez por conexão, pelo resolver do stdlib, sem allowlist nem
cheque de IP — está inventariada abaixo para a decisão ser visível, mas
fechar a janela dela não é o E14 como escrito.

## Como a família A resolve hoje

- `StdHttpAdapter.requestWithRetry` (`std_http.nim`): checa a **allowlist por
  nome** (`isHostAllowed`, sufixo de host) e o circuit breaker **antes** de
  qualquer resolução. Allowlist vazia = qualquer host.
- Cada tentativa chama `transportRequest` (`deadline_transport.nim`), que no
  worker resolve **uma vez por hop** com `resolveTAddress(hostname, port)`
  (`readyToConnect`), guarda os endereços em `HttpAddress.addresses` e o
  Chronos conecta neles **em ordem, sem resolver de novo** (conferido no
  fonte do Chronos 4.4.1: `resolve()` devolve `address.addresses` quando
  preenchidos). Com proxy de egress configurado, quem resolve é o proxy
  (túnel CONNECT) e a resolução local é pulada.
- **Nenhuma conferência dos endereços resolvidos acontece no transporte**:
  nem allowlist por IP, nem `blockIfPrivate`. A guarda de IP
  (`safeResolve`/`blockIfPrivate`, todos os endereços públicos) só é chamada
  por quem pede — hoje, só as ferramentas web e o navegador.
- **Retries multiplicam resoluções**: cada tentativa do `requestWithRetry`
  é uma chamada nova ao transporte, com resolução nova. POST/PATCH só
  repetem quando o adapter permite (`retryNonIdempotent`).
- **Redirects** são seguidos dentro do `perform` do transporte (salvo
  `redirectLimit = 0`): hop no mesmo host **reusa** os endereços já
  resolvidos (cópia do Chronos no `redirect`); hop para outro host ganha
  `HttpAddress` novo e resolve de novo — com a allowlist conferida por nome
  em todo hop (`hopAllowed`), mas, de novo, sem conferência dos IPs.

## Tabela por caminho

Contagem de resoluções por **chamada lógica** (sem contar DNS repetido de
cache do resolver do sistema operacional).

| Caminho | Transporte | Onde resolve | Quantas vezes | Guarda hoje |
|---|---|---|---|---|
| Providers LLM (todos os adaptadores; `postNoRedirect`, sem redirect) | A (`provider_http.nim`) | `resolveTAddress` no worker do transporte | 1 por tentativa; POST não repete (`retryNonIdempotent=false`) ⇒ **1** | sem allowlist, sem cheque de IP; destino é o da configuração (incl. Ollama local declarado) |
| Catálogo de modelos live (`model_catalog.nim`) | A | idem | 1 por tentativa (até 3) | idem |
| Embeddings, reranking, Backtrail (Perplexity), registro ClawHub | A (instâncias próprias de `StdHttpAdapter`) | idem | 1 por tentativa, conforme os retries de cada adaptador | idem |
| Canais HTTP de requisição/resposta (Telegram `getUpdates`/envio, Discord REST, Slack Web API, WhatsApp Cloud, Teams, Google Chat, Mattermost REST, WeCom, WeChat, QQ, Feishu, DingTalk, LINE, Matrix, SMS/Twilio) | A (um `StdHttpAdapter` por adaptador) | idem | 1 por tentativa; laços de polling resolvem a cada volta/tentativa | em geral sem allowlist; **ntfy e BlueBubbles** declaram `allowlist = @[host configurado]` (só por nome) |
| Ferramenta `web_fetch` / `http_fetch` | A via `getNoRedirect`, um hop de cada vez (`fetchWithRedirectPolicy`) | **2× por hop**: `resolveHost`→`safeResolve` (`getAddrInfo`, no app) **e** `resolveTAddress` no transporte; as tentativas do adapter repetem só a do transporte | 1 (app) + até 3 (transporte) por hop, ≤5 hops | **a única com cheque de IP**: `isAllowedPublicUrl` (regras/allowlist) + `safeResolve` exige **todos** os endereços públicos, por hop — mas o transporte resolve de novo ao conectar: **a janela de rebinding** (documentada no próprio `web_tools.nim`) |
| Ferramenta `web_search` (Brave) | A (`http.get`) | só no transporte | 1 por tentativa | regras de URL por nome (`isAllowedPublicUrl`); sem cheque de IP |
| Ferramentas GitHub (`github`, via `offLoopIo`) | A (`offloop_jobs`, `allowHosts` da chamada) | só no transporte | 1 por tentativa | allowlist por nome (`api.github.com`); sem cheque de IP |
| Delegação A2A (`delegate_to_agent` → `offLoopIo.httpPost`) | A (`httpPostJob`) | só no transporte | 1 por chamada (POST sem retry no job; poll de `GetTask` repete a chamada) | `allowlist = @[agent.host]` por nome; sem cheque de IP |
| MCP por HTTP (+ OAuth) | A (`postNoRedirect`, 1 tentativa) | só no transporte | **1** | sem allowlist, sem cheque de IP; URL é a da configuração do operador |
| Exportação OTLP de traços | A (`offLoopIo.httpPost` p/ `OTEL_*_ENDPOINT`) | só no transporte | 1 por exportação | host do endpoint configurado |
| STT/TTS (`transcribe_audio`, `text_to_speech`) | A (porta montada no job off-loop, `web_tool_jobs.nim`) | só no transporte | 1 por tentativa | a do adaptador/provider configurado |
| Navegador (`browser.nim`, Lightpanda no processo / Chromium) | C | o app resolve e valida todos os endereços (`safeResolve`) **antes** de entregar a URL; o **processo do navegador resolve de novo** ao conectar | 1 (app) + 1 (filho) por URL principal | cheque de IP no app; janela de rebinding documentada — **fora desta PRD (R3)**, sai com o E25 |
| Gateways WebSocket permanentes (Discord, Slack Socket Mode, QQ oficial, Mattermost) e cliente WS genérico | B (`persistent_socket` → `ws_client`: `sock.connect(host)`) | dentro do `std/net` | 1 por (re)conexão | nenhuma no daemon; TLS pelo nome (SNI/cert) |
| IRC | B (`sock.connect` + OpenSSL) | dentro do `std/net` | 1 por (re)conexão | nenhuma; TLS sempre |
| E-mail (IMAP de entrada, SMTP de saída) | B (`sock.connect`; IMAP em `AF_INET` explícito) | dentro do `std/net` | 1 por sessão/conexão | nenhuma |
| MCP stdio, skills Deno | C (subprocesso) | fora do daemon | — | sandbox do Deno (`--allow-*`) / o próprio servidor |
| Signal (`signal-cli`), SimpleX (`simplex-chat`) | C: unix socket local / WebSocket loopback | não há nome público | — | local |
| Servidor A2A e gateway HTTP (OpenAI-compat) | — (entrada) | `resolveTAddress(host, AF_INET)` em `gateway_server.nim` é para **escuta** (bind), não saída | — | — |

## O que isto diz para o E14.1

1. **O ponto único de resolução da família A já existe**: é o
   `readyToConnect` do `deadline_transport`, uma vez por hop, com os
   endereços guardados no `HttpAddress` que o Chronos usa sem re-resolver.
   O E14.1 troca esse passo por "resolver uma vez, conferir **todos**,
   conectar no primeiro aceito" (R1) — a estrutura não muda.
2. **A conferência dos IPs não existe no transporte**: hoje ela só aparece
   no `web_fetch` (e no navegador), e mesmo lá é refeita a resolução pelo
   transporte. Com R2, a conferência passa a valer para toda a família A
   com a guarda ligada; os destinos internos **declarados** (Ollama, um
   provider local, um agente A2A em loopback) continuam alcançáveis pela
   allowlist que já existe — o desenho precisa dizer como a lista declara
   "este host pode ser interno" (hoje ela é só uma lista de nomes).
3. **Retries e redirects** já estão cobertos pela estrutura: cada
   tentativa/hop novo passa pelo mesmo `readyToConnect`. O hop de mesmo
   host que reusa endereços no Chronos é o caso a preservar com cuidado —
   reusar endereço **conferido** é exatamente a promessa.
4. **Família B fora do alcance escrito de R1/R2**: WebSocket permanente,
   IRC e e-mail resolvem no `std/net` sem conferência. Se a promessa "um
   endereço conferido é o endereço conectado" deve valer para eles também,
   é decisão nova — não está nas R1–R7.

## Decisão de desenho do E14.1 (mantenedor, 12/12/2026)

Como declarar os destinos internos que podem resolver para endereço
privado: **a allowlist do adapter exempta**. No transporte: resolvem-se
todos os endereços do nome; se o host (ou `host:port`) está na allowlist
do adapter, é destino declarado e conecta; fora dela, **qualquer**
endereço privado no resultado recusa a requisição inteira — nenhum
destino é tentado. Providers locais (Ollama e afins) passam a declarar o
host da base na allowlist no wiring. IP literal na URL e `localhost`
declaram o destino por si (não há nome para rebindar) e não passam pela
conferência — é o que mantém os servidores de teste em `127.0.0.1`
funcionando sem allowlist.
