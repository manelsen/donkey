## O store append-only de memórias (RFC 0003, Etapa 1).
##
## Um registro por memória, em `{paddock}/memory/records.jsonl`, com
## sequência monotônica, hash encadeado e origem. É o que faz do texto uma
## fonte: auditável, diffável, e suficiente p'ra reconstruir o grafo (Etapa 2).
##
## A leitura do último registro usa a **cauda** do arquivo — o store cresce
## com o uso e só o fim interessa p'ra escrever o próximo.

import std/[algorithm, os, sets, strutils]
import ../../core/pipeops
import ../../ports/fs
import ../../ports/multigraph_store
import ../../domain/memory/memory_record_pure
import ../../domain/memory/provenance_pure
import ../../infra/hashing

const
  MemoryLedgerDirName* = "memory"
  MemoryLedgerFileName* = "records.jsonl"
  ## Quanto se lê do fim p'ra achar o último registro; cresce se a última
  ## memória for maior que isso.
  LedgerTailBytes* = 64 * 1024
  LedgerMaxTailBytes* = 8 * 1024 * 1024

func ledgerPath*(paddockDir: string): string =
  paddockDir / MemoryLedgerDirName / MemoryLedgerFileName

proc lastRecordLine(fs: FsRuntimePort; path: string): Result[string, string] =
  ## A última linha do store, lida da cauda.
  if fs.entryKind(path) != fekFile:
    return ok("")
  var budget = LedgerTailBytes
  while true:
    let size = fs.fileSize(path).get(-1'i64)
    let tail = fs.readTail(path, budget)
    if tail.isErr:
      return err(tail.error)
    let lines = tail.get().splitLines()
    ## A primeira linha pode estar cortada quando a leitura começou no meio
    ## dela; a última nunca está (o arquivo termina em newline).
    for i in countdown(lines.high, 0):
      if lines[i].strip().len > 0:
        return ok(lines[i].strip())
    if size >= 0 and size <= int64(budget):
      return ok("")
    budget *= 4
    if budget > LedgerMaxTailBytes:
      return err("último registro maior que " & $LedgerMaxTailBytes & " bytes")

proc headOf(fs: FsRuntimePort; path: string): Result[tuple[seq: int64, sha: string], string] =
  let line = ? lastRecordLine(fs, path)
  if line.len == 0:
    return ok((seq: 0'i64, sha: ""))
  let rec = ? decodeMemoryRecord(line)
  ok((seq: rec.seq, sha: rec.sha))

proc appendMemoryRecord*(fs: FsRuntimePort; path: string; tsMs: int64;
                         origin, text: string): Result[MemoryRecord, string] =
  ## Anexa um registro e devolve o que foi escrito. `seq` vem do último
  ## registro (1 no primeiro) e `sha` encadeia no anterior.
  let dir = parentDir(path)
  if dir.len > 0:
    ? fs.createDir(dir)
  let head = ? headOf(fs, path)
  let nextSeq = head.seq + 1
  let input = recordHashInput(nextSeq, tsMs, origin, head.sha, text)
  let rec = MemoryRecord(seq: nextSeq, tsMs: tsMs, origin: origin,
                         prevSha: head.sha, sha: sha256Hex(input), text: text)
  ? fs.appendFile(path, encodeMemoryRecord(rec) & "\n")
  ok(rec)

proc appendMemoryRecordOnce*(fs: FsRuntimePort; path: string; tsMs: int64;
                             origin, text: string): Result[bool, string] =
  ## Anexa o registro, a menos que o **texto exato** já esteja no store.
  ##
  ## Dedupe determinístico, sem LLM e sem julgar relevância: o mesmo fato dito
  ## duas vezes não paga dois registros. A comparação é pelo SHA-256 do texto
  ## **aparado**: espaço nas pontas é ruído de formatação, não intenção —
  ## `"gosta de Nim"` e `"gosta de Nim "` são a mesma memória. O que difere no
  ## meio (`"Nim"` × `"NIM"`) continua sendo outra coisa, e entra.
  ##
  ## `true` = gravou; `false` = já estava (sucesso, sem registro novo).
  if fs.entryKind(path) == fekFile:
    let digest = sha256Hex(text.strip())
    let existing = ? fs.readFile(path)
    for line in existing.splitLines():
      if line.strip().len == 0:
        continue
      let rec = ? decodeMemoryRecord(line)
      if sha256Hex(rec.text.strip()) == digest:
        return ok(false)
  discard ? appendMemoryRecord(fs, path, tsMs, origin, text)
  ok(true)

proc verifyMemoryChain*(fs: FsRuntimePort; path: string): Result[int, string] =
  ## Conta os registros e falha no primeiro desvio: sequência fora de ordem,
  ## elo quebrado ou hash que não confere com o conteúdo.
  if fs.entryKind(path) != fekFile:
    return ok(0)
  let content = ? fs.readFile(path)
  var prev = ""
  var expected = 1'i64
  var count = 0
  for line in content.splitLines():
    if line.strip().len == 0:
      continue
    let rec = ? decodeMemoryRecord(line)
    if rec.seq != expected:
      return err("sequência fora de ordem no registro " & $rec.seq &
                 " (esperado " & $expected & ")")
    if rec.prevSha != prev:
      return err("cadeia quebrada no registro " & $rec.seq)
    let input = recordHashInput(rec.seq, rec.tsMs, rec.origin, rec.prevSha, rec.text)
    if sha256Hex(input) != rec.sha:
      return err("hash não confere no registro " & $rec.seq)
    prev = rec.sha
    inc expected
    inc count
  ok(count)

proc exportMemoriesToLedger*(graph: MultigraphStorePort; userId: string;
                             path: string; fs: FsRuntimePort;
                             limit = 100_000): Result[int, string] =
  ## Backfill (RFC 0003, E1→E2): o que já está no índice vira registro de
  ## texto, preservando origem e ordem. Idempotente: uma memória cujo texto já
  ## está no ledger não é escrita de novo, então rodar outra vez não duplica
  ## e uma memória nova entra na execução seguinte.
  var seen: HashSet[string]
  if fs.entryKind(path) == fekFile:
    let existing = ? fs.readFile(path)
    for line in existing.splitLines():
      if line.strip().len == 0:
        continue
      let rec = ? decodeMemoryRecord(line)
      seen.incl sha256Hex(rec.text)
  var nodes = ? graph.listNodesLimited(userId, "memory", limit, 16 * 1024 * 1024)
  ## A listagem vem do mais novo p'ra o mais antigo; o ledger é cronológico,
  ## porque a ordem é o que a reindexação usa p'ra religar no tempo.
  nodes.reverse()
  var written = 0
  for node in nodes:
    let digest = sha256Hex(node.content)
    if digest in seen:
      continue
    let origin = originLabel(originFromMeta(node.meta))
    discard ? appendMemoryRecord(fs, path, node.timestamp * 1000, origin, node.content)
    seen.incl digest
    inc written
  ok(written)
