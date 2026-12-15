# Roadmap do Donkey

> Documento único de planejamento. Substitui `tasks/` (removido em 25/11/2026,
> histórico no git) e os PRDs encerrados. O detalhamento executável está em
> [`docs/prd/PRD-roadmap.md`](prd/PRD-roadmap.md), um épico por frente.
> Decisões abaixo tomadas pelo mantenedor em 25/11/2026.

## 1. Onde estamos (27/11/2026, `master` em `9ec4b4e8`)

- **Código:** 431 módulos e ~92 mil linhas em `src/`, 456 arquivos de teste,
  suíte completa verde. Arquitetura hexagonal com as fronteiras verificadas
  por testes de arquitetura.
- **Cobertura estimada:** ~83% (faixa 80–86%), contra ~91,9% do Hermes e
  ~73,8% do Pincer; quadro por domínio em
  `COMPARATIVO_DONKEY_PINCER_HERMES.md` (26/11), que sucede a série
  `COBERTURA_HERMES_VS_DONKEY_V*`: ~82,4% depois da segunda rodada, mais o
  auto-aprimoramento (E7), que soma memória de procedimento às ferramentas e
  à memória.
- **Canais (22):** Telegram, Discord, Slack, WhatsApp (Cloud API), Microsoft
  Teams, Google Chat, Mattermost, WeCom, WeChat, QQ (OneBot e oficial),
  Feishu, DingTalk, LINE, Matrix, Signal, IRC, SMS (Twilio), Email, ntfy,
  SimpleX, iMessage (BlueBubbles), CLI;
  multi-bot em Telegram, Discord, WhatsApp e Teams.
  Webhooks num receptor compartilhado; gateways de conexão permanente numa
  infraestrutura comum.
- **Providers:** OpenRouter, Anthropic, OpenAI, DeepSeek, Gemini, MiniMax, ZAI,
  Groq, Ollama, OpenCode Go e Zen, NVIDIA, Alibaba, Fireworks, Mistral, Bedrock
  e Azure OpenAI. Streaming pela rota escolhida, com tool calls.
- **Memória:** MAGMA em SQLite (busca híbrida semântica e lexical, grafo
  temporal), busca em conversas antigas, Backtrail (roteador de perguntas sobre
  o passado), datas relativas. Os `.md` do paddock são a vista legível.
- **Execução:** chamadas bloqueantes e streams fora do laço, em pools separados.
- **Observabilidade:** métricas Prometheus, traços por turno exportáveis em
  arquivo e por OpenTelemetry (OTLP/HTTP).
- **Entregas:** respostas que um canal recusa vão para uma fila de mensagens
  mortas e são reenviadas (1, 5 e 30 minutos); `donkey ctl deliveries`.
- **Auto-aprimoramento:** o agente escreve skills (`SKILL.md`) por pessoa,
  guardadas por uma guarda que bloqueia antes de gravar; uma revisão em
  segundo plano guarda o que merece, um curador consolida e arquiva, e
  `/learn`, `/refine`, `ctl skill learned` e `ctl insights` completam o ciclo.
- **Mídia nos canais (E9):** anexos entram em quase todos os canais; a
  ferramenta `send_file` sobe arquivo do paddock no Telegram, Mattermost,
  Teams, Discord, Slack e WhatsApp; o Teams é completo (imagens, cartão de
  consentimento, token de certificado, cartões com botões). O transporte HTTP
  lê no máximo 64 MiB de uma resposta (25 MB nos canais que baixam anexos).
- **Editores (E10):** `donkey acp` (Agent Client Protocol) no Zed e afins,
  pareado pela pessoa como um dispositivo (`/editor <código>`), com
  streaming, ferramentas, aprovações e leitura de arquivos do projeto.
- **Escrita no GitHub (E11):** abrir e fechar issues, comentar e rotular com
  o token de cada pessoa (`/github token`, só em conversa privada), sob uma
  política por repositório (`allow`, `ask`, `deny`; padrão `ask`).
