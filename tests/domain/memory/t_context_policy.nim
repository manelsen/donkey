## De onde vem a memória do turno: do recall quando há busca e a mensagem tem
## assunto; do dump de todos os nós só quando não há busca.

import std/unittest
import donkey/core/types
import donkey/ports/memory
import donkey/domain/memory/context_policy_pure

proc runTests*() =
  suite "política do contexto de memória":
    test "com busca e uma mensagem com assunto, a memória vem do recall":
      check planMemory(searchAvailable = true, "qual a senha do wifi?") == mpRecall

    test "sem busca, o dump é a única fonte de memória":
      check planMemory(searchAvailable = false, "qual a senha do wifi?") == mpDump
      check planMemory(searchAvailable = false, "oi") == mpDump

    test "sem texto na mensagem, o dump":
      check planMemory(searchAvailable = true, "") == mpDump
      check planMemory(searchAvailable = true, "   ") == mpDump

    test "cumprimento ou agradecimento não busca nem despeja memória":
      ## "Valeu!" não pergunta nada: os oito vizinhos mais próximos de um
      ## agradecimento são conversa velha na frente da mensagem.
      check planMemory(searchAvailable = true, "oi") == mpNone
      check planMemory(searchAvailable = true, "Valeu! 😊") == mpNone
      check planMemory(searchAvailable = true, "bom dia") == mpNone

    test "um sim ou um não é decisão: busca":
      check planMemory(searchAvailable = true, "não") == mpRecall

    test "só o plano de dump lê o contexto inteiro":
      ## Recall que volta vazio fica vazio: despejar os nós mais novos no
      ## lugar punha memória sem relação na frente de toda pergunta sem
      ## resposta guardada.
      check needsMemoryDump(mpDump)
      check not needsMemoryDump(mpRecall)
      check not needsMemoryDump(mpNone)

    test "resultado do recall para o log":
      check recallOutcome(true, 3) == "hit"
      check recallOutcome(true, 0) == "empty"
      check recallOutcome(false, 0) == "skip"

  suite "port: perfil sem o dump":
    test "usa loadProfile quando o backend separa":
      type C = ref object
        dumpReads: int
      let c = C()
      let port = MemoryRuntimePort(
        loadProfile: proc(userId: UserId): UserContext {.gcsafe, raises: [].} =
          UserContext(userId: userId, userMd: "perfil", memoryMd: ""),
        loadContext: proc(userId: UserId): UserContext {.gcsafe, raises: [].} =
          inc c.dumpReads
          UserContext(userId: userId, memoryMd: "dump"))
      let got = port.loadProfileOrContext(UserId("u1"))
      check got.userMd == "perfil"
      check got.memoryMd == ""
      check c.dumpReads == 0

    test "sem loadProfile, cai no contexto inteiro":
      let port = MemoryRuntimePort(
        loadContext: proc(userId: UserId): UserContext {.gcsafe, raises: [].} =
          UserContext(userId: userId, memoryMd: "dump"))
      check port.loadProfileOrContext(UserId("u1")).memoryMd == "dump"

when isMainModule:
  runTests()
