## O contexto de memória que entra no prompt tem teto em bytes.
##
## Sem teto, o `memoryMd` cresce com o uso: nesta instalação, 101 memórias
## somavam 220 KB (~55 mil tokens) num único turno. O teto por número de nós
## não resolve — um nó sozinho pode ser maior que o orçamento inteiro.

import std/[strutils, unicode, unittest]
import donkey/domain/memory/context_budget_pure

proc runTests*() =
  suite "contexto de memória: orçamento em bytes":
    test "tudo cabe: junta na ordem, como antes":
      let contents = @["primeira", "segunda", "terceira"]
      check fitMemoryContext(contents, 1_000) == contents.join("\n\n")

    test "corta no orçamento, sem passar dele":
      let contents = @[repeat('a', 100), repeat('b', 100), repeat('c', 100)]
      let fitted = fitMemoryContext(contents, 250)
      check fitted.len <= 250
      check fitted.startsWith(repeat('a', 100))
      check fitted.contains(repeat('b', 100))
      ## a terceira entra truncada, nunca inteira
      check fitted.count('c') == 250 - 100 - 2 - 100 - 2

    test "uma memória maior que o orçamento cabe truncada":
      let fitted = fitMemoryContext(@[repeat('x', 10_000)], 64)
      check fitted.len == 64
      check fitted == repeat('x', 64)

    test "nunca corta no meio de um rune":
      ## 'á' ocupa 2 bytes e '😀' 4: um corte cego deixaria UTF-8 inválido.
      let text = repeat("á", 100)              # 200 bytes
      let fitted = fitMemoryContext(@[text], 51)   # ímpar, cai no meio de um 'á'
      check fitted.len == 50                        # recua um byte
      for r in fitted.runes: discard                # decodifica sem erro
      check fitted.len mod 2 == 0
      let emoji = repeat("😀", 10)             # 40 bytes
      let cut = fitMemoryContext(@[emoji], 30)
      check cut.len == 28
      for r in cut.runes: discard

    test "orçamento vazio ou negativo não devolve nada":
      check fitMemoryContext(@["abc"], 0) == ""
      check fitMemoryContext(@["abc"], -1) == ""

    test "lista vazia devolve vazio":
      check fitMemoryContext(@[], 100) == ""

    test "memórias vazias não gastam orçamento":
      check fitMemoryContext(@["", "abc", "  "], 10) == "abc"

when isMainModule:
  runTests()
