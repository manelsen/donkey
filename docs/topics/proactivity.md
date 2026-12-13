# Proactivity

The Donkey may message a person unprompted — a deadline coming up, a
forgotten approval, a finished agent task, or something she asked to be
watched. The code owns the window and the caps; the model only decides
inside them (PRD Proatividade, E22–E24).

## The clock and the window (E22)

Proactivity is **off by instance** (`[proactive] enabled = true` in
`donkey.toml`) and **off by person** until she turns it on (`/proativo sim`
or “me manda mensagem sozinho”). A per-person clock runs on the heartbeat
(hourly): it resolves the person's timezone (numeric offset or IANA name
from `USER.md`, else `[proactive] utc_offset_minutes`), rolls the day in
her timezone, and evaluates the window (`domain/proactive_pure`):

- work hours (default 09:00–18:00, her `proactive_hours`), weekdays only;
- one **fixed** lane (deadlines/reminders, forgotten approvals, finished
  agent tasks) and one **fluid** lane (watched topics), each with its own
  gate;
- fluid caps: per-day cap (default 3, her `/proativo mais|menos`), one
  unanswered fluid blocks the next, a daily USD cost cap;
- on WhatsApp Cloud API nothing proactive sends outside the 24h customer
  window.

Commands:

| Command | What it does |
|---------|--------------|
| `/proativo` | shows her current settings |
| `/proativo sim` / `não` | turns proactivity on/off for her |
| `/proativo mais` / `menos` | raises/lowers the daily fluid cap (1–4) |
| `/proativo horario 8-17` | work window |
| `/proativo assuntos livres` / `assuntos não` | frees (or keeps) sensitive topics |

“Para de me mandar mensagem sozinho” in chat does the same as
`/proativo não` (via the `manage_proactive` tool).

## Fixed triggers (E23)

Inside the fixed window, each of these is announced **once**:

- a task-board deadline or a scheduled reminder due today/tomorrow —
  “Amanhã vence: … Quer que eu te lembre de manhã?”;
- an approval pending for over 3h with no reminder yet — the same first
  line as the approval reminder, and marking it suppresses that reminder,
  so she gets exactly one notice;
- an agent-assigned task (`@name`) finished in the last 24h — “A tarefa
  … terminou. O resultado está no quadro de tarefas.”

Keys of announced triggers persist in the person's
`memory/proactive-state.json`, so restarts never re-announce.

## Fluid: “me avisa se…” (E24)

“Me avisa se o fornecedor responder” registers a **watch item**
(`watch_for` tool, or `/avisa <texto>`; `/avisa` lists, `/avisa remover N`
removes). Inside the fluid window the **decider** — a cheap auxiliary
model (`DONKEY_PROACTIVE_MODEL=provider/model`; empty means the person's
own route) with a fixed prompt and the person's context — evaluates one
item per tick:

- if it decides to warn, the short message is sent and the item is
  consumed; if not, the item stays for the next tick;
- every evaluation's estimated cost (tokens ×
  `DONKEY_PROACTIVE_COST_PER_1M_USD`, default US$ 2/1M) accumulates in
  the person's daily spend; the daily cap
  (`DONKEY_PROACTIVE_COST_CAP_USD`, default US$ 0.05) closes the fluid
  window **before** any model call, so the configured cap is never
  exceeded by a new decision;
- a fluid left unanswered for 24h counts as ignored; when she replies,
  the turn marks it answered;
- **the cap learns**: three answered fluids in a row raise the daily cap
  one step (max 4); three ignored lower it one step (min 1). The streaks
  persist across days.

The decider's “research” is the auxiliary model's knowledge plus the
person's context; work with tools (web, files) remains the normal
session, which the fluid message can invite her into.

## Metrics and insights (E22.4)

Per person, in `proactive-state.json` and surfaced in `/insights`:
fixed/fluid sent, answered, ignored. In Prometheus:
`donkey_proactive_window_open_total`,
`donkey_proactive_sent_total{kind}`,
`donkey_proactive_answered_total{kind}`,
`donkey_proactive_ignored_total{kind}` (`kind` = `fixed`|`fluid`).

## Configuration

| Key | Effect |
|-----|--------|
| `[proactive] enabled` | instance switch (default off) |
| `[proactive] utc_offset_minutes` | default timezone offset when `USER.md` has none |
| `DONKEY_PROACTIVE_MODEL` | `provider/model` for the fluid decider (empty = person's route) |
| `DONKEY_PROACTIVE_COST_CAP_USD` | daily fluid spend cap per person (default 0.05) |
| `DONKEY_PROACTIVE_COST_PER_1M_USD` | decider cost estimate rate (default 2.0) |

Per-person preferences live in `PREFERENCES.md` (`proactive`,
`proactive_hours`, `proactive_cap`, `proactive_sensitive`) — set them
with `/proativo`.
