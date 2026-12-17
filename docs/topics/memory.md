# Memory System
Current storage model for the SQLite-first runtime.

## Overview

Donkey now runs SQLite-first by default.

The memory system has one store per mode:

```text
With MAGMA (default): the graph is the source of truth.
                      The Markdown files in the paddock are an export of it.
Without MAGMA (F1):   the Markdown files in the paddock are the store.
```

- MAGMA holds identity, preferences, memories, episodes and commitments.
- The Markdown files stay inspectable by humans and easy to back up, but with
  MAGMA they are written, not read: editing them does not change what the
  agent knows.

## Default Storage Layout

```text
~/.donkey/
├── paddocks/<user_id>/
│   ├── USER.md
│   ├── MEMORY.md
│   ├── PREFERENCES.md
│   └── NOTES.md
└── state/
    └── magma.sqlite
```

The normal default database path is:

```text
~/.donkey/state/magma.sqlite
```

You can override it with:

```bash
export DONKEY_MAGMA_SQLITE_PATH=/path/to/magma.sqlite
```

## Workspace Memory

Each user still gets a paddock with Markdown documents:

```text
~/.donkey/paddocks/<user_id>/
├── USER.md
├── MEMORY.md
├── PREFERENCES.md
├── NOTES.md
├── attachments/     # inbound channel files
└── sessions/        # JSONL transcripts
```

These documents are useful because they are:

- inspectable by humans
- easy to back up
- convenient for debugging a single user/session

## Structured Memory

The runtime also writes structured state into MAGMA.

In the current default build:

- MAGMA uses SQLite
- SQLite base and `sqlite-vec` are embedded in the binary
- PostgreSQL is optional, not the default

This means the normal install no longer requires:

- external PostgreSQL
- separate `libsqlite3`
- separate `sqlite-vec`

## Source of Truth

With MAGMA every operation has one path:

- writes go to the graph; `USER.md` and `PREFERENCES.md` are then rewritten
  and `MEMORY.md` gets the new entry appended, as an export;
- reads come from the graph, including profile, agent identity, user listing
  and revocation.

The Markdown files are read in two cases only:

1. the graph holds nothing of the user yet: a paddock that predates the graph
   is imported once, and its memories are tagged `markdown`;
2. the graph cannot be read: the last export is returned instead of nothing.

To bring edited files into the graph on purpose, use
`donkey ctl memory import <uuid>`. It replaces what the graph holds for that
user with the content of the files. `donkey ctl memory export <uuid> [dir]`
writes the graph view as Markdown.

If the graph does not take a memory, nothing is exported and the error is
returned to the caller: auto-capture logs it and `memory_ingest` reports it.

## PostgreSQL-backed MAGMA

PostgreSQL still exists as an optional runtime for larger installs.

Enable it only when you explicitly want the Postgres-backed MAGMA path:

```bash
export DONKEY_PG_DSN='host=127.0.0.1 user=postgres password=donkey_pass dbname=donkey port=5432'
```

If `DONKEY_PG_DSN` is unset, Donkey remains on the SQLite-first path.

## Memory Port Shape

At the storage boundary, the runtime exposes one memory abstraction that
loads and saves the user profile, the memories and the preferences. Whether
they live in the graph or in the Markdown files is decided inside the adapter.

## Common Operations

Typical runtime operations include:

- loading a user's merged context
- saving onboarding identity
- updating provider/model preferences
- appending durable memories
- retrieving structured state for orchestration and heartbeat

## Automatic Memory Capture

Donkey can automatically save useful conversation turns into structured memory.

Recent hardening in the runtime makes this safer:

- operational failure text is no longer auto-captured as memory
- turns are capped at 4,000 bytes per side; truncated turns carry a `**Transcript:** sessions/<id>.jsonl` pointer back to the unclipped session log
- a turn fired by a schedule or a heartbeat is not captured: its "user" side
  is a stored prompt, the same at every firing (the turn stays in the session
  transcript)
- short user messages are captured too, because a short message is often a
  correction; only greetings, bare acknowledgements and slash commands are
  skipped (policy in `domain/memory/capture_pure.nim`)

## Self-Improvement Review

Automatic capture above stores the turn as it happened. A second, slower pass
curates: after a finished user turn the agent reviews the recent conversation
and keeps only what is durable.

It runs in the background, one review per user at a time, and gets no tools: it
answers with a small JSON plan and the runtime writes the accepted items. The
rules are in `core/review/review.nim`:

