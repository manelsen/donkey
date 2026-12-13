## Poda de transcrições antigas (RFC 0003, E36.1 manual e E36.2 automática).
##
## O diretório de sessões cresce com o uso. O comando manual
## (`ctl session prune --older-than <dias> [--dry-run]`) é a decisão do
## operador olhando a lista; a retenção automática é opt-in por
## `DONKEY_SESSION_RETENTION_DAYS` (desligada por padrão, como a de anexos):
## ligada, a manutenção periódica do daemon poda o que passar da idade.
##
## A sessão **mais nova** de cada pessoa nunca entra na lista, qualquer que
## seja a idade: é a que o `loadRecentContext` lê e a que ela está usando.

import std/[algorithm, os, strutils]
import ../config/environment
import ../core/log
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

const SessionRetentionEnv* = "DONKEY_SESSION_RETENTION_DAYS"

func sessionRetentionDays*(env: Environment): int =
  ## Dias de retenção automática; ausente, zero, negativo ou não-numérico
  ## desliga (0) — nada é apagado sem o operador escrever um número.
  try: max(0, parseInt(env.get(SessionRetentionEnv).strip))
  except ValueError: 0

proc pruneAllSessions*(fs: FsRuntimePort; paddocksDir: string; nowSec: int64;
                       days: int; log: Logger): int {.gcsafe, raises: [].} =
  ## A poda do E36.1 em todos os paddocks; devolve quantas sessões saíram.
  ## Desligada com `days <= 0`. Um paddock que não lista é pulado e logado.
  if days <= 0:
    return 0
  let paddocks = fs.listDir(paddocksDir).valueOr:
    log.warn("session retention: cannot list " & paddocksDir & ": " & error)
    return 0
  for paddock in paddocks:
    if paddock.kind != fekDir:
      continue
    let sessionsDir = paddock.path / SessionsDirName
    let report = pruneSessions(fs, sessionsDir, nowSec, days)
    if report.isErr:
      log.warn("session retention: " & sessionsDir & ": " & report.error)
      continue
    result += report.get().deleted
