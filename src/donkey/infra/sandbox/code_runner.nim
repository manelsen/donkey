## code_runner — bounded OCI/WASI execution for the `execute_code` tool.
##
## All I/O lives here. The security decisions and argv construction are in
## `domain/tools/code_pure`; this module only enforces the wall-clock timeout,
## caps the output and cleans up the container.

import ../../config/environment
import std/[atomics, monotimes, os, strtabs, strutils, times]
when defined(posix):
  import std/posix

import chronos
import chronos/asyncproc as asyncproc
import chronos/streams/asyncstream
import nimcrypto/sha2
import ../../core/log
import ../../core/pipeops
import ../../domain/tools/code_pure
import ../../domain/dispatch_pure
import ../../ports/dispatch

type
  CodeRunResult* = object
    output*:        string
    exitCode*:      int
    timedOut*:      bool
    truncated*:     bool
    durationMs*:    int64
    sandbox*:       CodeSandboxKind
    containerName*: string
    image*:         string
    artifactHash*:  string
    artifactBytes*: int64

var codeRunCounter: Atomic[int]
var ociRunActive: Atomic[bool]
## Atomic, not a gcsafe promise: container names must stay unique even if a
## future caller invokes execute_code from more than one OS thread.

proc findExeSafe(name: string): string =
  try:
    findExe(name)
  except CatchableError:
    ""

proc executableAvailable(name: string): bool =
  if name.len == 0:
    return false
  if '/' in name or '\\' in name:
    return fileExists(name)
  findExeSafe(name).len > 0

proc canonicalPath*(path: string): Result[string, string] =
  ## Filesystem I/O stays in infra; the app layer only interprets the Result.
  try:
    ok(expandFilename(path))
  except CatchableError as e:
    err("cannot canonicalize path: " & e.msg)

proc stringSha256*(data: string): string =
  var ctx: sha256
  ctx.init()
  ctx.update(data)
  let digest = ctx.finish()
  for b in digest.data:
    result.add(toHex(int(b), 2).toLowerAscii())

proc fileSha256*(path: string): Result[string, string] =
  ## Hash the artifact that will actually be executed (WASI module bytes).
  ## The size check bounds the daemon's own read to the same cap as the guest.
  try:
    let size = getFileSize(path)
    if size <= 0 or size > CodeMaxWasmBytes:
      return err("wasm module size is invalid: " & path)
    let data = readFile(path)
    ok(stringSha256(data))
  except CatchableError as e:
    err("cannot hash file: " & path & ": " & e.msg)

proc regularFileSize*(path: string): Result[int64, string] =
  try:
    if not fileExists(path):
      return err("file not found: " & path)
    let size = getFileSize(path)
    if size < 0:
      return err("cannot read file size: " & path)
    ok(size)
  except CatchableError as e:
    err("cannot read file size: " & path & ": " & e.msg)

proc killProcessGroup(p: AsyncProcessRef) =
  ## Processes start in their own group. The launcher can exit while a
  ## descendant is still holding the group's pipes open.
  when defined(posix):
    if p.pid > 0:
      discard posix.kill(Pid(-p.pid), SIGKILL)
  discard p.kill()

proc nextContainerName*(): string =
  buildContainerName(getCurrentProcessId().int, epochMs(),
                     codeRunCounter.fetchAdd(1))

proc hardenScratchDir(path: string): bool =
  when defined(posix):
    posix.chmod(path.cstring, posix.Mode(0o700)) == 0
  else:
    true

proc codeProcessEnv(): StringTableRef =
  ## Do not leak provider tokens into the container runtime CLI. Preserve the
  ## Docker client configuration and basic process environment.
  result = newStringTable(mode = modeCaseSensitive)
  for name in ["PATH", "HOME", "TMPDIR", "TMP", "TEMP", "LANG", "LC_ALL",
               "USER", "LOGNAME", "DOCKER_HOST", "DOCKER_CONFIG",
               "DOCKER_CERT_PATH", "DOCKER_TLS_VERIFY", "DOCKER_CONTEXT",
               "XDG_RUNTIME_DIR", "LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH"]:
    let value = inheritedByChild(name)
    if value.len > 0:
      result[name] = value
  when defined(windows):
    for name in ["SystemRoot", "WINDIR", "COMSPEC", "PATHEXT"]:
      let value = inheritedByChild(name)
      if value.len > 0:
        result[name] = value

type ProcessCapture = ref object
  output: string
  truncated: bool

