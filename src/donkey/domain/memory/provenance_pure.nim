## provenance_pure — where a stored memory came from.
##
## Every memory node used to be written with empty meta, so a captured
## dialogue turn, an ingested document chunk and a consolidated fact were
## indistinguishable at recall time. The origin is recorded in the node meta
## under stable keys; nodes written before this module read as `msUnknown`.
## No I/O.

import std/[json, strutils]

const
  OriginSourceKey*  = "source"
  OriginSessionKey* = "session_id"

type
  MemorySource* = enum
    msUnknown       = "unknown"        ## legacy node or backend without origin
    msTurn          = "turn"           ## one captured user/assistant exchange
    msIngest        = "ingest"         ## chunk written by `memory_ingest`
    msConsolidation = "consolidation"  ## facts extracted at /compact, /reset, /new
    msMarkdown      = "markdown"       ## paragraph imported from MEMORY.md
    msLegacy        = "legacy"         ## registro anterior ao provenance (origem vazia)
    msReview        = "review"         ## fact kept by the post-turn self-improvement review

  MemoryOrigin* = object
    source*:    MemorySource
    sessionId*: string   ## session that produced the memory; empty if none

func turnOrigin*(sessionId: string): MemoryOrigin =
  MemoryOrigin(source: msTurn, sessionId: sessionId)

func originLabel*(origin: MemoryOrigin): string =
  ## A origem numa palavra, como ela vai ao registro de texto:
  ## `turn:<sessão>`, `ingest`, `unknown`… Vazia p'ra origem desconhecida.
  if origin.source == msUnknown:
    return ""
  result = $origin.source
  if origin.sessionId.len > 0:
    result.add ":" & origin.sessionId

func parseMemorySource*(raw: string): MemorySource =
  for candidate in MemorySource:
    if candidate != msUnknown and $candidate == raw:
      return candidate
  msUnknown

func originToMeta*(origin: MemoryOrigin): JsonNode =
  ## Unknown origin writes `{}`, so untagged writes stay byte-identical to
  ## what the store held before.
  result = newJObject()
  if origin.source != msUnknown:
    result[OriginSourceKey] = %($origin.source)
  if origin.sessionId.len > 0:
    result[OriginSessionKey] = %origin.sessionId

func originFromMeta*(meta: JsonNode): MemoryOrigin =
  if meta.isNil or meta.kind != JObject:
    return
  let source = meta.getOrDefault(OriginSourceKey)
  if not source.isNil and source.kind == JString:
    result.source = parseMemorySource(source.getStr)
  let session = meta.getOrDefault(OriginSessionKey)
  if not session.isNil and session.kind == JString:
    result.sessionId = session.getStr

func sameDialogue*(a, b: MemoryOrigin): bool =
  ## True when both memories are turns of the same, identified session.
  a.source == msTurn and b.source == msTurn and
    a.sessionId.len > 0 and a.sessionId == b.sessionId

func parseOriginLabel*(label: string): MemoryOrigin =
  ## A volta de `originLabel`: `turn:<sessão>` volta a ser `MemoryOrigin`.
  ## Rótulo desconhecido ou vazio é `msUnknown` — nunca inventa procedência.
  let text = label.strip()
  if text.len == 0:
    return MemoryOrigin()
  let colon = text.find(':')
  let source = if colon >= 0: parseMemorySource(text[0 ..< colon])
               else: parseMemorySource(text)
  if source == msUnknown:
    return MemoryOrigin()
  MemoryOrigin(source: source,
               sessionId: if colon >= 0: text[colon + 1 .. ^1] else: "")
