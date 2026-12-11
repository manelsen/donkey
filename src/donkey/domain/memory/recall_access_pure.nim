## Acesso à memória: quantas vezes cada memória foi lembrada, e quando
## (RFC 0003, E4.2).
##
## Dado derivado, não memória: se o arquivo de contadores desaparecer, o pior
## que acontece é perder a estatística — nunca o que a pessoa sabe. É o que
## permite esquecer por frequência além de idade.

import std/tables

type AccessEntry* = object
  hits*:       int     ## vezes que a memória entrou num prompt por recall
  lastHitMs*:  int64   ## 0 = nunca

func bumpAccess*(entries: var Table[string, AccessEntry]; ids: seq[string];
                 nowMs: int64) =
  ## Um hit por id listado; id vazio é ignorado (backend sem id).
  for id in ids:
    if id.len == 0:
      continue
    var entry = entries.getOrDefault(id)
    inc entry.hits
    entry.lastHitMs = nowMs
    entries[id] = entry

func neverAccessed*(entries: Table[string, AccessEntry]; id: string): bool =
  ## `true` quando a memória nunca foi lembrada num prompt desde que o
  ## contador existe.
  not entries.hasKey(id)
