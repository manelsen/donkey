## session_search_pure — pure lexical ranking for session/MEMORY search.
##
## No filesystem, ports or async here. The adapter reads and folds records; this
## module owns query normalization, scoring, snippets and deterministic limits.

import std/[algorithm, math, strutils, unicode]
import ./conversation_search_pure
import ./function_words_pure

type
  SessionHitKind* = enum
    shkSession = "session"
    shkMemory = "memory"

  SessionSearchRecord* = object
    sessionId*:   string
    kind*:        SessionHitKind
    role*:        string
    text*:        string
    timestampMs*: int64

  SessionHit* = object
    sessionId*:   string
    kind*:        SessionHitKind
    role*:        string
    snippet*:     string
    score*:       float32
    timestampMs*: int64

const
  SessionSearchDefaultLimit* = 10
  SessionSearchMaxLimit*     = 50
  SessionSearchMaxQueryChars* = 500
  SessionSearchSnippetChars* = 240

func foldSearchText*(text: string): string =
  ## Case and Latin accents folded, as in `session_search`: "alérgica" and
  ## "alergica" are the same word to recall too.
  foldText(text)

func queryTerms*(query: string): seq[string] =
  ## Splits on non-alphanumeric runes and deduplicates terms.
  var current = ""
  for r in foldSearchText(query).runes:
    if r.isAlpha or (r.int >= 48 and r.int <= 57):
      current.add($r)
    elif current.len > 0:
      if current notin result:
        result.add(current)
      current.setLen(0)
  if current.len > 0 and current notin result:
    result.add(current)

func makeSnippet*(text: string; query: string;
                  maxChars = SessionSearchSnippetChars): string =
  ## A bounded, UTF-8-safe excerpt around the first query term found, in the
  ## original text (accents kept), on one line.
  if text.len == 0:
    return ""
  let folded = foldSearchText(text)
  var first = ""
  for term in queryTerms(query):
    if countPrefixed(folded, term) > 0:
      first = term
      break
  clipAround(text, first, maxChars)

func roleBonus*(role: string): float32 =
  case role
  of "user": 0.6'f32
  of "assistant": 0.3'f32
  of "memory": 0.8'f32
  else: 0.1'f32

func scoreSessionRecord*(record: SessionSearchRecord; query: string;
                         nowMs: int64): float32 =
  let terms = queryTerms(query)
  if terms.len == 0 or record.text.len == 0:
    return 0.0'f32
  let folded = foldSearchText(record.text)
  var matched = 0
  var hits = 0
  for term in terms:
    ## Words that start with the term, never a substring: "mae" is not in
    ## "mamae", "deploy" is in "deployments".
    let count = countPrefixed(folded, term)
    if count > 0:
      inc matched
      hits += count
  if matched == 0:
    return 0.0'f32

  result = float32(matched) + float32(hits) * 0.15'f32
  if matched == terms.len:
    result += 1.0'f32
  let foldedQuery = foldSearchText(query).strip
  if terms.len > 1 and foldedQuery.len > 0 and foldedQuery in folded:
    result += 2.0'f32
  result += roleBonus(record.role)
  if record.timestampMs > 0 and nowMs > record.timestampMs:
    let ageDays = float64(nowMs - record.timestampMs) / 86_400_000.0
    result += float32(0.5 * exp(-ageDays / 30.0))

func matchesAllTerms*(record: SessionSearchRecord; query: string): bool =
  let terms = queryTerms(query)
  if terms.len == 0 or record.text.len == 0:
    return false
  let folded = foldSearchText(record.text)
  for term in terms:
    if countPrefixed(folded, term) == 0:
      return false
  true

func clampSessionSearchLimit*(limit: int): int =
  if limit <= 0: SessionSearchDefaultLimit
  elif limit > SessionSearchMaxLimit: SessionSearchMaxLimit
  else: limit

func rankSessionRecords*(records: seq[SessionSearchRecord]; query: string;
                         nowMs: int64;
                         limit = SessionSearchDefaultLimit): seq[SessionHit] =
  let terms = queryTerms(query)
  if terms.len == 0:
    return
  let capped = clampSessionSearchLimit(limit)
  var complete: seq[SessionHit]
  var partial: seq[SessionHit]
  for record in records:
    let score = scoreSessionRecord(record, query, nowMs)
    if score <= 0:
      continue
    let hit = SessionHit(
      sessionId: record.sessionId,
      kind: record.kind,
      role: record.role,
      snippet: makeSnippet(record.text, query),
      score: score,
      timestampMs: record.timestampMs,
    )
    if matchesAllTerms(record, query):
      complete.add(hit)
    else:
      partial.add(hit)
  result = if complete.len > 0: complete else: partial
  result.sort(proc(a, b: SessionHit): int =
    if a.score != b.score:
      cmp(b.score, a.score)
    elif a.timestampMs != b.timestampMs:
      cmp(b.timestampMs, a.timestampMs)
    else:
      cmp(a.sessionId, b.sessionId))
  if result.len > capped:
    result.setLen(capped)