- **Supervisão (E12):** as threads de canal e os drenos do laço rodam sob um
  supervisor à maneira do OTP (espera crescente, `down` por 5 minutos
  passados 5 reinícios em 5 minutos, `restarting` e `down` no status); uma
  exceção no dreno de um canal não derruba mais o daemon. IRC, Mattermost e
  Discord podem rodar como processo filho (`DONKEY_CHANNEL_PROCESSES`), o
  que isola um `Defect`.
- **A2A (E13.4):** o Donkey atende agentes pelo Agent2Agent v1.0
  (`A2A_PUBLIC_URL`; o agente se pareia como um editor e age como a pessoa)
  e delega aos agentes de `[[a2a.agents]]` (`delegate_to_agent`, aprovado a
  cada chamada; cai para v0.3 quando preciso).
- **Auditoria externa (26/11):** os cinco achados corrigidos (gravação
  exclusiva de anexos, `core` sem escrita em disco, heartbeat que não se
  repete, README fiel aos providers, provider estrito por agente).
- **Cache de prompt e contexto (E8):** o histórico só cresce (o contexto
  recuperado fica com a mensagem do turno; nada sai do começo), marcadores de
  cache para Claude, tokens do cache no uso, nos traços, nas métricas e no
  `/insights`; uma conversa longa é compactada em degrau (40% do contexto em
  modelos de 1M, 60% nos menores). Raciocínio adaptativo na Anthropic, com os
  blocos de raciocínio devolvidos intactos (Anthropic e Bedrock).

## 2. Primeira rodada: frentes decididas, todas feitas

| # | Frente | Decisão | Domínio (ganho estimado) | Épico |
|---:|---|---|---|---|
| 1 | Retomada de turno após queda | Retomar do início só se nenhuma ferramenta com efeito rodou; senão perguntar ao usuário. **Feito** (journal em `state/turns/`) | Durabilidade (~1 ponto) | E1 |
| 2 | Canal Microsoft Teams | Canal novo, antes do resto (há usuária em Teams). **Feito** (texto; anexos e cartões depois) | Canais (~0,5) | E2 |
| 3 | Multi-bot | Vários bots por canal numa instância; só a fachada (token, nome, persona, modelo); usuários, memória e sessões são os da instância. Telegram, Discord, WhatsApp e Teams. **Feito** (persona do operador em `{home}/agents/`; o bot que responde é o último com que a pessoa falou) | Multiagente (~1) | E3 |
| 4 | Kanban mínimo | Quadro de tarefas sem UI: ferramenta, comando e atribuição a agentes nomeados. **Feito** (`manage_tasks`, `/tasks`; tarefa de agente com prazo vira turno dele no dia) | Ferramentas (~1,5–2) | E4 |
| 5 | MCP sampling | Permitido com aprovação a cada pedido, e aprovação permanente por servidor como opção. **Feito** para servidores stdio; nenhuma chamada a MCP (stdio ou HTTP), a skill Deno ou a ferramenta nativa de rede (web, GitHub, git, transcrição, fala) segura mais o laço | Extensibilidade (~0,5) | E5 |
| 6 | Gestão pela TUI | Ampliar a TUI existente com ações de gestão; nada de UI web. **Feito**: usuários, pareamentos, agendamentos, aprovações (pendentes e permanentes), traços, agentes da instância (criar, editar e apagar num formulário) e saúde dos providers (chamadas, latência e cooldown da janela recente); o que ficou de fora está no §3 | Interfaces (~1,5) | E6 |

Ganho somado estimado: ~6 pontos, para ~84%. Medido depois (comparativo de
25/11): ~80,7%, pelos recortes do §3.

## 3. Itens abertos das frentes feitas

O que cada frente deixou de fora ao ser implementada. Nenhum está agendado.

