## Vector literal helpers: the textual "[0.1,0.2,0.3]" form used to store
## embeddings as text (legacy SQLite column, pgvector literals).

import std/[strutils]

func buildVectorLiteral*(vec: seq[float32]): string =
  ## Builds a pgvector literal string like "[0.1,0.2,0.3]" from a float32 seq.
  if vec.len == 0:
    return ""
  var allZero = true
  for v in vec:
    if v != 0.0:
      allZero = false
      break
  if allZero:
    return ""
  var buf = "["
  for i, v in vec:
    if i > 0:
      buf.add(',')
    buf.add($v)
  buf.add(']')
  buf

func parseVectorLiteral*(literal: string): seq[float32] =
  ## Parses a pgvector literal string like "[0.1,0.2,0.3]" into a float32 seq.
  let content = literal.strip(chars = {'[', ']'})
  if content.len == 0:
    return @[]
  for part in content.split(','):
    let trimmed = part.strip
    if trimmed.len > 0:
      result.add(trimmed.parseFloat.float32)