proc waitProcessExit(p: AsyncProcessRef): Future[int] {.async.} =
  ## Chronos waitForExit depends on SIGCHLD on Linux. A daemon worker
  ## can receive that signal, so poll the nonblocking child status instead.
  while true:
    let running = p.running().valueOr:
      raise newException(IOError, "cannot read child process status: " & $error)
    if not running:
      return p.peekExitCode().valueOr:
        raise newException(IOError, "cannot read child exit code: " & $error)
    await sleepAsync(chronos.milliseconds(25))

proc reapProcess(p: AsyncProcessRef): Future[int] {.async.} =
  try:
    return await waitProcessExit(p).wait(chronos.seconds(2))
  except CancelledError:
    raise
  except CatchableError:
    return -1

proc captureAndWait(p: AsyncProcessRef; capture: ProcessCapture; cap: int): Future[int] {.async.} =
  let stream = p.stdoutStream
  while true:
    let remaining = cap - capture.output.len
    let chunk = await stream.read(min(8192, remaining + 1))
    if chunk.len == 0:
      break
    let take = min(remaining, chunk.len)
    for i in 0 ..< take:
      capture.output.add(char(chunk[i]))
    if take < chunk.len:
      capture.truncated = true
      killProcessGroup(p)
      return await reapProcess(p)
  return await waitProcessExit(p)

proc runBoundedProcessAsync*(argv: seq[string]; timeoutSec: int;
                             maxOutputBytes: int; workingDir = "";
                             environment: StringTableRef = nil):
                             Future[Result[CodeRunResult, string]] {.async.} =
  ## Asynchronous variant of the bounded runner. It never blocks the Chronos
  ## loop while the child runs; stdout is read with async I/O, the output cap
  ## is enforced incrementally, and one deadline covers pipe reads and exit.
  if argv.len == 0:
    return err("empty execution argv")
  let seconds = clampCodeTimeoutSec(timeoutSec)
  let cap = clampCodeMaxOutputBytes(maxOutputBytes)

  var p: AsyncProcessRef
  let started = getMonoTime()
  try:
    p = await asyncproc.startProcess(
      argv[0], workingDir = workingDir,
      arguments = argv[1 .. ^1],
      environment = if environment == nil: codeProcessEnv() else: environment,
      options = {AsyncProcessOption.UsePath, AsyncProcessOption.StdErrToStdOut,
                 AsyncProcessOption.ProcessGroup},
      stdoutHandle = AsyncProcess.Pipe)
  except CancelledError:
    raise
  except CatchableError as e:
    return err("cannot start execution: " & e.msg)

  let capture = ProcessCapture()
  var timedOut = false
  var exitCode = -1
  try:
    exitCode = await captureAndWait(p, capture, cap).wait(chronos.seconds(seconds))
  except AsyncTimeoutError:
    timedOut = true
    killProcessGroup(p)
    exitCode = await noCancel(reapProcess(p))
    if exitCode == 0:
      exitCode = 124  ## launcher exited, but a descendant kept the pipe open
  except CancelledError:
    killProcessGroup(p)
    discard await noCancel(reapProcess(p))
    raise
  except CatchableError as e:
    killProcessGroup(p)
    exitCode = await noCancel(reapProcess(p))
    if capture.output.len == 0:
      return err("cannot finish execution: " & e.msg)
  finally:
    await noCancel(p.closeWait())
  let capped = capExecutionOutput(capture.output, cap)
  return ok(CodeRunResult(
    output: capped.text,
    exitCode: exitCode,
    timedOut: timedOut,
    truncated: capture.truncated or capped.truncated,
    durationMs: (getMonoTime() - started).inMilliseconds,
  ))

proc runNamedOciProcess*(argv: seq[string]; name: string; timeoutSec, maxOutputBytes: int;
                         log = newLogger("sandbox")):
                         Future[Result[CodeRunResult, string]] {.async.} =
  ## Reap the runtime CLI and remove the named container on separate deadlines.
  if argv.len == 0 or name.len == 0:
    return err("invalid OCI execution request")
  var idle = false
  if not ociRunActive.compareExchange(idle, true):
    return err("OCI sandbox is busy; try again after the active command finishes")
  defer: ociRunActive.store(false)
  try:
    var executed = await runBoundedProcessAsync(argv, timeoutSec, maxOutputBytes)
    if executed.isOk:
      executed.value.sandbox = cskOci
      executed.value.containerName = name
    return executed
  finally:
    let cleanup = await noCancel(runBoundedProcessAsync(@[argv[0], "rm", "-f", name], 2, 1024))
    if cleanup.isErr:
      log.warn("OCI cleanup could not run container=" & name)
    else:
      let removal = cleanup.get
      let output = removal.output.toLowerAscii()
      if removal.exitCode != 0 and "no such container" notin output and
          "no container with name or id" notin output:
        log.warn("OCI cleanup could not confirm removal container=" & name &
                 " exit=" & $removal.exitCode & " timeout=" & $removal.timedOut)