- a fact must be grounded in the conversation, not inferred from tone;
- a one-off request never becomes a standing preference;
- no negative claim about a tool, and no narrative of a session that ended
  without a working method — if the fix is known, keep the fix;
- the user profile (`USER.md`) is onboarding-owned, so a plan that targets it
  is rejected with a warning.

Cadence is two independent counters (`core/review/cadence.nim`): memory every
N user turns, skills every N tool iterations. `0` disables that half.

```bash
DONKEY_REVIEW_ENABLED=true        # false skips the automatic pass
DONKEY_REVIEW_MEMORY_INTERVAL=10  # user turns per memory review
DONKEY_REVIEW_SKILL_INTERVAL=10   # tool iterations per skill review
```

A reviewed fact is written through the memory port with the `review` origin.

### Lessons for installed skills

Installed skills are bundles: their `SKILL.md` is replaced on update. A lesson
therefore goes to a `LEARNED.md` next to it (append-only, one bullet per
lesson), and the installed-skill block in the system prompt loads those notes
under the skill they belong to. A review may only teach slugs that are already
installed; an unknown slug is dropped with a warning.

## What Is Stored, and What Is Not

A memory is stored as it was said. The only structure kept between memories
is their order: each new memory gets a `TEMPORAL` edge from the one inserted
immediately before it, including bursts written within the same second.

Three things earlier versions did are gone:

- **Lessons.** No rule is distilled from an episode or from a commitment
  outcome. In our own experiments, lessons distilled from episodes lost to the
  raw episodes, including where a learnable rule existed.
- **Entity graph.** No entity nodes or `MENTIONS`/`ABOUT` edges. They were
  extracted with English sentence patterns.
- **Causal graph.** No `CAUSAL` edges. They were inferred from English
  markers.

Nodes of those kinds written by earlier versions stay in the database and are
no longer read.

## Recall

Each turn, the memories for the user's message are ranked by two lists fused
by reciprocal rank, at equal weight:

- **meaning**: nearest embeddings;
- **literal terms**: the words of the message, the same matching used by
  `session_search`. Names, error messages and file names are found here.

The literal terms are the words of the message that can tell one memory from
another: function words (articles, prepositions, pronouns, auxiliaries, in
Portuguese and English) and the verbs of asking about the past ("lembra",
"falei", "told") are not terms. A term matches the words that start with it;
under four letters, whole words only. The score is BM25 over the stored
memories, so a word found in few of them outweighs one found in most and a
long turn does not win by repeating a word. A message made only of function
words has no literal list.

A memory is recalled only for a reason: it is similar to the message (a
positive cosine, or at least `DONKEY_MEMORY_MIN_SIMILARITY` when set) or it
holds a literal term. A message that matches nothing recalls nothing. Recency
orders the memories found that way; it brings in memories of its own only on
a question about a period.

A greeting or a bare acknowledgement ("oi", "valeu", the same list automatic
capture skips) does not search. When the search finds nothing, the turn goes
without recalled memory: the dump of the newest memories is only for an
install with no search at all. The turn log says which case it was and how
big the block was:

```text
recall=hit scores=0.42..1.0 cos=0.48..0.71 kept=5 min=0.0 bytes=4812
recall=empty
recall=trivial
```

`scores` is relative to the best hit (always 1.0 at the top); `cos` is the
raw cosine of the hits that came from the embedding, the range a
`DONKEY_MEMORY_MIN_SIMILARITY` should be chosen from.

A message about a recent period (`yesterday`, `last`, `ago`, `recently`;
`ontem`, `último`, `atrás`, `passado`, ...) also ranks by recency and pulls in
the memories next to its hits. A message about order or a date (`first`,
`before`, `when`; `quando`, `antes`, `primeira`) does not: "which came first?"
needs both events found by what they are, not the newest memories. The words are matched whole, in English and Portuguese. Age
does not lower relevance: a memory from months ago that answers the message
ranks above last week's small talk, as in MAGMA, where time filters and
orders "when" questions but never penalizes old memories. Without an
embedding provider the literal terms still rank. The question's embedding is an HTTP call
of about two seconds; the daemon makes it on a worker thread
(`app/blocking_executor`), so recall never stalls other sessions while it
waits.

## What the Turn Receives

The memory agent hands each turn one labelled block
(`domain/memory/turn_memory_pure.nim`), placed with the person's message:

