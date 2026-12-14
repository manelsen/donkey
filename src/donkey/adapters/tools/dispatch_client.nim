## Synchronous AF_UNIX client for the dispatcher (E26.1). Blocking
## std/net like the ctl IPC client: sandbox runs already block their
## caller for the container's lifetime, so a blocking request/response
## matches. `timeoutMs` must outlive the operation (runOnce carries
## the spec's own deadline).

import std/[json, net, os, strutils]
import ../../core/pipeops
import ../../domain/dispatch_pure
import ../../ports/dispatch

type DispatchClient* = ref object
  socketPath*: string

proc socketExists(path: string): bool =
  ## fileExists é falso para sockets: stat direto (como no ipc/client).
  if fileExists(path):
    return true
  try:
    discard getFileInfo(path)
    result = true
  except CatchableError:
    result = false

proc call*(client: DispatchClient; req: JsonNode;
           timeoutMs: int): Result[JsonNode, string] =
  if not socketExists(client.socketPath):
    return err("dispatch unavailable: socket not found: " & client.socketPath)
  try:
    let sock = newSocket(Domain.AF_UNIX, SockType.SOCK_STREAM,
                         Protocol.IPPROTO_IP)
    defer: sock.close()
    sock.connectUnix(client.socketPath)
    sock.send($req & "\n")
    let line = sock.recvLine(timeout = max(1000, timeoutMs))
    if line.len == 0:
      return err("dispatch: empty response")
    let resp = parseJson(line)
    if not resp{"ok"}.getBool(false):
      return err(resp{"error"}.getStr("dispatch error"))
    ok(resp)
  except CatchableError as e:
    err("dispatch: " & e.msg)

proc toPort*(client: DispatchClient): DispatchPort =
  let c = client
  result.runOnce = proc(spec: RunOnceSpec): Result[RunOnceOutcome, string]
      {.gcsafe, raises: [].} =
    let timeoutMs = (if spec.timeoutSec > 0: spec.timeoutSec
                     else: DefaultTimeoutSec) * 1000 + 30_000
    let resp = c.call(runOnceRequestJson(spec), timeoutMs)
    if resp.isErr:
      return err(resp.error)
    ok(RunOnceOutcome(
      exitCode: resp.get(){"exit_code"}.getInt(-1),
      output: resp.get(){"output"}.getStr(""),
      truncated: resp.get(){"truncated"}.getBool(false),
      timedOut: resp.get(){"timed_out"}.getBool(false)))
  result.browserStart = proc(spec: BrowserSpec):
      Result[string, string] {.gcsafe, raises: [].} =
    let resp = c.call(browserStartRequestJson(spec), 120_000)
    if resp.isErr:
      return err(resp.error)
    ok(resp.get(){"id"}.getStr(""))
  result.computerStart = proc(spec: RunOnceSpec):
      Result[string, string] {.gcsafe, raises: [].} =
    let resp = c.call(computerStartRequestJson(spec), 120_000)
    if resp.isErr:
      return err(resp.error)
    ok(resp.get(){"id"}.getStr(""))
  result.exec = proc(spec: ExecSpec): Result[RunOnceOutcome, string]
      {.gcsafe, raises: [].} =
    let timeoutMs = (if spec.timeoutSec > 0: spec.timeoutSec
                     else: DefaultTimeoutSec) * 1000 + 30_000
    let resp = c.call(execRequestJson(spec), timeoutMs)
    if resp.isErr:
      return err(resp.error)
    ok(RunOnceOutcome(
      exitCode: resp.get(){"exit_code"}.getInt(-1),
      output: resp.get(){"output"}.getStr(""),
      truncated: resp.get(){"truncated"}.getBool(false),
      timedOut: resp.get(){"timed_out"}.getBool(false)))
  result.browserStop = proc(name: string): Result[void, string]
      {.gcsafe, raises: [].} =
    let resp = c.call(%*{"op": "browser_stop", "name": name}, 120_000)
    if resp.isErr:
      return err(resp.error)
    ok()
  result.volumeRemove = proc(name: string): Result[void, string]
      {.gcsafe, raises: [].} =
    let resp = c.call(%*{"op": "volume_remove", "name": name}, 60_000)
    if resp.isErr:
      return err(resp.error)
    ok()
  result.inspect = proc(name: string): Result[bool, string]
      {.gcsafe, raises: [].} =
    let resp = c.call(%*{"op": "inspect", "name": name}, 60_000)
    if resp.isErr:
      return err(resp.error)
    ok(resp.get(){"running"}.getBool(false))

proc newDispatchClient*(socketPath: string): DispatchClient =
  DispatchClient(socketPath: socketPath)
