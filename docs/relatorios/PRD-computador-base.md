# PRD Computador por pessoa — linha de base do navegador (E25.0)

Conferido no master em 13/12/2026 (pós-Proatividade). Decisão vigente:
**C1** — o navegador sai do processo do daemon. C2–C7 (escopo, isolamento,
despachante, portão, cofre, tela) seguem em aberto para as etapas E26–E29,
a escrever a partir desta base e das decisões do mantenedor.

## O que o navegador faz hoje

- **Adapter:** `adapters/tools/browser.nim` (1405 linhas) sobre CDP
  (Chrome DevTools Protocol) por WebSocket (`adapters/channel/ws_client`).
  Uma thread dona (`adapters/tools/browser_executor.nim`) possui todos os
  subprocessos e conexões; pedidos e respostas cruzam um canal — o laço
  Chronos nunca espera o navegador.
- **Ferramentas:** `browser_navigate`, `browser_content`, `browser_click`,
  `browser_type`, `browser_screenshot` — o `ToolPort` normal, para sessões
  e agentes nomeados. **Nenhuma sonda de agente usa o navegador** (busca em
  `app/agent*.nim` sem resultado): quem o usa é só o laço de ferramentas.
- **Backends:** Lightpanda (padrão, `lightpanda serve`), Chromium ou Edge
  (`--remote-debugging-port`); escolha por `DONKEY_BROWSER_BACKEND` /
  caminho explícito. O binário do Lightpanda **não está instalado nesta
  máquina** — tamanho e RSS reais a medir na E25.1 com a imagem; o cabeçalho
  do adapter registra a alegação do projeto (9× menos memória que Chrome
  headless).
- **Por pessoa:** `BrowserToolRuntime` mantém um `BrowserTools` por
  usuário, com **porta CDP própria** (alocada a partir de 9222, sem
  compartilhamento — duas sessões nunca anexam à página uma da outra),
  fechamento ocioso em 900 s no heartbeat (`evictIdle`). Perfil de disco
  (cookies/localStorage) só quando o operador configura um diretório base:
  um subdiretório por pessoa, no disco do daemon, fora do paddock.

## Processo e ambiente — o problema que a C1 fecha

- O navegador é **subprocesso do daemon** (`startProcess`), mesmo usuário
  Unix, mesma árvore. O ambiente é filtrado por allowlist
  (`browserProcessEnv`: PATH, HOME, TMPDIR, LANG, USER e LD_*), então
  nenhuma variável do vault entra pela herança — mas, sendo filho do
  daemon com o mesmo uid, uma página ou script hostil que comprometa o
  renderer lê `/proc/<pid-do-daemon>/environ`, tenta ptrace conforme o
  `ptrace_scope`, e alcança tudo que o daemon alcança no host (disco do
  paddock inclusive). Filtrar env não fecha o mesmo-uid.
- O daemon **não** precisa do navegador como filho: o executor fala com ele
  só pela porta CDP loopback. Mover o processo para um container próprio é
  troca de transporte do spawn, não de protocolo.

## Rede hoje — a janela de rebinding

- Antes de navegar, o adapter confere a URL na daemon
  (`isHttpUrl` + `isPrivateUrl` + política `isAllowedBrowserRequest`, em
  `navigateTo` e de novo no despacho da ferramenta, antes de spawnar).
  A conferência resolve o nome **na daemon**; quem resolve de novo é o
  navegador (TOCTOU clássico): um DNS que responde público primeiro e
  privado depois entrega a página interna ao navegador — a janela que a
  PRD Rede documentou para o `web_fetch` e fechou no R1
  (`deadline_transport`), e que aqui segue aberta.
- Durante a navegação há um segundo portão por eventos CDP
  (`Fetch`/Network): pedidos bloqueados por política são contados e a
  política pode marcar violação — mas é reação, não conexão conferida.
- **Proxy opcional do operador:** `DONKEY_BROWSER_PROXY` vira
  `--proxy-server` do navegador (`proxyServer` no runtime). É um proxy de
  filtro do operador, não um proxy de endereço conferido: repassa o nome e
  resolve por conta própria.
- Esquemas não-HTTP(S) são recusados antes de chegar ao `Page.navigate`.

## O que a C1 precisa (desenho para E25.1/E25.2)

- **E25.1:** o Lightpanda (e Chromium/Edge quando configurados) roda num
  container próprio — um por runtime de pessoa, como hoje um processo por
  pessoa — sem variáveis da instância (teste: `docker inspect` do ambiente
  do container contra as chaves do vault), CDP publicado só em loopback na
  porta alocada de hoje; o daemon fala com ele como hoje. O runner OCI do
  sandbox (`infra/sandbox/code_runner`, um `ociRunActive` por vez) é o
  padrão a reaproveitar/estender; imagem do Lightpanda a confirmar na
  etapa (binário único, Zig — imagem mínima viável).
- **E25.2:** a saída do container passa por um **proxy de endereço
  conferido** hospedado no daemon (`--proxy-server=http://127.0.0.1:<porta>`):
  resolve uma vez, recusa se qualquer endereço for privado (a mesma regra
  do R1/`blockIfPrivate`), conecta ao endereço conferido mantendo
  Host/SNI/certificado — o navegador deixa de resolver nomes. Teste de
  rebinding no navegador (DNS que troca de resposta entre a conferência e
  a conexão) como o da PRD Rede.
- **Memória (para a C2):** um container por pessoa ativa com sessão aberta
  custa a RSS do navegador por pessoa; o limite de ligados e o desligamento
  por inatividade já existem hoje como evicção de processo (900 s) e viram
  limite de containers na E27.
