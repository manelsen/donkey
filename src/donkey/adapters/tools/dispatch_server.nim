## The dispatcher process (E26.1, C4): the only donkey process that
## talks to the container runtime. One JSON request per connection on
## a Unix socket; argv is built by the pure builders (hardening fixed
## dispatcher-side), executed directly, and the outcome returned as
## one JSON line. Sequential by design — the sandbox already runs one
## OCI container at a time, and browser starts are short.

import std/[json, os, posix, strtabs, strutils, times]
import chronos
import chronos/transports/stream
import ../../config/environment
import ../../config/loader
import ../../core/app_meta
import ../../core/pipeops
import ../../domain/computer_pure
import ../../domain/dispatch_pure

proc dispatchSocketPath*(env: Environment): string =
  ## E26.1: `DONKEY_DISPATCH_SOCKET` quando definido; senão o padrão
  ## em `{home}/state/dispatch.sock`. Vazio = caminho direto (dev).
  let configured = env.get("DONKEY_DISPATCH_SOCKET").strip
  if configured.len > 0:
    return configured
  let home = resolveHome(env)
  if home.len == 0:
    return ""
  home / "state" / DispatchSockFileName

proc cExit(code: cint) {.importc: "_exit", header: "<unistd.h>", noreturn.} =
    ## Child fallback when execve itself fails (never returns).

const MaxRequestBytes = 1_048_576

proc dispatchProcessEnv(): StringTableRef =
  ## The runtime CLI keeps its client configuration (DOCKER_HOST &c);
  ## instance secrets never ride along.
  result = newStringTable(mode = modeCaseSensitive)
  for name in ["PATH", "HOME", "TMPDIR", "TMP", "TEMP", "LANG", "LC_ALL",
               "USER", "LOGNAME", "DOCKER_HOST", "DOCKER_CONFIG",
               "DOCKER_CERT_PATH", "DOCKER_TLS_VERIFY", "DOCKER_CONTEXT",
               "XDG_RUNTIME_DIR"]:
    let value = inheritedByChild(name)
    if value.len > 0:
      result[name] = value

type CaptureResult = object
  exitCode: int
  output: string
  truncated: bool
  timedOut: bool

