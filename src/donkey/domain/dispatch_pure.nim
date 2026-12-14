## Dispatch protocol and argv builders (E26.1, C4).
##
## The daemon never speaks Docker: it sends typed requests to the
## dispatcher (`donkey dispatch`, the only process with the container
## runtime), and the dispatcher builds the argv here — hardening is
## fixed by these builders, so a request cannot inject flags. Names,
## images, mount paths and env keys are validated at parse; unknown
## fields are refused (strict schema).

import std/[json, sequtils, strutils]
import ../core/pipeops
import ./tools/code_pure

type
  MountSpec* = object
    source*:   string
    target*:   string
    readOnly*: bool

  RunOnceSpec* = object
    name*:           string
    image*:          string
    workdir*:        string
    user*:           string
    mounts*:         seq[MountSpec]
    network*:        bool    ## false → --network=none
    readOnlyRootfs*: bool
    memoryMb*:       int     ## 0 → dispatcher default (512)
    cpus*:           int     ## 0 → omit
    pidsLimit*:      int     ## 0 → dispatcher default (128)
    tmpfs*:          seq[string]  ## extra container paths (absolute)
    env*:            seq[(string, string)]
    cmd*:            seq[string]
    timeoutSec*:     int     ## 0 → dispatcher default (120)
    maxOutputBytes*: int     ## 0 → dispatcher default (1 MiB)

  BrowserSpec* = object
    name*:          string
    image*:         string
    hostPort*:      int
    containerPort*: int
    args*:          seq[string]  ## browser argv inside the container
    withProfile*:   bool
    hostGateway*:   bool

  ExecSpec* = object
    ## E27.2: um comando dentro do computador da pessoa (container já de
    ## pé) — o shell persiste no volume entre chamadas.
    name*:           string
    cmd*:            seq[string]
    workdir*:        string
    user*:           string
    timeoutSec*:     int
    maxOutputBytes*: int

  DispatchRequest* = object
    op*:      string  ## run | browser_start | browser_stop | inspect
    run*:     RunOnceSpec
    browser*: BrowserSpec
    exec*:    ExecSpec
    name*:    string  ## browser_stop / inspect target

  RunOnceOutcome* = object
    exitCode*:  int
    output*:    string
    truncated*: bool
    timedOut*:  bool

const
  DefaultMemoryMb* = 512
  DefaultPidsLimit* = 128
  DefaultTimeoutSec* = 120
  DefaultMaxOutputBytes* = 1_048_576

func validName(name: string): bool =
  ## Container names: start alnum, then alnum and ._- — never a flag.
  if name.len == 0 or name.len > 120:
    return false
  if not name[0].isAlphaNumeric:
    return false
  name.allCharsInSet({'a'..'z', 'A'..'Z', '0'..'9', '.', '_', '-'})

func validImage(image: string): bool =
  image.len > 0 and image.len <= 255 and
    not image.anyIt(it in {' ', '\t', '\n'}) and
    not image.startsWith("-")

func validAbsPath(path: string): bool =
  path.len > 1 and path.startsWith("/") and
    not path.contains("//") and not path.split('/').anyIt(it == "..")

func validEnvKey(key: string): bool =
  if key.len == 0 or key.len > 64:
    return false
  if not (key[0].isAlphaAscii or key[0] == '_'):
    return false
  if not key.allCharsInSet({'a'..'z', 'A'..'Z', '0'..'9', '_'}):
    return false
  ## Loader paths can turn the runtime CLI itself into code execution.
  key notin ["LD_PRELOAD", "LD_LIBRARY_PATH", "DYLD_INSERT_LIBRARIES",
             "DYLD_LIBRARY_PATH"]

func checkKeys(node: JsonNode; allowed: openArray[string];
               where: string): Result[void, string] =
  ## Um campo ausente chega como nil: recusa nomeada, nunca SIGSEGV.
  if node.isNil:
    return err("dispatch: missing " & where & " object")
  if node.kind != JObject:
    return err("dispatch: " & where & " must be an object")
  for key, _ in node.pairs:
    if key notin allowed:
      return err("dispatch: unknown field '" & key & "' in " & where)
  ok()