```text
### Who is who
The person writing to you is Void (name: Manel). In the memories below,
**User** is this person and **Response** is you, the assistant. A name the
person uses to address you is your name, never theirs.

### Profile of the person
…USER.md…

### Recalled memories
…
```

A stored turn reads `**User:** … **Response:** …` and names nobody, and the
person often addresses the agent by its name; without the first section a
model shown such a turn can take that name for the person's. The preferences
are not in the block: the agent's name and manner are in the system prompt.

## Memory Origin

Each memory node records where it came from, in its `meta`:

| `source` | Written by |
|---|---|
| `turn` | automatic capture of one user/assistant exchange, with `session_id` |
| `ingest` | a chunk appended by `memory_ingest` |
| `consolidation` | facts extracted at `/compact`, `/reset` or `/new` |
| `markdown` | a paragraph imported from `MEMORY.md` |
| `review` | a fact kept by the post-turn self-improvement review |

Nodes written before origins existed have empty `meta` and read as unknown.

## Dialogue Recall

When a search hit is a `turn`, it is delivered together with the previous and
the next turn of the same session, oldest first, inside explicit borders:

```text
<conversation-excerpt session="…" from="2026-11-16 18:44 UTC" entries="3">
[context]
- **User:** …
  **Response:** …
[match]
- **User:** …
  **Response:** …
[context]
- **User:** …
  **Response:** …
</conversation-excerpt>
```

- Only the three best-ranked dialogue hits are expanded.
- Neighbours are found on the `TEMPORAL` chain; nodes of another origin or
  session are skipped.
- A context entry longer than 600 characters is clipped and ends in
  `[…truncated]`.
- A matched entry longer than 1,200 characters keeps its beginning and a
  window around the first literal term of the message; each cut is marked
  (`[…]`, `[…truncated]`). The whole turn stays in the session transcript.
- The whole recalled block has a budget (6 KB by default,
  `DONKEY_RECALL_BUDGET_BYTES`): hits are rendered best first until the next
  one would not fit. The best hit is always rendered.
- Excerpts that share an entry are merged, and no entry appears twice.
- Hits of any other origin, and legacy nodes, are delivered alone.

The policy and the rendering live in `domain/memory/recall_pure.nim`. Set `DONKEY_MEMORY_SCORE_CUTOFF_RATIO` (e.g. `0.35`, default `0` = off) to drop weak tail hits whose score falls below that fraction of the top hit.

## Session Transcripts

`sessions/<id>.jsonl` is append-only: one message per line, each with the
time it was first stored (`ts`, milliseconds), its number in the session
(`seq`) and the highest number in the file up to that line (`hi`). The live history is trimmed, compacted and rewound, but the
transcript keeps every message that was said: a message is appended when its
number is not in the file yet. Compaction summaries have no number and are
never written. `session_search` reads the most recent 512 KiB of each
transcript, newest lines first.

A runtime rebuilt after a restart resumes the newest transcript and keeps its
session id: the same file receives the new messages, and the stored ones keep
their times.

## Ingesting Documents and Attachments

When a channel sends a file, Donkey stores it under
`{paddock}/attachments/` and adds a relative-path marker to the user turn.
The agent can then read it with `fs_read`/`text_read`; images use
`inspect_image`. Channel file IDs are never sent to providers as image URLs.

For long documents, use the `memory_ingest` tool instead of copying the whole
file into a model response:

- `path` reads a workspace text file (max 2 MB) and appends it in bounded,
  UTF-8-safe chunks.
- `text` ingests an inline note.
- `chunk_chars`/`max_chunks` cap the work.

`memory_ingest` appends to memory; it does not overwrite `USER.md`. To change
the profile, use the normal identity/onboarding flow.

## Best Practices

### 1. Treat SQLite as the default

For a normal install, prefer the embedded SQLite path. Reach for PostgreSQL only
when you have a concrete scale or operational reason.

### 2. Debug against the graph

If something looks wrong, check the active MAGMA backend reported by
`donkey doctor` or `donkey about`, and export the graph view with
`donkey ctl memory export <uuid>`. The paddock files in
`~/.donkey/paddocks/<user_id>/` show the last export, not the live state.

### 3. Keep paddock ownership clean

Donkey now treats ownership drift in paddocks as a security issue. In
production, startup aborts if paddock files are owned by the wrong user.

## Related

- [Configuration Reference](../reference/configuration.md)
- [Memory Port API](../reference/memory_port.md)
- [Hooks System](hooks.md)
