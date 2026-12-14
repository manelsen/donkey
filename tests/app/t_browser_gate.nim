## E28.1/E28.2: o portão em runtime — sem autorização o pedido não passa;
## com a permissão da origem passa; e cada tentativa vai para o registro.

import std/[os, sequtils, strutils, unittest, times]
import donkey/core/pipeops
import donkey/core/log
import donkey/core/security/approval
import donkey/domain/browser_gate_pure
import donkey/ports/approval
import donkey/ports/fs
import donkey/adapters/filesystem/fs_adapter
import donkey/app/browser_gate

var gGranted: seq[(string, string)]
var gLog = newLogger("test.gate", lvlError)

proc fakeStanding(): StandingApprovalPort =
  StandingApprovalPort(
    has: proc(userId, key: string): bool {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        (userId, key) in gGranted,
    grant: proc(userId, key: string): Result[void, string]
        {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        gGranted.add (userId, key)
      ok(),
    revoke: proc(userId, key: string): Result[void, string]
        {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        gGranted.keepItIf(it != (userId, key))
      ok(),
    list: proc(userId: string): seq[string] {.gcsafe, raises: [].} =
      @[],
    listTimed: proc(userId: string): seq[tuple[key: string, expiresAtMs: int64]]
        {.gcsafe, raises: [].} =
      @[],
    grantExpiring: proc(userId, key: string; expiresMs: int64):
        Result[void, string] {.gcsafe, raises: [].} =
      ok())

proc runTests*() =
  suite "browser gate at runtime (E28.1/E28.2)":
    test "a POST without authorization is blocked and logged":
      let root = getTempDir() / "donkey_gate_test"
      removeDir(root)
      createDir(root)
      defer: removeDir(root)
      let fs = newFsAdapter()
      let gate = newBrowserGate(fs, root, "alice", fakeStanding(), gLog)
      let verdict = gate.evaluate("POST", "https://loja.example/pagar?cartao=1")
      check verdict.decision == gdAsk
      check verdict.outcome == goBlocked
      let logged = readFile(root / "state" / GateLogFile)
      check "POST https://loja.example" in logged
      check "asked" in logged
      check "cartao=1" notin logged     ## a query não vai ao registro

    test "a GET passes without any authorization and is not logged":
      let root = getTempDir() / "donkey_gate_test2"
      removeDir(root)
      createDir(root)
      defer: removeDir(root)
      let gate = newBrowserGate(newFsAdapter(), root, "alice", fakeStanding(), gLog)
      let verdict = gate.evaluate("GET", "https://loja.example/")
      check verdict.outcome == goAllowed
      check not fileExists(root / "state" / GateLogFile)

    test "a standing permission for the origin lets the POST through":
      let root = getTempDir() / "donkey_gate_test3"
      removeDir(root)
      createDir(root)
      defer: removeDir(root)
      gGranted = @[("alice", "browser:https://loja.example")]
      let gate = newBrowserGate(newFsAdapter(), root, "alice", fakeStanding(), gLog)
      let verdict = gate.evaluate("POST", "https://loja.example/pagar")
      check verdict.outcome == goAllowed
      check "autorização" in verdict.reason
      ## E outro destino na mesma sessão continua barrado.
      let other = gate.evaluate("POST", "https://outra.example/x")
      check other.outcome == goBlocked

when isMainModule:
  runTests()