proc parseRunSpec(node: JsonNode): Result[RunOnceSpec, string] =
  ? checkKeys(node, ["name", "image", "workdir", "user", "mounts",
                     "network", "read_only_rootfs", "memory_mb", "cpus",
                     "pids_limit", "tmpfs", "env", "cmd", "timeout_sec",
                     "max_output_bytes"], "run")
  var spec = RunOnceSpec(
    name: node{"name"}.getStr(""),
    image: node{"image"}.getStr(""),
    workdir: node{"workdir"}.getStr(""),
    user: node{"user"}.getStr(""),
    network: node{"network"}.getBool(false),
    readOnlyRootfs: node{"read_only_rootfs"}.getBool(true),
    memoryMb: node{"memory_mb"}.getInt(0),
    cpus: node{"cpus"}.getInt(0),
    pidsLimit: node{"pids_limit"}.getInt(0),
    timeoutSec: node{"timeout_sec"}.getInt(0),
    maxOutputBytes: node{"max_output_bytes"}.getInt(0))
  if not validName(spec.name):
    return err("dispatch: invalid run name")
  if not validImage(spec.image):
    return err("dispatch: invalid image")
  if spec.workdir.len > 0 and not validAbsPath(spec.workdir):
    return err("dispatch: workdir must be absolute")
  let mounts = node{"mounts"}
  if not mounts.isNil:
    if mounts.kind != JArray:
      return err("dispatch: mounts must be an array")
    for m in mounts:
      ? checkKeys(m, ["source", "target", "read_only"], "mount")
      let mount = MountSpec(source: m{"source"}.getStr(""),
                            target: m{"target"}.getStr(""),
                            readOnly: m{"read_only"}.getBool(false))
      if not validAbsPath(mount.source) or not validAbsPath(mount.target):
        return err("dispatch: mount paths must be absolute")
      spec.mounts.add mount
  let tmpfs = node{"tmpfs"}
  if not tmpfs.isNil:
    if tmpfs.kind != JArray:
      return err("dispatch: tmpfs must be an array")
    for t in tmpfs:
      let path = t.getStr("")
      if not validAbsPath(path):
        return err("dispatch: tmpfs paths must be absolute")
      spec.tmpfs.add path
  let env = node{"env"}
  if not env.isNil:
    if env.kind != JObject:
      return err("dispatch: env must be an object")
    for key, value in env.pairs:
      if not validEnvKey(key) or value.kind != JString:
        return err("dispatch: invalid env entry '" & key & "'")
      spec.env.add (key, value.getStr(""))
  let cmd = node{"cmd"}
  if cmd.isNil or cmd.kind != JArray or cmd.len == 0:
    return err("dispatch: cmd must be a non-empty array")
  for c in cmd:
    if c.kind != JString:
      return err("dispatch: cmd entries must be strings")
    spec.cmd.add c.getStr("")
  if spec.memoryMb < 0 or spec.memoryMb > 65_536 or spec.cpus < 0 or
     spec.cpus > 64 or spec.pidsLimit < 0 or spec.pidsLimit > 100_000 or
     spec.timeoutSec < 0 or spec.timeoutSec > 3600 or
     spec.maxOutputBytes < 0 or spec.maxOutputBytes > 64 * 1024 * 1024:
    return err("dispatch: limit out of range")
  ok(spec)

proc parseBrowserSpecNode(node: JsonNode): Result[BrowserSpec, string] =
  ? checkKeys(node, ["name", "image", "host_port", "container_port",
                     "args", "with_profile", "host_gateway"], "browser")
  var spec = BrowserSpec(
    name: node{"name"}.getStr(""),
    image: node{"image"}.getStr(""),
    hostPort: node{"host_port"}.getInt(0),
    containerPort: node{"container_port"}.getInt(0),
    withProfile: node{"with_profile"}.getBool(false),
    hostGateway: node{"host_gateway"}.getBool(false))
  if not validName(spec.name):
    return err("dispatch: invalid browser name")
  if not validImage(spec.image):
    return err("dispatch: invalid image")
  if spec.hostPort notin 1 .. 65535 or spec.containerPort notin 1 .. 65535:
    return err("dispatch: invalid browser port")
  let args = node{"args"}
  if not args.isNil:
    if args.kind != JArray:
      return err("dispatch: browser args must be an array")
    for a in args:
      if a.kind != JString:
        return err("dispatch: browser arg entries must be strings")
      spec.args.add a.getStr("")
  ok(spec)

