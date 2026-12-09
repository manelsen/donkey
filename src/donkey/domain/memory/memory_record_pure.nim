## O registro de memória em texto (RFC 0003, Etapa 1).
##
## Um registro por memória, append-only, com sequência monotônica, hash
## encadeado e origem. O domínio decide a **forma** — a forma canônica que é
## assinada e a linha que vai ao arquivo. Quem escreve, lê e verifica é a
## camada de aplicação (o texto é a fonte; o grafo passa a ser índice).

import std/[json, strutils]
import ../../core/pipeops

const MemoryRecordVersion* = 1

type
  MemoryRecord* = object
    seq*:     int64   ## monotônica por store; a próxima é `prev.seq + 1`
    tsMs*:    int64   ## quando a memória foi escrita
    origin*:  string  ## `turn:<sessão>`, `ingest:<arquivo>`, … (provenance)
    prevSha*: string  ## hash do registro anterior; "" no primeiro
    sha*:     string  ## hash deste registro, sobre a forma canônica
    text*:    string

func recordHashInput*(seq: int64; tsMs: int64; origin, prevSha, text: string): string =
  ## Forma canônica do que é assinado. Cada campo é prefixado pelo tamanho,
  ## então concatenar valores diferentes nunca gera a mesma entrada
  ## (`origin="ab", text="c"` ≠ `origin="a", text="bc"`).
  result = "v" & $MemoryRecordVersion & "\n"
  for part in [$seq, $tsMs, origin, prevSha, text]:
    result.add $part.len & ":" & part & "\n"

func encodeMemoryRecord*(r: MemoryRecord): string =
  ## Uma linha JSON, append-only como os outros `.jsonl` do projeto.
  $(%*{
    "v": MemoryRecordVersion,
    "seq": r.seq,
    "ts": r.tsMs,
    "origin": r.origin,
    "prev": r.prevSha,
    "sha": r.sha,
    "text": r.text,
  })

proc decodeMemoryRecord*(line: string): Result[MemoryRecord, string] =
  ## Recusa versão desconhecida e linha que não seja um registro: um store
  ## que aceita qualquer coisa não serve de fonte.
  let raw = line.strip()
  if raw.len == 0:
    return err("registro vazio")
  var j: JsonNode
  try:
    j = parseJson(raw)
  except CatchableError as e:
    return err("registro ilegível: " & e.msg)
  if j.kind != JObject:
    return err("registro não é um objeto")
  let version = j.getOrDefault("v").getInt(MemoryRecordVersion)
  if version != MemoryRecordVersion:
    return err("versão de registro desconhecida: " & $version)
  for field in ["seq", "ts", "origin", "prev", "sha", "text"]:
    if not j.hasKey(field):
      return err("registro sem o campo '" & field & "'")
  ok(MemoryRecord(
    seq:     j["seq"].getBiggestInt(),
    tsMs:    j["ts"].getBiggestInt(),
    origin:  j["origin"].getStr(),
    prevSha: j["prev"].getStr(),
    sha:     j["sha"].getStr(),
    text:    j["text"].getStr(),
  ))
