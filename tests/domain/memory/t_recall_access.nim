## Acesso à memória (RFC 0003, E4.2).
##
## Sem isso, esquecer só pode olhar idade. Frequência de acesso é o que a
## literatura usa (recência + frequência + grau) e o que o Donkey não media:
## das 103 memórias, ~6 cabem no fallback e no máximo 8 vêm por recall — a
## maior parte nunca chega ao modelo, e não havia como saber qual.

import std/[tables, unittest]
import donkey/domain/memory/recall_access_pure

proc runTests*() =
  suite "acesso à memória":
    test "conta hits e guarda o último":
      var access: Table[string, AccessEntry]
      bumpAccess(access, @["mem:u:1", "mem:u:2"], 1000)
      check access["mem:u:1"].hits == 1
      check access["mem:u:1"].lastHitMs == 1000
      bumpAccess(access, @["mem:u:1"], 2000)
      check access["mem:u:1"].hits == 2
      check access["mem:u:1"].lastHitMs == 2000
      check access["mem:u:2"].hits == 1
      check access["mem:u:2"].lastHitMs == 1000

    test "id vazio não cria entrada":
      var access: Table[string, AccessEntry]
      bumpAccess(access, @["", "mem:u:1"], 1000)
      check access.len == 1
      check not access.hasKey("")

    test "lista vazia não mexe em nada":
      var access: Table[string, AccessEntry]
      bumpAccess(access, @[], 1000)
      check access.len == 0

    test "nunca acessada é distinguível de acessada uma vez":
      var access: Table[string, AccessEntry]
      bumpAccess(access, @["mem:u:1"], 5000)
      check neverAccessed(access, "mem:u:9")
      check not neverAccessed(access, "mem:u:1")

when isMainModule:
  runTests()
