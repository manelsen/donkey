## Abstenção no recall (RFC 0003, E3).
##
## Um hit abaixo do limiar não é memória: é o vizinho mais próximo de uma
## pergunta que não tem resposta guardada. O limiar é opt-in (0 = desligado),
## porque escolhê-lo é decisão de dado, não de gosto — e o log passa a
## registrar a faixa de scores de todo turno com hit.

import std/unittest
import donkey/core/pipeops
import donkey/domain/memory/recall_pure
import donkey/domain/memory/context_policy_pure

proc hit(text: string; score: float32): MemoryHit =
  MemoryHit(content: text, score: score, kind: "memory")

proc runTests*() =
  suite "abstenção no recall":
    test "limiar zero não filtra nada":
      let hits = @[hit("a", 0.2), hit("b", 0.9)]
      check filterByScore(hits, 0.0).len == 2

    test "corta o que está abaixo e mantém a ordem":
      let hits = @[hit("a", 0.91), hit("b", 0.42), hit("c", 0.77)]
      let kept = filterByScore(hits, 0.7)
      check kept.len == 2
      check kept[0].content == "a"
      check kept[1].content == "c"

    test "tudo abaixo do limiar abstém: lista vazia":
      let hits = @[hit("a", 0.30), hit("b", 0.21)]
      check filterByScore(hits, 0.5).len == 0

    test "a faixa de scores do turno é o que o log registra":
      let hits = @[hit("a", 0.91), hit("b", 0.42)]
      let r = scoreRange(hits)
      check r.low == 0.42'f32
      check r.high == 0.91'f32
      check scoreRange(@[]).high == 0.0'f32

    test "o rótulo distingue abstenção de recall vazio":
      check recallOutcome(true, 2) == "hit"
      check recallOutcome(true, 0) == "empty"
      check recallOutcome(false, 0) == "skip"
      check outcomesWithAbstention(attempted = true, rawHits = 3, keptHits = 0) == "abstain"
      check outcomesWithAbstention(attempted = true, rawHits = 3, keptHits = 2) == "hit"
      check outcomesWithAbstention(attempted = true, rawHits = 0, keptHits = 0) == "empty"
      check outcomesWithAbstention(attempted = false, rawHits = 0, keptHits = 0) == "skip"

    test "a faixa de similaridade ignora quem não veio do embedding":
      let hits = @[MemoryHit(content: "a", similarity: 0.62'f32),
                   MemoryHit(content: "b", similarity: 0.0'f32),
                   MemoryHit(content: "c", similarity: 0.48'f32)]
      let r = similarityRange(hits)
      check r.low == 0.48'f32
      check r.high == 0.62'f32
      check similarityRange(@[MemoryHit(content: "só palavra")]).high == 0.0'f32

when isMainModule:
  runTests()
