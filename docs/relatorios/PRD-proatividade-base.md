# PRD Proatividade — E22.0: linha de base

> Conferido em 13/12/2026 no `master` pós-#345, por leitura de
> `app/heartbeat.nim`, do quadro de tarefas (E4), de agendamentos/
> lembretes e do estado desta instalação de desenvolvimento.

## O que já existe (conferido)

- **Agendamentos e lembretes**: cron, intervalo e disparo único mandam
  mensagem na hora marcada, quando a pessoa pediu. É o proativo combinado
  — o E22 não mexe nele.
- **Heartbeat por pessoa**: a cada volta do laço, `deliverHeartbeats`
  varre os paddocks, lê o `HEARTBEAT.md`, pega até 3 tarefas desmarcadas e
  despacha como turno ("Heartbeat automático…"), com cooldown de 30 min
  por pessoa gravado em `memory/heartbeat-state.json` (salvo **antes** de
  despachar: falha de gravação = nada despachado, nunca duplicado). O
  heartbeat **não escolhe assunto nem decide se vale falar** — executa a
  lista que a pessoa escreveu.
- **Quadro de tarefas** (`manage_tasks`): tarefas com prazo; tarefa de
  agente com prazo vira turno dele no dia (E4 pronto).
- **Aprovações pendentes** têm store persistido com relógio (a PRD
  Aprovação acabou de pousar — o gatilho E23.2 lê daí).

## Medições desta instalação

| Grandeza | Medido |
|---|---|
| Pessoas (paddocks) | 1 |
| Fuso declarado no `USER.md` | nenhum campo de fuso preenchido — o default do E22.1 precisa existir (UTC da instância, configurável) |
| Canais com token configurado aqui | nenhum (dev box; a VPS de produção é quem tem canais) |
| Janela de trabalho típica | a decidir por pessoa (P4: padrão 9h–18h úteis) |

Numa instância típica de equipe pequena (1–5 pessoas, 2–4 canais), o
relógio do E22.2 precisa varrer **poucas pessoas por volta** — o custo de
avaliar a janela é proporcional a isso, não ao tráfego.

## Onde o hoje fica contra P1–P8

| Lacuna | Decisão | Etapa |
|---|---|---|
| Nada decide "vale falar agora?" — o heartbeat executa a lista | P1/P5 | E22.1 (janela) + E24.2 (decisor) |
| Sem opt-in por instância/pessoa, sem teto de fluídas | P2/P3 | E22.1–E22.3 |
| Sem horário de trabalho por pessoa/fuso | P4 | E22.1 |
| Sem noção de "última sem resposta" para fluidas | P3 | E22.1/E22.2 (estado por pessoa) |
| Fixos só por agendamento manual; prazo de quadro não acorda ninguém | P1 | E23.1 |
| Aprovação parada não acorda ninguém (o lembrete é do pedido, não proativo) | P1/A5 | E23.2 |
| Tarefa de agente terminada só é vista na conversa seguinte | P1 | E23.3 |
| Sem "me avisa se…" persistido nem decisor | P1/P5 | E24.1/E24.2 |
| Sem teto de custo diário de proativas | P8 | E22.1 (campo) + E24.3 (gasto) |
| WhatsApp Cloud: nenhuma regra de janela de 24h no envio iniciador | P7 | E22.1 (P-I5) |