proc parseExecSpec*(node: JsonNode): Result[ExecSpec, string] =
  ## E27.2: comando dentro do computador. Esquema estrito; o nome é o do
  ## container da pessoa (validado), o comando nunca vira flag.
  ? checkKeys(node, ["name", "cmd", "workdir", "user", "timeout_sec",
                     "max_output_bytes"], "exec")
  var spec = ExecSpec(
    name: node{"name"}.getStr(""),
    workdir: node{"workdir"}.getStr(""),
    user: node{"user"}.getStr(""),
    timeoutSec: node{"timeout_sec"}.getInt(0),
    maxOutputBytes: node{"max_output_bytes"}.getInt(0))
  if not validName(spec.name):
    return err("dispatch: invalid exec target")
  if spec.workdir.len > 0 and not validAbsPath(spec.workdir):
    return err("dispatch: exec workdir must be absolute")
  let cmd = node{"cmd"}
  if cmd.isNil or cmd.kind != JArray or cmd.len == 0:
    return err("dispatch: exec cmd must be a non-empty array")
  for c in cmd:
    if c.kind != JString:
      return err("dispatch: exec cmd entries must be strings")
    spec.cmd.add c.getStr("")
  if spec.timeoutSec < 0 or spec.timeoutSec > 3600 or
     spec.maxOutputBytes < 0 or spec.maxOutputBytes > 64 * 1024 * 1024:
    return err("dispatch: exec limit out of range")
  ok(spec)

func buildExecArgv*(runtimeCmd: string; spec: ExecSpec): seq[string] =
  ## `docker exec` no container da pessoa, sem TTY e sem privilégio extra.
  if not validName(spec.name) or spec.cmd.len == 0:
    return @[]
  result = @[runtimeCmd, "exec", "-i", "--cap-drop=ALL"]
  if spec.user.len > 0:
    result.add @["--user", spec.user]
  if spec.workdir.len > 0:
    result.add @["--workdir", spec.workdir]
  result.add spec.name
  result.add spec.cmd

proc execRequestJson*(spec: ExecSpec): JsonNode =
  var cmd = newJArray()
  for c in spec.cmd:
    cmd.add %c
  %*{"op": "exec", "exec": {"name": spec.name, "cmd": cmd,
                            "workdir": spec.workdir, "user": spec.user,
                            "timeout_sec": spec.timeoutSec,
                            "max_output_bytes": spec.maxOutputBytes}}

proc parseDispatchRequest*(node: JsonNode): Result[DispatchRequest, string] =
  ? checkKeys(node, ["op", "run", "browser", "exec", "name"], "request")
  let op = node{"op"}.getStr("")
  case op
  of "run":
    let run = ? parseRunSpec(node{"run"})
    ok(DispatchRequest(op: op, run: run))
  of "browser_start":
    let browser = ? parseBrowserSpecNode(node{"browser"})
    ok(DispatchRequest(op: op, browser: browser))
  of "exec":
    let execSpec = ? parseExecSpec(node{"exec"})
    ok(DispatchRequest(op: op, exec: execSpec))
  of "computer_start":
    let run = ? parseRunSpec(node{"run"})
    ok(DispatchRequest(op: op, run: run))
  of "volume_remove":
    let name = node{"name"}.getStr("")
    if not validName(name):
      return err("dispatch: invalid volume target")
    ok(DispatchRequest(op: op, name: name))
  of "browser_stop", "inspect":
    let name = node{"name"}.getStr("")
    if not validName(name):
      return err("dispatch: invalid name")
    ok(DispatchRequest(op: op, name: name))
  else:
    err("dispatch: unknown op '" & op & "'")

func effectiveMemoryMb(spec: RunOnceSpec): int =
  if spec.memoryMb > 0: spec.memoryMb else: DefaultMemoryMb

func effectivePidsLimit(spec: RunOnceSpec): int =
  if spec.pidsLimit > 0: spec.pidsLimit else: DefaultPidsLimit

func buildRunOnceArgv*(runtimeCmd: string; spec: RunOnceSpec): seq[string] =
  ## The fixed-hardening `run` argv for a sandbox one-shot (C3): the
  ## spec chooses image/mounts/limits within the validated ranges; the
  ## isolation flags are the dispatcher's, never the request's.
  result = @[runtimeCmd, "run", "--rm", "--name", spec.name]
  if spec.network:
    result.add "--network=bridge"
  else:
    result.add "--network=none"
  if spec.readOnlyRootfs:
    result.add "--read-only"
  result.add @["--tmpfs", "/tmp:rw,noexec,nosuid,size=64m"]
  for path in spec.tmpfs:
    result.add @["--tmpfs", path & ":rw,noexec,nosuid,size=64m"]
  result.add @["--cap-drop=ALL",
    "--security-opt", "no-new-privileges",
    "--pids-limit=" & $effectivePidsLimit(spec),
    "--memory=" & $effectiveMemoryMb(spec) & "m",
    "--memory-swap=" & $effectiveMemoryMb(spec) & "m",
    "--init",
    "--label=donkey.dispatch=run-once"]
  if spec.cpus > 0:
    result.add "--cpus=" & $spec.cpus
  for mount in spec.mounts:
    var arg = "--mount=type=bind,source=" & mount.source &
              ",target=" & mount.target
    if mount.readOnly:
      arg.add ",readonly"
    result.add arg
  for (key, value) in spec.env:
    result.add @["-e", key & "=" & value]
  if spec.user.len > 0:
    result.add @["--user", spec.user]
  if spec.workdir.len > 0:
    result.add @["--workdir", spec.workdir]
  result.add spec.image
  result.add spec.cmd