| Item | Frente | Limite atual |
|---|---|---|
| Teams: edição de mensagens | E2 | arquivos entram e saem (com certificado, também nos apps de `[[bots]]`), cartões com botões; falta editar mensagens |
| MCP sampling por HTTP | E5 | só servidores stdio podem pedir sampling |
| Skill novo de usuário | E5 | as ferramentas aparecem a partir da mensagem seguinte (listagem em segundo plano) |
| IRC sem arquivos | 2ª rodada, frente 1 | o protocolo não carrega arquivos (só links, E9.5); só quem tem conta nos serviços da rede é atendido |
| Fila de mensagens mortas para ferramentas | 2ª rodada, frente 4 | só envios entram na fila: a falha de uma ferramenta volta ao modelo no mesmo turno, e um reenvio depois não teria quem recebesse o resultado |
| Resposta longa reenviada pela fila | 2ª rodada, frente 4 | uma resposta dividida que falhou no meio volta inteira, e os primeiros pedaços podem se repetir |
| Revisão de memória | E7.4 | a revisão cuida só de skills; os fatos ficam com o MAGMA, que já guarda cada turno relevante |
| Jornada como grafo | E7.7 | só em texto (`ctl` e TUI); o Hermes desenha um grafo no desktop |
| Custo nos insights | E7.8 | o Donkey não mantém tabela de preços; `/insights` (chat) e `ctl insights` mostram tokens |
| Canal como processo | E12.3 | só IRC, Mattermost e Discord; Slack (Socket Mode), QQ oficial, ntfy, SimpleX e BlueBubbles rodam como thread supervisionada, e um `Defect` neles ainda derruba o daemon |
| A2A sem streaming e sem arquivos | E13.4 | só texto; `SendStreamingMessage`, push e partes de arquivo não são oferecidos; um agente remoto que segura o `SendMessage` mais de 30 s estoura o prazo da chamada |
| A2A como identidade própria | E13.4 | o agente pareado age como a pessoa que o pareou (como um editor), com os poderes dela; não há identidade de agente com permissões menores |

Fechado em 27/11: o limite de tamanho no download. O transporte HTTP lê no
máximo 64 MiB de qualquer resposta (`DefaultMaxBodyBytes`) e para ali; os
canais que baixam anexos (Mattermost, SMS, Teams, Google Chat) leem no
máximo 25 MB, e um corpo maior é recusado sem nova tentativa.

Fechados em 26/11 (PR de itens abertos): promover uma skill para todas as
pessoas (`ctl skill promote`), `/insights` no chat (ferramenta `insights`), o
status dos canais sem socket contado (há quanto tempo chegou a última
mensagem) e, no Mattermost, os posts escritos com o socket caído (buscados ao
reconectar). Os que ficam: anexos no Teams, mídia nos canais novos e escrita
no GitHub são candidatas (§6) ou pedem decisão; sampling por HTTP exige o
transporte do MCP receber pedidos do servidor; a repetição de pedaços exige
que cada canal diga quais entregou; a skill Deno nova na mesma mensagem
esbarra na montagem síncrona da sessão; a revisão de memória e a jornada em
grafo são escolhas de desenho.

## 4. Segunda rodada (aprovada em 25/11)

Do comparativo de 25/11, em ordem de ganho estimado, seguidas dos itens
abertos do §3.

