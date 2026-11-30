## The IPC server answers `status` and `logs` from the providers it was
## started with, over a real Unix socket.

import std/[json, os, strutils, unittest]
import chronos
import chronos/transports/stream
import donkey/app/ipc_server
import donkey/adapters/filesystem/fs_adapter
import donkey/ports/ipc

proc request(sockPath, line: string): Future[string] {.async.} =
  let transport = await connect(initTAddress(sockPath))
  defer: await transport.closeWait()
  discard await transport.write(line & "\n")
  return await transport.readLine(sep = "\n")

proc runTests*() =
  suite "ipc server":
    test "status and logs come from the providers given at start":
      let sockPath = getTempDir() / ("donkey_ipc_" & $getCurrentProcessId() & ".sock")
      defer: removeFile(sockPath)
      let statusFn: StatusProvider = proc(): DaemonStatus {.gcsafe, raises: [].} =
        DaemonStatus(uptimeSec: 42, sessionCount: 3)
      let logFn: LogProvider = proc(n: int): seq[IpcLogEntry] {.gcsafe, raises: [].} =
        @[IpcLogEntry(level: "info", msg: "asked for " & $n)]
      startIpcServer(newFsAdapter(), sockPath, statusFn, logFn)
      let status = parseJson(waitFor request(sockPath, """{"cmd":"status"}"""))
      check status["ok"].getBool
      check status["data"]["uptimeSec"].getInt == 42
      check status["data"]["sessionCount"].getInt == 3
      let logs = waitFor request(sockPath, """{"cmd":"logs","n":7}""")
      check "asked for 7" in logs
      let unknown = parseJson(waitFor request(sockPath, """{"cmd":"nope"}"""))
      check not unknown["ok"].getBool

    test "breaker_reset forwards the host to the reset provider":
      let sockPath = getTempDir() / ("donkey_ipc_reset_" & $getCurrentProcessId() & ".sock")
      defer: removeFile(sockPath)
      let statusFn: StatusProvider = proc(): DaemonStatus {.gcsafe, raises: [].} =
        DaemonStatus()
      let logFn: LogProvider = proc(n: int): seq[IpcLogEntry] {.gcsafe, raises: [].} =
        @[]
      let resetFn: ResetProvider = proc(host: string): bool {.gcsafe, raises: [].} =
        host == "api.telegram.org"
      startIpcServer(newFsAdapter(), sockPath, statusFn, logFn, resetFn)

      let okResp = parseJson(waitFor request(sockPath,
        """{"cmd":"breaker_reset","host":"api.telegram.org"}"""))
      check okResp["ok"].getBool
      check okResp["data"]["host"].getStr == "api.telegram.org"
      check okResp["data"]["reset"].getBool

      let missing = parseJson(waitFor request(sockPath,
        """{"cmd":"breaker_reset"}"""))
      check not missing["ok"].getBool

      let refused = parseJson(waitFor request(sockPath,
        """{"cmd":"breaker_reset","host":"other.example"}"""))
      check not refused["ok"].getBool

when isMainModule:
  runTests()