func buildBrowserArgv*(runtimeCmd: string; spec: BrowserSpec): seq[string] =
  ## Detached browser container argv: loopback publish only, no env
  ## (the image's own), read-only rootfs with tmpfs scratch.
  result = @[runtimeCmd, "run", "-d", "--rm", "--name", spec.name,
    "--publish", "127.0.0.1:" & $spec.hostPort & ":" & $spec.containerPort,
    "--cap-drop=ALL",
    "--security-opt=no-new-privileges:true",
    "--read-only",
    "--tmpfs", "/tmp:rw,noexec,nosuid,size=256m",
    "--label=donkey.dispatch=browser"]
  if spec.withProfile:
    result.add @["--tmpfs", "/profile:rw,noexec,nosuid,size=512m"]
  if spec.hostGateway:
    result.add "--add-host=host.docker.internal:host-gateway"
  result.add spec.image
  result.add spec.args

func buildBrowserStopArgv*(runtimeCmd: string; name: string): seq[string] =
  if not validName(name):
    return @[]
  @[runtimeCmd, "rm", "-f", name]

func buildInspectArgv*(runtimeCmd: string; name: string): seq[string] =
  if not validName(name):
    return @[]
  @[runtimeCmd, "inspect", "-f", "{{.State.Running}}", name]

func codeRunSpec*(image, workspace: string; uid, gid: int;
                   language: CodeLanguage; code, name: string;
                   timeoutSec, maxOutputBytes: int): RunOnceSpec =
  ## E26.2: o pedido de `execute_code` no formato do despachante — o
  ## MESMO endurecimento que o sandbox já pedia (network=none,
  ## read-only, tmpfs em /tmp, limites), agora montado onde o runtime
  ## é chamado. Sem imagem ou sem nome, spec inválida (o parse recusa).
  var spec = RunOnceSpec(
    name: name,
    image: image,
    workdir: "/workspace",
    network: false,
    readOnlyRootfs: true,
    memoryMb: 512,
    cpus: 1,
    pidsLimit: 128,
    timeoutSec: timeoutSec,
    maxOutputBytes: maxOutputBytes,
    mounts: @[MountSpec(source: workspace, target: "/workspace")],
    env: @[("HOME", "/tmp"), ("XDG_CACHE_HOME", "/tmp/.cache"),
           ("PYTHONDONTWRITEBYTECODE", "1"), ("PYTHONUNBUFFERED", "1")],
    cmd: interpreterArgv(language, code))
  if uid >= 0 and gid >= 0:
    spec.user = $uid & ":" & $gid
  spec

proc runOnceRequestJson*(spec: RunOnceSpec): JsonNode =
  var mounts = newJArray()
  for m in spec.mounts:
    mounts.add %*{"source": m.source, "target": m.target,
                  "read_only": m.readOnly}
  var envObj = newJObject()
  for (key, value) in spec.env:
    envObj[key] = %value
  var tmpfs = newJArray()
  for path in spec.tmpfs:
    tmpfs.add %path
  var cmd = newJArray()
  for c in spec.cmd:
    cmd.add %c
  %*{"op": "run",
     "run": {
       "name": spec.name, "image": spec.image,
       "workdir": spec.workdir, "user": spec.user,
       "mounts": mounts, "network": spec.network,
       "read_only_rootfs": spec.readOnlyRootfs,
       "memory_mb": spec.memoryMb, "cpus": spec.cpus,
       "pids_limit": spec.pidsLimit, "tmpfs": tmpfs, "env": envObj,
       "cmd": cmd, "timeout_sec": spec.timeoutSec,
       "max_output_bytes": spec.maxOutputBytes}}

proc computerStartRequestJson*(spec: RunOnceSpec): JsonNode =
  ## O computador da pessoa é um `run -d` nomeado: o mesmo spec validado,
  ## com o argv de start do computer_pure montado no despachante.
  var base = runOnceRequestJson(spec)
  base["op"] = %"computer_start"
  base

proc browserStartRequestJson*(spec: BrowserSpec): JsonNode =
  var args = newJArray()
  for a in spec.args:
    args.add %a
  %*{"op": "browser_start",
     "browser": {
       "name": spec.name, "image": spec.image,
       "host_port": spec.hostPort, "container_port": spec.containerPort,
       "args": args, "with_profile": spec.withProfile,
       "host_gateway": spec.hostGateway}}
