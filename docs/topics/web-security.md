# Segurança web e egress — a conexão conferida

Toda saída HTTP do daemon passa pelo mesmo transporte
(`StdHttpAdapter` → `deadline_transport`), e é ele quem resolve nomes:

1. **Resolve uma vez por hop** — e o endereço resolvido é o endereço
   conectado. Não há segunda resolução entre a conferência e a conexão:
   um nome que aponta para fora da rede na conferência e para dentro dela
   um instante depois (*DNS rebinding*) não tem janela para trocar.
2. **Confere todos os endereços**, não só o primeiro a responder. Se
   qualquer um deles for privado/loopback/link-local/reservado
   (`blockIfPrivate`), a requisição inteira é recusada com
   `Network egress BLOCKED: '<host>' resolved to a private address (<ip>)`
   — nenhum dos endereços é tentado.
3. **Conecta pelo nome**: `Host`, SNI e verificação de certificado usam o
   nome da URL; só a conexão de baixo nível usa o endereço conferido.
   Um certificado válido só para o IP não passa; um válido para o nome
   passa, mesmo conectado pelo endereço resolvido.
4. **Redirects são hops novos**: cada hop (redirecionamento seguido pelo
   transporte ou pelo `web_fetch`, que segue os seus à mão) resolve e
   confere de novo. Hop para o mesmo host reusa os endereços já
   conferidos — reusar endereço **conferido** é a promessa, não um atalho.

## Destino interno declarado

Um nome que resolve para endereço privado só conecta se o destino foi
**declarado** — e a declaração é uma destas:

- o host (ou `host:porta`) está na **allowlist do adapter** que faz a
  chamada (ex.: o host de um agente A2A, o servidor Mattermost
  configurado, o host de um endpoint local de provider);
- a URL já traz um **IP literal** — não há nome para rebindar, o destino
  está escrito na URL;
- o nome é **`localhost`**, que declara loopback por definição.

Providers locais em texto claro (`http://` — Ollama, NIM local) declaram o
host da base automaticamente no funil de envio; endpoint `https://`
remoto nunca declara nada. Um servidor self-hosted alcançado por nome LAN
precisa entrar na allowlist do seu adapter; sem isso, falha fechado com a
mensagem acima.

## O que continua fora

- **O portão do navegador (E28.1/C5):** com o navegador configurado, todo
  pedido que **muda estado** (POST/PUT/PATCH/DELETE) é decidido antes de
  sair: só passa com uma autorização da pessoa para aquela **origem**
  (`browser:https://loja.example`, pelas permissões da E21); sem ela, o
  pedido é barrado e vai para `state/gate-log.jsonl` (C-I6 — o que a pessoa
  ouve sobre um envio vem do registro, não do relato do modelo). A query
  string nunca entra no registro nem na chave.
- **O preenchimento de login (`browser_fill_login`, E29.1/C6):** a pessoa guarda a senha do site no próprio cofre com `/senha <origem> <usuário> <senha>` (texto, em mensagem direta; por voz nunca). A ferramenta digita usuário e senha no executor, pela origem da página atual — uma origem pedida diferente da página é recusada antes de qualquer leitura do cofre — e não submete o formulário: o envio continua pedindo autorização ao portão. A senha não vai ao prompt, ao transcript, ao resultado da ferramenta nem a log nenhum (C-I3).
- **A tela do captcha/2FA (`browser_screen`, E29.2/C7):** a ferramenta liga o screencast CDP e o daemon serve a página mínima num link de uso único (token opaco, 15 minutos, uma sessão presa ao cookie do primeiro visitante; abrir uma tela nova revoga a anterior da mesma pessoa). A pessoa resolve o captcha/código na tela dela; frames e entrada viajam só entre ela, o daemon e o executor — nunca entram no histórico da conversa. Sem `DONKEY_SCREEN_BASE_URL`, o link usa o bind local (`DONKEY_SCREEN_BIND`/`DONKEY_SCREEN_PORT`, padrão loopback:9312): expor a pessoa é o túnel do operador.
- **O navegador** (Lightpanda/Chromium): o app resolve e valida antes de
  entregar a URL, mas o processo do navegador resolve de novo ao conectar.
  Com `DONKEY_BROWSER_IMAGE` (E25.1) ou `DONKEY_BROWSER_CHECKED_PROXY=1`
  (E25.2), a saída passa pelo proxy de endereço conferido do daemon — o
  navegador deixa de resolver nomes (Chromium/Edge; o Lightpanda 1.0.8
  não honra o `--http-proxy` na navegação e o resultado avisa). Sem
  isso, `DONKEY_BROWSER_PROXY` ou firewall de egress são a garantia forte.
- **Conexões permanentes em socket direto** (`std/net`): gateways
  WebSocket (Discord, Slack Socket Mode, QQ oficial, Mattermost), IRC e
  IMAP/SMTP do canal de e-mail resolvem dentro do `connect` do stdlib, uma
  vez por conexão, sem esta conferência. Estão inventariadas no histórico do
  git (o relatório-base foi removido junto com os PRDs antigos).
- **Processos filhos**: MCP stdio e skills Deno resolvem fora do daemon
  (o Deno sob suas flags `--allow-*`); Signal/SimpleX são locais (unix
  socket/loopback).

Mesmo com a conferência local, numa implantação exposta o proxy de egress
filtrante (`DONKEY_WEB_PROXY`) e o firewall continuam sendo a segunda
camada — a conferência fecha a janela de rebinding do próprio processo,
não substitui o perímetro.