const
  LexicalK1 = 1.2
  LexicalB = 0.75
    ## BM25 constants, the same as `conversation_search_pure`: `K1` bounds how
    ## much a repeated term adds, `B` how much a long text is discounted.
  LexicalScoreFloorRatio* = 0.5
    ## A text enters the list with at least this share of the best score.
    ## Reciprocal rank fusion is nearly flat (rank 20 is worth three quarters
    ## of rank 0), so a text that only shares a common word would weigh almost
    ## as much as the real match.

  LexicalPrefixMinRunes* = 4
    ## A term this long matches the words that start with it ("deploy" finds
    ## "deployments", "gato" finds "gatos"). A shorter one matches whole
    ## words only: three letters are the start of too many unrelated words
    ## ("tai" found "Tailscale").

func countWholeWords(folded, term: string): int =
  ## Words of `folded` equal to `term`.
  func isWordByte(c: char): bool = c.isAlphaNumeric or ord(c) >= 0x80
  var at = folded.find(term)
  while at >= 0:
    let stop = at + term.len
    if (at == 0 or not isWordByte(folded[at - 1])) and
       (stop >= folded.len or not isWordByte(folded[stop])):
      inc result
    at = folded.find(term, stop)

func countTerm(folded, term: string): int =
  if term.runeLen >= LexicalPrefixMinRunes: countPrefixed(folded, term)
  else: countWholeWords(folded, term)

func literalTerms*(query: string): seq[string] =
  ## The words of the query that can tell one memory from another: function
  ## words are dropped, and words of one or two letters are dropped when
  ## longer ones exist. Empty when the query names no subject.
  var short: seq[string]
  for term in queryTerms(query):
    if isFunctionWord(term):
      continue
    if term.runeLen >= 3:
      result.add(term)
    else:
      short.add(term)
  if result.len == 0:
    result = short

func rankTextsLexically*(texts: openArray[string]; query: string;
                         limit: int): seq[int] =
  ## Indexes of the texts that match the query, best first.
  ##
  ## Terms are the query's `literalTerms`, matched as word prefixes (whole
  ## words under `LexicalPrefixMinRunes` letters). Texts
  ## that hold every term rank first; only when none does do partial matches
  ## count. Within either group the score is BM25 over the given texts: a
  ## term found in few of them weighs more than one found in most, and a long
  ## text does not win by repeating a term. Texts scoring under
  ## `LexicalScoreFloorRatio` of the best are left out. Role and recency play
  ## no part here; ties keep the input order.
  let terms = literalTerms(query)
  if limit <= 0 or terms.len == 0 or texts.len == 0:
    return
  var tf = newSeq[seq[int]](texts.len)
  var df = newSeq[int](terms.len)
  var totalLen = 0
  for index, text in texts:
    totalLen += text.len
    if text.len == 0:
      continue
    let folded = foldSearchText(text)
    tf[index] = newSeq[int](terms.len)
    for t, term in terms:
      let count = countTerm(folded, term)
      tf[index][t] = count
      if count > 0:
        inc df[t]
  let n = float(texts.len)
  let avgLen = max(float(totalLen) / n, 1.0)
  var complete: seq[tuple[score: float, index: int]]
  var partial: seq[tuple[score: float, index: int]]
  for index, counts in tf:
    if counts.len == 0:
      continue
    var score = 0.0
    var matched = 0
    for t in 0 ..< terms.len:
      if counts[t] == 0:
        continue
      inc matched
      let idf = ln(1.0 + (n - float(df[t]) + 0.5) / (float(df[t]) + 0.5))
      let count = float(counts[t])
      score += idf * count * (LexicalK1 + 1) /
        (count + LexicalK1 * (1 - LexicalB + LexicalB * float(texts[index].len) / avgLen))
    if matched == 0:
      continue
    if matched == terms.len:
      complete.add((score, index))
    else:
      partial.add((score, index))
  var ranked = if complete.len > 0: complete else: partial
  ranked.sort(proc(a, b: tuple[score: float, index: int]): int =
    if a.score != b.score: cmp(b.score, a.score)
    else: cmp(a.index, b.index))
  if ranked.len == 0:
    return
  let floor = ranked[0].score * LexicalScoreFloorRatio
  for entry in ranked:
    if result.len >= limit or entry.score < floor:
      break
    result.add(entry.index)
