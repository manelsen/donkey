## Devolver ao kernel as páginas que o alocador já liberou.
##
## O glibc guarda um heap por thread (uma arena para cada worker HTTP, cada um
## com o seu laço Chronos) e não encolhe sozinho: o daemon fica no tamanho do
## pico em vez do tamanho do conjunto vivo. Este módulo resolve `malloc_trim`
## em tempo de execução, porque o mesmo fonte também é compilado contra a musl
## (a imagem Docker) — um `importc` direto quebraria aquele link.

import std/unittest

import donkey/infra/allocator

proc runTests*() =
  suite "allocator: trim do heap":
    test "trimHeap responde sem lançar":
      # Não importa se o alocador devolveu páginas: o contrato é não falhar
      # quando a plataforma não oferece `malloc_trim` (musl).
      discard trimHeap()

    test "trimHeap pode ser chamado repetidamente":
      discard trimHeap()
      discard trimHeap()

    test "trimHeap cabe num `proc(): bool {.gcsafe.}`":
      let trim: proc(): bool {.gcsafe.} = trimHeap
      check trim != nil

when isMainModule:
  runTests()
