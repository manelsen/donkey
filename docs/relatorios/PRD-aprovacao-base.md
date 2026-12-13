# PRD Aprovação acessível — E20.0: linha de base

> Conferido em 13/12/2026 no `master` pós-#305 (com a PRD Mídia já
> mergeada), por leitura de `app/approval_runtime.nim`,
> `core/security/approval.nim`, `adapters/state/approval_store.nim` e dos
> runtimes que chamam `tryHandleApprovalInput`. A seção 2 do PRD foi
> re-conferida item a item; a dúvida do grupo está respondida na §3.

## 1. Como funciona hoje

- **O pedido** (`requestAndWait`): cria o pedido no store
  (`state/approvals.json`, atômico, com lock), põe no outbox
  `"⚠️ *Aprovação necessária*\n\n*Ferramenta:* \`...\`\n*ID:* \`...\`\n\n<resumo>\n\nUse \`/approve <id>\` ou \`/deny <id>\`.\nExpira em Ns."`
  com botões ✅/❌, e **o turno espera** (`awaitDecision`, polling de 500 ms)
  até `DONKEY_APPROVAL_TIMEOUT_SEC` (padrão **300 s**); sem resposta, nega
  e marca expirado. Pedido sem serviço configurado: nega sempre-quando
  (`always`), aprova o resto (a lista de ferramentas é o gate).
- **Reconhecido hoje** (`tryHandleApprovalInput`, chamado pelos runtimes de
  Telegram, Discord, Slack, Feishu, QQ, WeChat, WeCom, WhatsApp e pelo
  gateway HTTP): `/approve <id>`, `/deny <id>`, `/poll`, callback
  `approval:<id>:allow|deny` e o botão "sempre" (`approval:<id>:always`).
  **"Sim" solto não decide nada** — vai ao modelo.
- **Permanentes** (`StandingApprovalPort`, E5.2): só a amostragem de MCP
  pede via `requestStandingApproval` (botão "Sempre" grava `grant(userId, key)`
  sem prazo; revoga por `donkey ctl approval standing revoke`). Não há
  comando no chat; `bash`/`fs_write` **não** têm caminho de permissão hoje —
  cada uso volta a perguntar pela lista de ferramentas.
- **Vários pendentes**: `/poll` lista id+ferramenta+resumo, sem numeração;
  responder exige copiar o id.
- **Voz**: desde o E18.1 a transcrição entra no texto do turno — mas uma
  transcrição "sim" hoje vai ao modelo como qualquer texto, não decide
  nada (é o E20.3).

## 2. A dúvida do grupo — quem pode decidir

**Só a dona do pedido, em qualquer canal.** O store decide
(`approval_store.decideLocked`): sem `admin`, `request.userId != userId`
recusa com `"approval belongs to another user"` — e o `userId` que os
runtimes passam é o do **remetente resolvido daquela mensagem**. Um colega
no mesmo grupo que responda `/approve <id>` recebe o erro, não decide.

O que o grupo **vê**: o texto do pedido vai ao outbox endereçado ao
`(userId do dono, channel)`; num turno nascido num grupo, a entrega segue
o roteamento normal da conversa — ou seja, o pedido **aparece no grupo**
(qualquer um lê o resumo e tenta; só o dono consegue). Não há hoje nenhum
desvio para o privado (é o E20.5), nem confirmação de identidade além do
`userId` resolvido (canais com gate de DM, como o LINE, nem chegam aqui
sem serem a pessoa).

## 3. Onde o hoje fica contra as decisões A1–A9

| Lacuna | Decisão | Etapa |
|---|---|---|
| "Sim"/"não" solto vai ao modelo | A1 | E20.1/E20.2 |
| Vários pendentes sem numeração; "sim" sozinho não lista | A2 | E20.1/E20.2 |
| Transcrição "sim" não decide | A3 | E20.3 (dependia do E18.1, feito) |
| Pedido abre com ⚠️ + ferramenta/resumo cru, sem frase do código de ≤140 chars nem instrução de resposta | A4 | E20.4 |
| Turno bloqueado até 300 s e nega; sem lembrete, sem esperar a pessoa | A5(b) | E20.6 |
| Pedido de grupo aparece no grupo (só o dono decide, mas o resumo é público) | A6 | E20.5 |
| "Sempre" sem prazo escolhido; sem `bash`/`fs_write` | A7 | E21.1/E21.2 |
| GitHub/A2A sem chave de permissão; `ask` sem regra que impeça virar permissão | A8 | E21.2 |
| Sem `/permissoes` no chat; revogar só pelo `ctl` | A9 | E21.3 |
