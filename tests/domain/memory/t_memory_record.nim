## O registro de memória em texto: forma canônica, codificação e leitura.
##
## A Etapa 1 da RFC 0003 faz do texto a fonte: um registro por memória, com
## sequência monotônica, hash encadeado e origem. O domínio só decide a forma
## — quem escreve e quem verifica é a camada de aplicação.

import std/[json, strutils, unittest]
import donkey/core/pipeops
import donkey/domain/memory/memory_record_pure

proc runTests*() =
  suite "registro de memória":
    test "ida e volta: codifica e decodifica sem perder nada":
      let r = MemoryRecord(seq: 7, tsMs: 1_800_000_000_000'i64,
                           origin: "turn:sess-1", prevSha: "abc",
                           sha: "def", text: "a pessoa prefere respostas curtas")
      let back = decodeMemoryRecord(encodeMemoryRecord(r))
      check back.isOk
      check back.get() == r

    test "a forma canônica muda quando qualquer campo muda":
      let base = recordHashInput(seq = 1, tsMs = 10, origin = "o",
                                 prevSha = "p", text = "t")
      check recordHashInput(seq = 2, tsMs = 10, origin = "o", prevSha = "p", text = "t") != base
      check recordHashInput(seq = 1, tsMs = 11, origin = "o", prevSha = "p", text = "t") != base
      check recordHashInput(seq = 1, tsMs = 10, origin = "x", prevSha = "p", text = "t") != base
      check recordHashInput(seq = 1, tsMs = 10, origin = "o", prevSha = "q", text = "t") != base
      check recordHashInput(seq = 1, tsMs = 10, origin = "o", prevSha = "p", text = "u") != base

    test "a forma canônica não confunde campos concatenados":
      ## `origin="ab", text="c"` não pode gerar a mesma entrada que
      ## `origin="a", text="bc"`.
      check recordHashInput(1, 10, "ab", "p", "c") !=
            recordHashInput(1, 10, "a", "p", "bc")

    test "versão desconhecida é erro, não silêncio":
      let line = """{"v":99,"seq":1,"ts":10,"origin":"o","prev":"p","sha":"s","text":"t"}"""
      check decodeMemoryRecord(line).isErr

    test "linha corrompida é erro":
      check decodeMemoryRecord("{nao e json").isErr
      check decodeMemoryRecord("").isErr

when isMainModule:
  runTests()
