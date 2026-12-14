## The person's computer: pure lifecycle decisions (E27.1, C2/C3).
##
## One persistent container per person, started on first use, stopped
## after it sits idle, bounded by a maximum of running computers — at
## the limit the oldest IDLE computer yields, never one in use (a use
## that finds no idle computer waits). Removing a person removes the
## computer and its volume (C-I7). No I/O here: app/computer_runtime
## executes these decisions through the dispatcher.

import std/[sequtils, strutils]
import ../core/pipeops
import ./dispatch_pure

type
  ComputerState* = enum
    csStopped = "stopped"
    csRunning = "running"

  Computer* = object
    ## What the daemon believes about one person's computer; the
    ## dispatcher's inspect is the truth, this is the plan's input.
    name*:       string
    userId*:     string
    state*:      ComputerState
    lastUsedMs*: int64  ## last tool use; drives the idle sweep
    startedMs*:  int64
    memoryMb*:   int    ## o limite reservado (para a métrica da frota)

  ComputerAction* = enum
    caReuse  ## the person's computer is up: use it as it is
    caStart  ## start it (possibly after stopping `victim`)
    caWait   ## at the limit with nothing idle: queue, never kill

  ComputerPlan* = object
    action*: ComputerAction
    name*:   string  ## the person's container name
    victim*: string  ## the idle computer that yields first ("" = none)

const
  DefaultMaxRunning* = 4
  DefaultIdleTimeoutMs* = 900_000'i64   ## 15 minutos parado
  ComputerDefaultMemoryMb* = 1536       ## teto de memória por computador (E27.3)
  ComputerNamePrefix* = "donkey-pc-"
  ComputerVolumePrefix* = "donkey-vol-"
  ComputerPaddockTarget* = "/paddock"
  ComputerImageDefault* = "alpine:3.20"

func computerContainerName*(userId: string): string =
  ## Deterministic and valid as a container name: the user id reduced to
  ## [a-z0-9-] (each other byte as _XX, like `browserUserKey`), so two
  ## people never collide and no id can smuggle a flag.
  if userId.len == 0:
    return ""
  var slug = ""
  for c in userId:
    if c.isAlphaNumeric and ord(c) < 128:
      slug.add c.toLowerAscii
    else:
      slug.add '_'
      slug.add toHex(ord(c), 2)
  if slug.len == 0:
    return ""
  ComputerNamePrefix & slug

func computerVolumeName*(userId: string): string =
  let name = computerContainerName(userId)
  if name.len == 0:
    return ""
  ComputerVolumePrefix & name[ComputerNamePrefix.len .. ^1]

func planComputerUse*(fleet: openArray[Computer]; userId: string;
                      nowMs: int64; idleTimeoutMs: int64;
                      maxRunning: int): ComputerPlan =
  ## Decide how the person's next tool use gets a computer.
  let name = computerContainerName(userId)
  result.name = name
  for c in fleet:
    if c.userId == userId:
      if c.state == csRunning:
        result.action = caReuse
        return
      break   ## tem máquina, mas parada: subir conta no limite também
  let running = fleet.filterIt(it.state == csRunning)
  if running.len < max(maxRunning, 1):
    result.action = caStart
    return
  ## At the limit: the oldest computer that sat idle for the timeout
  ## yields its slot. One in use (idle for less than the timeout) never
  ## does — the use would be killed mid-work.
  var victim: Computer
  var found = false
  for c in running:
    if nowMs - c.lastUsedMs < idleTimeoutMs:
      continue
    if not found or c.lastUsedMs < victim.lastUsedMs:
      victim = c
      found = true
  if found:
    result.action = caStart
    result.victim = victim.name
  else:
    result.action = caWait

func planIdleStop*(fleet: openArray[Computer]; nowMs: int64;
                   idleTimeoutMs: int64): seq[string] =
  ## Names of running computers idle past the timeout (stopped by the sweep).
  if idleTimeoutMs <= 0:
    return @[]
  for c in fleet:
    if c.state == csRunning and nowMs - c.lastUsedMs >= idleTimeoutMs:
      result.add c.name

func buildVolumeRemoveArgv*(runtimeCmd: string; userId: string): seq[string] =
  ## C-I7: apagar a pessoa apaga o disco dela também — o container sai e o
  ## volume nomeado vai junto (senão a mesma pessoa recriada herdaria dados).
  let volume = computerVolumeName(userId)
  if volume.len == 0:
    return @[]
  @[runtimeCmd, "volume", "rm", "-f", volume]

func planRemoval*(fleet: openArray[Computer]; userId: string): Computer =
  ## The computer (and volume) that goes away with the person (C-I7).
  for c in fleet:
    if c.userId == userId:
      return c
  Computer()

func computerStartSpec*(userId, name, image, paddockDir: string;
                        memoryMb = 1536; cpus = 2; pidsLimit = 256): RunOnceSpec =
  ## The persistent computer's `run` spec: its own named volume, the
  ## paddock mounted READ-ONLY as `/paddock` (the readable view; the
  ## volume is where work persists), hardened like every container.
  var spec = RunOnceSpec(
    name: name,
    image: if image.len > 0: image else: ComputerImageDefault,
    workdir: "/workspace",
    network: true,          ## a person's computer needs the network
    readOnlyRootfs: false,  ## o volume e o /workspace precisam escrever
    memoryMb: memoryMb,
    cpus: cpus,
    pidsLimit: pidsLimit,
    tmpfs: @["/tmp"],
    env: @[("HOME", "/workspace"), ("USER", "donkey"),
           ("DONKEY_USER", userId)],
    cmd: @["sleep", "infinity"])
  if paddockDir.len > 0:
    spec.mounts.add MountSpec(source: paddockDir,
                              target: ComputerPaddockTarget, readOnly: true)
  spec

func buildComputerStartArgv*(runtimeCmd: string;
                             spec: RunOnceSpec): seq[string] =
  ## Detached, named, with the person's volume and extra hardening that a
  ## persistent machine needs (no privileged anything, bounded pids).
  result = @[runtimeCmd, "run", "-d", "--name", spec.name,
    "--cap-drop=ALL",
    "--security-opt=no-new-privileges:true",
    "--pids-limit=" & $spec.pidsLimit,
    "--memory=" & $spec.memoryMb & "m",
    "--memory-swap=" & $spec.memoryMb & "m",
    "--label=donkey.computer=person"]
  if spec.cpus > 0:
    result.add "--cpus=" & $spec.cpus
  result.add(if spec.network: "--network=bridge" else: "--network=none")
  result.add @["--mount", "type=volume,source=" &
    (if spec.name.startsWith(ComputerNamePrefix):
       ComputerVolumePrefix & spec.name[ComputerNamePrefix.len .. ^1]
     else: spec.name & "-vol") & ",target=/workspace"]
  for mount in spec.mounts:
    var arg = "--mount=type=bind,source=" & mount.source &
              ",target=" & mount.target
    if mount.readOnly:
      arg.add ",readonly"
    result.add arg
  for path in spec.tmpfs:
    result.add @["--tmpfs", path & ":rw,noexec,nosuid,size=256m"]
  for (key, value) in spec.env:
    result.add @["-e", key & "=" & value]
  if spec.workdir.len > 0:
    result.add @["--workdir", spec.workdir]
  result.add spec.image
  result.add spec.cmd
