## O relatório de acesso à memória (RFC 0003, E4.2/E4.3).
##
## É o que transforma o contador em algo que se olha antes de decidir
## qualquer esquecimento: quantas memórias o índice tem, quantas já entraram
## num prompt, e quais nunca entraram.

import std/[strutils, tables, unittest]
import donkey/domain/memory/recall_access_pure
import donkey/app/memory_access_report

proc runTests*() =
  suite "relatório de acesso":
    test "índice vazio não quebra":
      var entries: Table[string, AccessEntry]
      let lines = accessReportLines(@[], entries)
      check lines[0].contains("0")

    test "conta acessadas e nunca acessadas":
      var entries: Table[string, AccessEntry]
      bumpAccess(entries, @["mem:u:1", "mem:u:1"], 1000)
      let lines = accessReportLines(@["mem:u:1", "mem:u:2", "mem:u:3"], entries)
      let text = lines.join("\n")
      check text.contains("3 memória")
      check text.contains("1 com acesso")
      check text.contains("2 nunca")

    test "ordena o top por hits e mostra o último hit":
      var entries: Table[string, AccessEntry]
      bumpAccess(entries, @["mem:u:a"], 1_700_000_000_000)
      bumpAccess(entries, @["mem:u:b"], 1_700_000_000_000)
      bumpAccess(entries, @["mem:u:b"], 1_700_000_100_000)
      let text = accessReportLines(@["mem:u:a", "mem:u:b"], entries).join("\n")
      let aPos = text.find("mem:u:a")
      let bPos = text.find("mem:u:b")
      check bPos >= 0 and aPos >= 0
      check bPos < aPos                      ## b tem mais hits, vem antes
      check text.contains("2×")

    test "nunca acessadas aparecem listadas, limitadas":
      var entries: Table[string, AccessEntry]
      let ids = block:
        var s: seq[string] = @[]
        for i in 0 ..< 30: s.add "mem:u:" & $i
        s
      let text = accessReportLines(ids, entries, listLimit = 5).join("\n")
      check text.contains("mem:u:0")
      check not text.contains("mem:u:25")

when isMainModule:
  runTests()