proc runCapture(argv: seq[string]; timeoutSec: int;
                maxBytes: int): CaptureResult =
  if argv.len == 0:
    return CaptureResult(exitCode: -1, output: "dispatch: invalid runtime argv")
  ## Run argv via fork/exec with our own pipe (stdout+stderr merged),
  ## drained non-blockingly — bounded by deadline and output cap, no
  ## pipe deadlock, no shell anywhere in the path.
  let exe = if argv[0].startsWith("/"): argv[0] else: findExe(argv[0])
  if exe.len == 0:
    return CaptureResult(exitCode: -1,
                         output: "dispatch: runtime not found: " & argv[0])
  let envTable = dispatchProcessEnv()
  var envStrings: seq[string]
  for key, value in envTable.pairs:
    envStrings.add key & "=" & value
  ## Ponteiros para as seqs DONAS (argv/envStrings vivem neste frame,
  ## inclusive no snapshot pós-fork): converter de slices/temporários
  ## deixava os buffers serem reutilizados (argv corrompido no filho).
  ## argv[0] vai resolvido (absoluto) para o filho.
  var resolvedArgv = argv
  resolvedArgv[0] = exe
  var argvC: seq[cstring]
  for i in 0 ..< resolvedArgv.len:
    argvC.add resolvedArgv[i].cstring
  argvC.add nil
  var envC: seq[cstring]
  for i in 0 ..< envStrings.len:
    envC.add envStrings[i].cstring
  envC.add nil
  discard exe  ## argv[0] já é o executável resolvido
  var fds: array[2, cint]
  if posix.pipe(fds) != 0:
    return CaptureResult(exitCode: -1, output: "dispatch: pipe failed")
  let pid = posix.fork()
  if pid < 0:
    discard posix.close(fds[0])
    discard posix.close(fds[1])
    return CaptureResult(exitCode: -1, output: "dispatch: fork failed")
  if pid == 0:
    discard posix.close(fds[0])
    discard posix.dup2(fds[1], posix.STDOUT_FILENO)
    discard posix.dup2(fds[1], posix.STDERR_FILENO)
    discard posix.close(fds[1])
    discard posix.execve(exe.cstring, cast[cstringArray](addr argvC[0]),
                 cast[cstringArray](addr envC[0]))
    cExit(127)
  discard posix.close(fds[1])
  let readFd = fds[0]
  discard posix.fcntl(readFd, posix.F_SETFL, posix.O_NONBLOCK)
  var output = ""
  var truncated = false
  var buf = newSeq[byte](8192)
  let deadline = epochTime() + float(max(1, timeoutSec))
  var timedOut = false
  var status: cint = 0
  var exited = false
  while true:
    let n = posix.read(readFd, addr buf[0], buf.len)
    if n > 0:
      if output.len < maxBytes:
        let take = min(maxBytes - output.len, n)
        for i in 0 ..< take:
          output.add char(buf[i])
        if n > take:
          truncated = true
      else:
        truncated = true
    let waited = posix.waitpid(pid, status, posix.WNOHANG)
    if waited == pid:
      exited = true
      break
    if epochTime() > deadline:
      timedOut = true
      discard posix.kill(pid, posix.SIGKILL)
      discard posix.waitpid(pid, status, 0)
      exited = true
      break
    sleep(25)
  while true:
    let n = posix.read(readFd, addr buf[0], buf.len)
    if n <= 0:
      break
    if output.len < maxBytes:
      let take = min(maxBytes - output.len, n)
      for i in 0 ..< take:
        output.add char(buf[i])
      if n > take:
        truncated = true
    else:
      truncated = true
  discard posix.close(readFd)
  let code = if timedOut: 124
             elif posix.WIFEXITED(status): posix.WEXITSTATUS(status)
             else: -1
  CaptureResult(exitCode: code, output: output, truncated: truncated,
                timedOut: timedOut)

proc handleRequest(req: DispatchRequest; runtimeCmd: string): JsonNode =
  case req.op
  of "run":
    let spec = req.run
    let res = runCapture(buildRunOnceArgv(runtimeCmd, spec),
                         if spec.timeoutSec > 0: spec.timeoutSec
                         else: DefaultTimeoutSec,
                         if spec.maxOutputBytes > 0: spec.maxOutputBytes
                         else: DefaultMaxOutputBytes)
    %*{"ok": true, "exit_code": res.exitCode, "output": res.output,
       "truncated": res.truncated, "timed_out": res.timedOut}
  of "browser_start":
    let res = runCapture(buildBrowserArgv(runtimeCmd, req.browser), 60,
                         65_536)
    if res.exitCode != 0:
      return %*{"ok": false, "error": res.output.strip}
    let resLines = res.output.strip.splitLines
    %*{"ok": true, "id": if resLines.len > 0: resLines[0] else: ""}
  of "exec":
    let spec = req.exec
    let res = runCapture(buildExecArgv(runtimeCmd, spec),
                         if spec.timeoutSec > 0: spec.timeoutSec
                         else: DefaultTimeoutSec,
                         if spec.maxOutputBytes > 0: spec.maxOutputBytes
                         else: DefaultMaxOutputBytes)
    %*{"ok": true, "exit_code": res.exitCode, "output": res.output,
       "truncated": res.truncated, "timed_out": res.timedOut}
  of "computer_start":
    ## O `run -d` pode puxar a imagem: um minuto é pouco, e um kill
    ## deixaria container órfão fora da frota — prazo generoso.
    let res = runCapture(buildComputerStartArgv(runtimeCmd, req.run), 900,
                         65_536)
    if res.exitCode != 0:
      return %*{"ok": false, "error": res.output.strip}
    let idLines = res.output.strip.splitLines
    %*{"ok": true, "id": if idLines.len > 0: idLines[0] else: ""}
  of "browser_stop":
    let res = runCapture(buildBrowserStopArgv(runtimeCmd, req.name), 30,
                         65_536)
    if res.exitCode != 0:
      return %*{"ok": false, "error": res.output.strip}
    %*{"ok": true}
  of "volume_remove":
    let volume = ComputerVolumePrefix & req.name[ComputerNamePrefix.len .. ^1]
    let res = runCapture(@[runtimeCmd, "volume", "rm", "-f", volume], 60,
                         65_536)
    if res.exitCode != 0 and "no such volume" notin res.output.toLowerAscii:
      return %*{"ok": false, "error": res.output.strip}
    %*{"ok": true}
  of "inspect":
    let res = runCapture(buildInspectArgv(runtimeCmd, req.name), 15,
                         65_536)
    if res.exitCode != 0:
      return %*{"ok": false, "error": res.output.strip}
    %*{"ok": true, "running": res.output.strip == "true"}
  else:
    %*{"ok": false, "error": "dispatch: unknown op"}

