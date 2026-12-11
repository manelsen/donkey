## Poda de transcrições antigas (RFC 0003, E36.1).
##
## O diretório de sessões cresce com o uso e nada o poda. Um comando manual
## com `--dry-run` basta p'ro operador, sem política automática: o que
## desaparece é histórico de conversa, e a decisão de apagar é de quem olhou.
##
## A sessão **mais nova** nunca entra na lista, qualquer que seja a idade: é a
## que o `loadRecentContext` lê e a que a pessoa está usando.

import std/[algorithm, os, strutils]
import ../core/pipeops
import ../ports/fs

const SessionsDirName* = "sessions"

type
  PruneReport* = object
    candidates*: seq[string]  ## ids que atendem a idade (ordenados do mais velho)
    deleted*:    int

func daySeconds*(): int64 = 86_400
  ## `FsEntry.mtime` é em segundos Unix; o cutoff acompanha a unidade.

proc pruneSessions*(fs: FsRuntimePort; sessionsDir: string; nowSec: int64;
                    olderThanDays: int; dryRun = false):
                    Result[PruneReport, string] =
  ## Sessões (`.jsonl`) cujo `mtime` é mais antigo que `olderThanDays`.
  ## `olderThanDays <= 0` é recusado: podar tudo por acidente não pode ser
  ## resultado de um zero esquecido na linha de comando.
  if olderThanDays <= 0:
    return err("--older-than precisa ser maior que zero dias")
  let cutoff = nowSec - int64(olderThanDays) * daySeconds()
  let listed = fs.listDir(sessionsDir)
  if listed.isErr:
    return ok(PruneReport())            ## sem diretório, nada a podar
  var files: seq[FsEntry] = @[]
  for entry in listed.get():
    if entry.kind == fekFile and entry.path.endsWith(".jsonl"):
      files.add entry
  files.sort(proc(a, b: FsEntry): int = cmp(a.mtime, b.mtime))
  var oldEnough: seq[FsEntry] = @[]
  for i, entry in files:
    if i == files.high:                  ## a mais nova fica, sempre
      continue
    if entry.mtime > 0 and entry.mtime < cutoff:
      oldEnough.add entry
  var report = PruneReport()
  for entry in oldEnough:
    report.candidates.add entry.path.extractFilename().changeFileExt("")
  if dryRun:
    return ok(report)
  for entry in oldEnough:
    ? fs.remove(entry.path, recursive = false)
    inc report.deleted
  ok(report)
