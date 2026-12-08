## A ordem entre recall e dump de memória: a memória entra no prompt pelo
## recall; o dump de todos os nós só quando a recall não devolve nada.

import std/unittest
import donkey/core/types
import donkey/ports/memory
import donkey/domain/memory/context_policy_pure

proc runTests*() =
  suite "política do contexto de memória":
    test "recall com hit dispensa o dump":
      check not needsMemoryDump(recallAttempted = true, recalledLen = 3)

    test "recall vazio pede o dump":
      check needsMemoryDump(recallAttempted = true, recalledLen = 0)

    test "sem recall (sem busca ou sem texto) pede o dump":
      check needsMemoryDump(recallAttempted = false, recalledLen = 0)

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