proc socketExistsForServe(path: string): bool =
  try:
    discard getFileInfo(path)
    result = true
  except CatchableError:
    result = false

proc handleConn(transport: StreamTransport; runtimeCmd: string) {.async: (raises: []).} =
  ## One JSON request line → one JSON response line. The std/net
  ## AF_UNIX accept path proved broken here (accepted socket sends
  ## returning -1), so the transport is Chronos — the same pattern
  ## as the daemon's IPC server (app/ipc_server).
  try:
    ## Lê até o terminador acumulando com teto: um cliente que mande bytes
    ## sem `\n` é recusado no limite, não bufferizado sem fim.
    var data = ""
    var buf = newSeq[byte](8192)
    while true:
      let n = await transport.readOnce(addr buf[0], buf.len)
      if n <= 0:
        break
      data.add cast[string](buf[0 ..< n])
      if data.len > MaxRequestBytes:
        discard await transport.write($(%*{"ok": false,
          "error": "dispatch: request too large"}) & "\n")
        transport.close()
        return
      if '\n' in data:
        break
    if data.len == 0:
      transport.close()
      return
    if '\n' in data:
      data = data[0 ..< data.find('\n')]
    let parsed = try:
      parseDispatchRequest(parseJson(data))
    except CatchableError as e:
      err(Result[DispatchRequest, string], e.msg)
    let response = if parsed.isErr:
                     %*{"ok": false, "error": parsed.error}
                   else:
                     handleRequest(parsed.get(), runtimeCmd)
    discard await transport.write($response & "\n")
  except CatchableError:
    discard
  transport.close()

proc serveDispatchLoop*(socketPath: string; runtimeCmd: string): int =
  ## The dispatcher's whole life: create the parent dir, clear a
  ## stale socket, serve until killed. Execution inside the handler
  ## is synchronous (fork/exec + bounded wait), so requests are
  ## handled one at a time — the sandbox already serializes OCI runs.
  let parent = parentDir(socketPath)
  if parent.len > 0:
    createDir(parent)
  ## Só remove um socket órfão: um caminho comum (arquivo, diretório)
  ## nunca é apagado por um erro de configuração da env.
  if socketExistsForServe(socketPath):
    var st: Stat
    if posix.stat(socketPath.cstring, st) == 0 and S_ISSOCK(st.st_mode):
      removeFile(socketPath)
    else:
      stderr.writeLine "dispatch: " & socketPath &
                       " exists and is not a socket; refusing to remove it"
      return 1
  proc onConnection(server: StreamServer;
                    transport: StreamTransport) {.async: (raises: []).} =
    await handleConn(transport, runtimeCmd)
  let server = try:
    createStreamServer(initTAddress(socketPath), onConnection)
  except CatchableError as e:
    stderr.writeLine "dispatch: cannot listen on " & socketPath & ": " & e.msg
    return 1
  try:
    server.start()
  except CatchableError as e:
    stderr.writeLine "dispatch: cannot listen on " & socketPath & ": " & e.msg
    return 1
  waitFor server.join()
  0