proc runCodeThroughDispatch*(dispatch: DispatchPort; image, workspace: string;
                             uid, gid: int; language: CodeLanguage;
                             code: string; timeoutSec, maxOutputBytes: int;
                             name: string):
    Result[CodeRunResult, string] {.gcsafe, raises: [].} =
  ## E26.2/C4: o container de `execute_code` roda pelo despachante, que
  ## monta o argv com o endurecimento fixo. Sem despachante disponível
  ## não há caminho direto: falha fechada (o port devolve erro).
  let spec = codeRunSpec(image, workspace, uid, gid, language, code, name,
                         timeoutSec, maxOutputBytes)
  let started = getMonoTime()
  let res = dispatch.runOnce(spec)
  if res.isErr:
    return err(res.error)
  let run = res.get()
  var ran = CodeRunResult(
    output: run.output,
    exitCode: run.exitCode,
    timedOut: run.timedOut,
    truncated: run.truncated,
    durationMs: (getMonoTime() - started).inMilliseconds)
  ran.sandbox = cskOci
  ran.containerName = name
  ran.image = image
  ran.artifactHash = stringSha256(code)
  ran.artifactBytes = int64(code.len)
  if run.exitCode == 125 or
     (run.exitCode != 0 and ociInfrastructureFailure(run.output)):
    return err("container runtime failed: " & formatCodeResult(
      run.output, run.exitCode, run.timedOut, run.truncated))
  ok(ran)

proc runOciCodeAsync*(runtimeCmd, image, workspace: string;
                      uid, gid: int;
                      language: CodeLanguage;
                      code: string;
                      timeoutSec: int;
                      maxOutputBytes: int):
                      Future[Result[CodeRunResult, string]] {.async.} =
  if language == clWasm:
    return err("wasm code requires sandbox.mode='wasm'")
  if not executableAvailable(runtimeCmd):
    return err("container runtime not found: " & runtimeCmd)
  let name = nextContainerName()
  let argv = buildOciCodeArgv(runtimeCmd, image, workspace, uid, gid,
                              language, code, name)
  if argv.len == 0:
    return err("invalid OCI execution request")
  let run = await runNamedOciProcess(argv, name, timeoutSec, maxOutputBytes)
  if run.isErr:
    return err(run.error)
  var res = run.get()
  res.image = image
  res.artifactHash = stringSha256(code)
  res.artifactBytes = int64(code.len)
  if res.exitCode == 125 or
     (res.exitCode != 0 and ociInfrastructureFailure(res.output)):
    return err("container runtime failed: " & formatCodeResult(
      res.output, res.exitCode, res.timedOut, res.truncated))
  ok(res)

