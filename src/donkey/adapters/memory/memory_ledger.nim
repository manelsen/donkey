## O store append-only de memórias (RFC 0003, Etapa 1).
##
## Um registro por memória, em `{paddock}/memory/records.jsonl`, com
## sequência monotônica, hash encadeado e origem. É o que faz do texto uma
## fonte: auditável, diffável, e suficiente p'ra reconstruir o grafo (Etapa 2).
##
## A leitura do último registro usa a **cauda** do arquivo — o store cresce
## com o uso e só o fim interessa p'ra escrever o próximo.

import std/[os, strutils]
import ../../core/pipeops
import ../../ports/fs
import ../../domain/memory/memory_record_pure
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
