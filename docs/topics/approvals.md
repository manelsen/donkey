# Approvals — answering by button, text or voice

An approval only protects if the person can answer it. Every request the
Donkey makes — a risky tool, a GitHub write, a delegation, an MCP sampling
call — follows the same rules, guaranteed by code, not by the model.

## How to answer

- **Buttons**, where the channel has them (✅ approve / ❌ deny, plus ♾️
  always where standing applies).
- **Text**: with one request pending for you, a message that is *only* a
  yes (`sim`, `s`, `pode`, `aprovo`, `yes`, `y`) or *only* a no (`não`,
  `nao`, `n`, `recuso`, `cancela`, `no`) decides it and never reaches the
  model. Case and trailing punctuation are ignored.
- **With several pending**, each request is numbered and the list reply
  shows the numbers: a bare `sim` lists them; `sim 2` decides the second.
  Any other words (`sim, mas antes me diz…`) do not decide — the message
  goes to the agent and the request stays pending.
- **Voice**: a voice note whose transcript is just a yes/no decides the
  same way (the transcript is produced before the turn, E18.1).
- `/approve <id>` and `/deny <id>` keep working everywhere, and `/poll`
  lists what is pending.

Only the request's owner can decide it — the store refuses anyone else
(redundancy: the reply text is the refusal, never a silent approval).

## What a request looks like

The first line is written by code from the real request (tool, destination,
action), at most 140 characters, never starting with an emoji or symbol:

```text
Publicar um comentário na issue 12 de acme/site.
Responda sim ou não.

Vai comentar em acme/site#12:
<full text>
Ferramenta: `github comment` · ID: `abcdefgh`
Use /approve abcdefgh ou /deny abcdefgh.
Expira em 24h.
```

With several pending, the first line carries its number
(`(pedido 2 de 3)`) and the answer line asks for it (`sim 2`).

## Waiting without blocking

The turn waits only a short while (`DONKEY_APPROVAL_TIMEOUT_SEC`, default
300 s). If nobody answers in that window, the turn continues saying it is
still waiting — the request itself stays pending for **24 hours**, with a
single reminder after 3 hours. Answering late approves for real: the agent
receives a new message (`[Aprovação #N] aprovada: …`) and **re-runs the step
from scratch**, with today's checks, never reusing the old result. Pending
requests are on disk, so this survives a restart.

## Groups go private

A request born in a group goes to the person's private chat when the
channel can do that (Telegram, today); the group only sees
"Pedi sua confirmação no privado." On channels without a private path the
request stays in the turn's chat. Either way, only the owner decides.

## Standing permissions, with a deadline you chose

Answering `sim sempre`, or pressing ♾️ Sempre, makes the approval stand for
that case (that tool for you, that MCP server's sampling, that A2A agent).
Answering `sim 1 hora` / `sim 24 horas` makes it stand until then — after
the deadline the Donkey asks again. A bare `sim` never creates a permission.

Which cases admit one (A8):

- an MCP server's sampling (as before);
- a high-risk tool for the person (`bash`, `fs_write`, …);
- delegation to an A2A agent (key `a2a:<agent>`);
- a GitHub repository + action — **except** that a repository in `ask`
  policy never turns into a permission: it keeps asking every time, by
  design (A-I5). The same guard covers the always button.

Manage them with `/permissoes` (lists yours, with deadlines) and
`/permissoes revogar <chave>`. The agent can revoke at your asking (the
`revoke_permission` tool exists only to revoke); **no tool granted by the
model exists** — granting is only ever your answer to a request. The
operator can also revoke from the CLI:
`donkey ctl approval standing revoke <user> <key>`.