| Ordem | Frente | Ganho potencial | Referência | Estado |
|---:|---|---:|---|---|
| 1 | Canais: Mattermost, Google Chat, IRC, SMS | ~0,7 | Hermes `plugins/platforms` | **Feito** (#207 Mattermost, #208 SMS, #209 IRC, #210 Google Chat; só texto) |
| 2 | Ferramentas: GitHub e git nativos | ~0,5 | Pincer `tools/github`, `git_inspect` | **Feito** (#211; só leitura; I/O fora do laço) |
| 3 | Observabilidade: OpenTelemetry e replay de traço | ~0,5 | Pincer `trace_replay`, PromEx | **Feito** o OpenTelemetry (#212); replay recusado (§5) |
| 4 | Fila de mensagens mortas para envio e ferramenta | ~0,3 | Pincer `dead_letter_queue` | **Feito** para envios (#213); ferramentas no §3 |

Saíram da lista ao conferir o código: a API compatível com OpenAI já existe
(`/v1/chat/completions` com streaming e `/v1/models` no gateway); a guarda de
skills também (`saveSkillEntry` recusa permissões perigosas e a carga
revalida; a guarda do Pincer analisa o texto de um `SKILL.md`, e o skill do
Donkey é código num sandbox do Deno, onde essa análise vale pouco); OCR é
coberto por `inspect_image`, que usa um modelo com visão.

## 5. Terceira rodada: auto-aprimoramento (aprovada em 26/11)

Os sistemas de aprendizado do Hermes, todos (épico E7 no PRD). Decisões do
mantenedor: as skills aprendidas são **por pessoa** (nada aprendido com uma
pessoa chega a outra; o operador pode promover uma skill à mão); a revisão
em segundo plano usa um **modelo auxiliar barato** configurável (sem
configuração, a rota da sessão); toda skill nova ou alterada passa por uma
**guarda que bloqueia** exfiltração, injeção, caracteres invisíveis e
comandos destrutivos.

| História | Entrega | Estado |
|---|---|---|
| E7.1 Skills aprendidas | `SKILL.md` por pessoa no paddock, validação, guarda, proveniência, arquivar em vez de apagar | **Feito** (#220) |
| E7.2 `skill_manage` e `skill_view` | O agente cria, edita, corrige, arquiva e restaura; o índice entra no prompt a cada turno (sem cache de prompt, a nota de diferença do Hermes não é necessária) | **Feito** (#221) |
| E7.3 Uso | Contagem e último uso por skill | **Feito** (#222) |
| E7.4 Revisão em segundo plano | A cada 10 turnos ou 15 chamadas de ferramenta, uma cópia do agente com o modelo auxiliar guarda o que merece virar skill | **Feito** (#223) |
| E7.5 `/refine` e `/learn` | Revisão imediata; uma fonte vira skill, como turnos com prompt próprio | **Feito** (#224) |
| E7.6 Curador | No máximo a cada 7 dias: backup, arquiva o que não é usado há 90 dias (nunca o que a pessoa escreveu), funde quase duplicatas; `ctl skill rollback` | **Feito** (#225) |
| E7.7 Jornada | `ctl skill learned` e o detalhe da pessoa na TUI | **Feito** (#226) |
| E7.8 Insights | `donkey ctl insights`: turnos, tokens, ferramentas e falhas, providers, skills mais carregadas | **Feito** (#227); correções das revisões em #228 |

## 6. Quarta rodada (decisões tomadas em 26/11)

As seis candidatas do comparativo, épicos E8 a E13 no PRD, renumeradas em
26/11 (a escrita no GitHub subiu para E11, a supervisão para E12, os canais
restantes foram para o fim). Todos feitos em 27/11: E8 a E13, o A2A nos
dois sentidos incluído.

| Épico | Frente | O que entrega | Decisões pendentes |
|---|---|---|---|
| E8 | Cache de prompt | **Feito** (#232–#236; #237 e #238 completam: raciocínio devolvido intacto e histórico só de acréscimo): prefixo estável (o que muda a cada turno vai com a mensagem da pessoa), marcadores `cache_control` para Claude (Anthropic, Bedrock, OpenRouter), tokens do cache no uso, nos traços, nas métricas e no `/insights`, aviso de cache que nunca acerta, compactação de verdade (40% do contexto em modelos de 1M, 60% nos menores; `/compact` funciona) | Decididas em 26/11 |
| E9 | Mídia nos canais novos | **Feito** (#242, #243, #247–#249, #251–#253 e o PR de uploads): anexos entram em quase todos os canais; `send_file` sobe arquivo do paddock no Telegram, Mattermost, Teams, Discord, Slack e WhatsApp; o Teams completo (imagens, cartão de consentimento, token de certificado, cartões com botões) | Decididas em 26/11 |
| E10 | Interface para editores (ACP) | **Feito** (#256, #258, #260 e o PR de leitura): `donkey acp` no Zed e afins, pareado pela pessoa, com streaming, ferramentas, aprovações no editor e leitura de arquivos do projeto | Decididas: pareamento; memória compartilhada com os outros canais |
| E11 | Escrita no GitHub | **Feito** (#262 e o PR de escrita): abrir e fechar issues, comentar, rotular, com o token de cada pessoa (`/github token`, só em conversa privada) e política por repositório (`allow`, `ask`, `deny`; padrão `ask`) | Decididas: política por repositório; token da pessoa |
| E12 | Supervisão de adapters | **Feito:** E12.1 (auditoria e trava de padrões perigosos) e E12.2 (supervisor nas threads de canal e nos drenos, com `restarting` e `down` no status) feitos; E12.3, IRC, Mattermost e Discord como processo filho (`DONKEY_CHANNEL_PROCESSES`), que isola um `Defect` | Decidida: inspirar-se no OTP |
| E13 | Canais restantes | **Feito:** ntfy (#264), SimpleX (#265) e BlueBubbles/iMessage (#266) feitos; A2A feito: o servidor (v1.0, pareado como um editor) e o cliente (`delegate_to_agent`, com lista de agentes e aprovação) | Decididas: A2A entra, também como cliente |

## 7. Quinta rodada (proposta em 27/11, rascunhos)

Nascida do catálogo do Supernova de 27/11 (computador por pessoa, aprovação
acessível, mídia lida antes do turno, proatividade, endurecimento), cujo
modelo de PRD veio do retorno de uma profissional de acessibilidade. Cada
PRD tem seus épicos e cada épico, etapas atômicas, com aceite e commit
próprios. As cinco primeiras foram aprovadas em 05/12; a do WhatsApp via
GOWA segue aprovada em princípio; W2 a W8 confirmadas em 14/12.

| Ordem | PRD | Épicos | O que entrega | Decisões |
|---:|---|---|---|---|
| 1 | [Rede e interoperabilidade](prd/PRD-rede-e-interop.md) | E14–E16 | A conexão vai ao endereço conferido (fecha o *DNS rebinding* do HTTP); A2A provado contra o SDK oficial, com fixtures gravadas, prazo por agente e confirmação pelo operador; IRC contra um servidor real | R1 a R7 aprovadas (05/12) |
| 2 | [Mídia acessível](prd/PRD-midia-acessivel.md) | E17–E19 | Nada que a pessoa manda some; voz transcrita antes do turno e na memória; documento pelo essencial; `/voz`, `/transcricao`, `/curto`, `/longo`; a resposta nunca depende de ver | M3: um provider com visão que já temos; demais aprovadas (05/12) |
| 3 | [Aprovação acessível](prd/PRD-aprovacao-acessivel.md) | E20–E21 | Responder por botão, texto ou voz, reconhecido pelo código; só a pessoa decide; o pedido começa pelo essencial; do grupo para o privado; permissões com prazo e `/permissoes` | A5: o pedido fica pendente até 24 h; sem `ok`/`isso` no sim; "sempre" vale para `bash` (05/12) |
| 4 | [Proatividade](prd/PRD-proatividade.md) | E22–E24 | O Donkey puxa assunto: prazos, tarefas, o que a pessoa pediu para acompanhar; tetos, horário de trabalho, nunca duas sem resposta | P2: desligada por padrão, cada pessoa entra; até 3 fluidas por dia (05/12) |
| 5 | [Computador por pessoa](prd/PRD-computador-por-pessoa.md) | E25–E29 | O navegador fora do daemon (E25, proposto já); depois, se decidido, computador persistente, despachante sem o socket do Docker no daemon, portão de rede, cofre de senhas, tela | C1 aprovada (05/12); C2 a C7: vale, no desenho do Supernova; detalhes na linha de base |
| 6 | [WhatsApp via GOWA](prd/PRD-whatsapp-gowa.md) | E30–E32 | O GOWA como segundo modo do WhatsApp (a Cloud API continua): número comum, voz nativa, encaminhadas, sem janela de 24 h; a queda avisada por outro canal com o código de pareamento | Aprovada em princípio (27/11); W2 a W8 confirmadas (14/12); E30–E32 executadas com fixtures provisórias da spec (re-gravação pendente) |
| 7 | [Execução programática](prd/PRD-execucao-programatica.md) | E37–E39 | O script do `execute_code` chama as ferramentas via RPC (ponte por arquivos no workspace) e só o resultado volta: cadeias de ferramentas colapsam num turno, intermediários fora do contexto | Proposta em revisão (14/12): P1 transporte por arquivos, P2 mesmo despacho/portões, P3 allowlist só de leitura na fase 1 |
| 8 | [Contexto econômico](prd/PRD-contexto-economico.md) | E33–E36 | O turno custa o que a pergunta pede, não o tamanho do histórico: contexto recente lido da cauda do transcript, um `readContext` por turno, orçamento de memória em bytes no prompt, retenção de sessões | D1 aplicada (PR #288); P1/P3 aplicadas (#290/#291); P4 decidida e aplicada em 12/12 (E36.2, desligada por padrão) |

O WhatsApp via GOWA independe das outras e pode ser executado a qualquer
momento; ele destrava a proatividade no WhatsApp (sem a janela de 24 h) e o
áudio encaminhado da mídia. A mídia vem antes da aprovação porque a voz que decide um pedido (E20.3)
precisa da transcrição antes do turno (E18.1); as demais etapas da aprovação
não dependem dela.

## 8. Decidido não fazer

| Item | Motivo |
|---|---|
| Plugins carregados no processo | MCP (local e remoto, com OAuth) e skills Deno em sandbox são o sistema de extensão: nada de código de terceiro no processo. |
| Geração de imagem | Fora do escopo do assistente (decisão do §10, mantida). |
| OAuth de provider (assinaturas em vez de chave) | Recusado em 18/11, mantido. |
| Dashboard web | O projeto não tem UI web; a gestão vai para a TUI (E6). |
| Replay de traço | O traço não guarda conteúdo, por decisão de privacidade ("nunca o que foi dito"); reproduzir um turno exigiria guardar mensagens e saídas de ferramentas. A frente 3 da segunda rodada ficou na exportação OpenTelemetry. |
| Bots isolados (usuários e memória por bot) | Multi-bot é só fachada (E3); isolamento total seria uma instância por cliente. |

## 9. Pendências fora do código

- Revogar a chave da OpenRouter que foi colada numa conversa (criar outra) e
  conferir no painel o uso desde então.
- Ativar o Backtrail: `donkey ctl secret set PERPLEXITY_API_KEY` e reiniciar.
  (O mantenedor confirmou em 14/12/2026: a Perplexity não treina com os dados
  enviados pela API — o termo de não-treinamento está confirmado; falta só a chave.)
- Testar o streaming do Bedrock com credenciais reais da AWS.
- BSUID (WA-009): confirmado na doc da Meta em 14/12/2026 — pode ser
  destinatário via campo `recipient` (sem `to`), exceto templates de
  autenticação (erro 131062). Fica o follow-up de código: responder com
  `recipient` quando o remetente vier só como BSUID (ver `docs/topics/channels.md`).

## 10. Como cada frente é executada

As regras de sempre: TDD com vermelho visível; suíte completa, build e
checagem de fronteiras verdes antes do primeiro push de cada PR; nas
correções da revisão, só os testes dos arquivos tocados e o build (o CI roda
a suíte inteira a cada push); um PR por história, merge só com CI verde e
revisão respondida, nenhuma linha de atribuição. Todo comando em segundo
plano tem limite de tempo (`timeout`), e um hook do Claude Code avisa, ao
fim de cada resposta, quais ainda rodam. O que não chega ao
daemon não conta.
