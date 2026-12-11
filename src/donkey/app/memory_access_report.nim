## Relatório de acesso à memória (RFC 0003, E4.2/E4.3).
##
## O contador (`memory/access.json`) só vale quando é olhado: este módulo
## transforma contadores + ids do índice nas linhas que o operador lê antes de
## decidir qualquer esquecimento. Sem I/O — recebe os dados e devolve texto.

import std/[algorithm, strutils, tables, times]
import ../domain/memory/recall_access_pure

proc dayOf*(ms: int64): string =
  ## `2026-12-10 08:00` em UTC; "nunca" quando não houve hit.
  if ms <= 0:
    return "nunca"
  fromUnix(ms div 1000).utc.format("yyyy-MM-dd HH:mm")

proc accessReportLines*(memoryIds: seq[string];
                        entries: Table[string, AccessEntry];
                        top = 10; listLimit = 20): seq[string] =
  ## Quantas memórias o índice tem, quantas já entraram num prompt por recall,
  ## o top por hits e as que nunca entraram.
  var accessed, never: seq[string]
  for id in memoryIds:
    if entries.hasKey(id) and entries[id].hits > 0: accessed.add id
    else: never.add id
  result.add $memoryIds.len & " memória(s) no índice · " &
             $accessed.len & " com acesso · " & $never.len & " nunca"
  if accessed.len > 0:
    accessed.sort(proc(a, b: string): int =
      cmp(entries[b].hits, entries[a].hits))
    result.add "Top por hits:"
    for id in accessed[0 ..< min(accessed.len, top)]:
      result.add "  " & id & "  " & $entries[id].hits & "×  último " &
                 dayOf(entries[id].lastHitMs)
  if never.len > 0:
    result.add "Nunca acessadas:"
    for id in never[0 ..< min(never.len, listLimit)]:
      result.add "  " & id
    if never.len > listLimit:
      result.add "  … e mais " & $(never.len - listLimit)