proc runWasmCodeAsync*(workspace, wasmPath: string;
                       timeoutSec: int;
                       maxOutputBytes: int):
                       Future[Result[CodeRunResult, string]] {.async.} =
  if workspace.len == 0 or ':' in workspace or '\0' in workspace:
    return err("invalid WASI workspace path")
  let wasmtimeExe = findExeSafe("wasmtime")
  if wasmtimeExe.len == 0:
    return err("wasmtime not found in PATH")
  let name = nextContainerName()
  let scratch = getTempDir() / ("donkey-code-scratch-" & name)
  try:
    createDir(scratch)
  except CatchableError as e:
    return err("cannot create execute_code scratch directory: " & e.msg)
  defer:
    try: removeDir(scratch) except CatchableError: discard
  if not hardenScratchDir(scratch):
    return err("cannot restrict execute_code scratch directory")

  ## Execute a private copy, not the guest-writable workspace file. The copy is
  ## outside every --dir, so the module cannot grow/change after the hash.
  let moduleDir = getTempDir() / ("donkey-code-module-" & name)
  try:
    createDir(moduleDir)
  except CatchableError as e:
    return err("cannot create execute_code module directory: " & e.msg)
  defer:
    try: removeDir(moduleDir) except CatchableError: discard
  if not hardenScratchDir(moduleDir):
    return err("cannot restrict execute_code module directory")
  let moduleCopy = moduleDir / "module.wasm"
  try:
    copyFile(wasmPath, moduleCopy)
  except CatchableError as e:
    return err("cannot copy wasm module: " & e.msg)
  let moduleSize = regularFileSize(moduleCopy).valueOr:
    return err(error)
  if moduleSize <= 0 or moduleSize > CodeMaxWasmBytes:
    return err("wasm module size is invalid")
  let moduleHash = fileSha256(moduleCopy).valueOr:
    return err(error)

  var argv = buildWasmCodeArgv(wasmtimeExe, workspace, moduleCopy, scratch)
  if argv.len == 0:
    return err("invalid WASI execution request")
  ## wasmtime's CLI does not expose a per-run memory cap. util-linux prlimit is
  ## therefore required for WASI: without a host address-space bound, a module
  ## could exhaust host memory before the wall-clock timeout.
  let prlimitExe = findExeSafe("prlimit")
  if prlimitExe.len == 0:
    return err("prlimit is required for WASI execute_code; refusing to run without a host memory bound")
  argv = @[prlimitExe, "--as=10737418240", "--"] & argv
  let run = await runBoundedProcessAsync(argv, timeoutSec, maxOutputBytes)
  if run.isErr:
    return err(run.error)
  var res = run.get()
  res.sandbox = cskWasm
  res.containerName = name
  res.image = "wasmtime"
  res.artifactHash = moduleHash
  res.artifactBytes = moduleSize
  ok(res)

proc executeCodeAsync*(sandbox: CodeSandboxKind;
                       runtimeCmd, image, workspace: string;
                       uid, gid: int;
                       language: CodeLanguage;
                       code, wasmPath: string;
                       timeoutSec: int;
                       maxOutputBytes: int;
                       dispatch: DispatchPort = DispatchPort()):
                       Future[Result[CodeRunResult, string]] {.async.} =
  case sandbox
  of cskOci:
    let effectiveImage =
      if image.len > 0: image
      else: defaultCodeImage(language)
    if effectiveImage.len == 0:
      return err("no container image configured for " & $language)
    if dispatch.runOnce != nil:
      ## E26.2/C4: com o despachante disponível, o container é ele quem
      ## roda (o daemon não fala com o runtime). Despachante inalcançável
      ## devolve erro do port — falha fechada, sem caminho direto.
      return runCodeThroughDispatch(dispatch, effectiveImage, workspace,
                                    uid, gid, language, code, timeoutSec,
                                    maxOutputBytes, nextContainerName())
    return await runOciCodeAsync(runtimeCmd, effectiveImage, workspace, uid,
                                 gid, language, code, timeoutSec,
                                 maxOutputBytes)
  of cskWasm:
    if language != clWasm:
      return err("sandbox.mode='wasm' only supports language='wasm'")
    if wasmPath.len == 0:
      return err("wasm_path is required for language='wasm'")
    return await runWasmCodeAsync(workspace, wasmPath, timeoutSec,
                                  maxOutputBytes)

# Synchronous wrappers keep the existing test/manual API. Production calls the
# Async variants from the Chronos event loop.
proc runBoundedProcess*(argv: seq[string]; timeoutSec: int;
                        maxOutputBytes: int): Result[CodeRunResult, string] =
  waitFor runBoundedProcessAsync(argv, timeoutSec, maxOutputBytes)

proc runOciCode*(runtimeCmd, image, workspace: string;
                 uid, gid: int;
                 language: CodeLanguage;
                 code: string;
                 timeoutSec: int;
                 maxOutputBytes: int): Result[CodeRunResult, string] =
  waitFor runOciCodeAsync(runtimeCmd, image, workspace, uid, gid, language,
                          code, timeoutSec, maxOutputBytes)

proc runWasmCode*(workspace, wasmPath: string;
                  timeoutSec: int;
                  maxOutputBytes: int): Result[CodeRunResult, string] =
  waitFor runWasmCodeAsync(workspace, wasmPath, timeoutSec, maxOutputBytes)

proc executeCode*(sandbox: CodeSandboxKind;
                  runtimeCmd, image, workspace: string;
                  uid, gid: int;
                  language: CodeLanguage;
                  code, wasmPath: string;
                  timeoutSec: int;
                  maxOutputBytes: int): Result[CodeRunResult, string] =
  waitFor executeCodeAsync(sandbox, runtimeCmd, image, workspace, uid, gid,
                           language, code, wasmPath, timeoutSec,
                           maxOutputBytes)
