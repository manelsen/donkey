## The person's computer, executed (E27.1, C2/C3): keeps the fleet's
## belief (`Computer` per person), asks the dispatcher what is really
## running, and applies the pure decisions — start on first use, reuse
## while up, stop idle computers on the sweep, remove with the person
## (C-I7). Everything goes through the dispatcher; no direct runtime.

import std/[sequtils, strutils, times]
import ../core/pipeops
import ../domain/computer_pure
import ../domain/dispatch_pure
import ../ports/dispatch
import ./metrics

type
  ComputerRuntime* = ref object
    dispatch*:    DispatchPort
    idleTimeoutMs*: int64
    maxRunning*:  int
    image*:       string
    fleet*:       seq[Computer]

  ComputerUse* = object
    action*: ComputerAction
    name*:   string

proc newComputerRuntime*(dispatch: DispatchPort; idleTimeoutMs: int64;
                         maxRunning: int; image: string): ComputerRuntime =
  ComputerRuntime(dispatch: dispatch, idleTimeoutMs: idleTimeoutMs,
                  maxRunning: maxRunning, image: image)

func findFor(fleet: seq[Computer]; userId: string): int =
  for i, c in fleet:
    if c.userId == userId:
      return i
  -1

proc refresh(rt: ComputerRuntime; nowMs: int64) {.gcsafe, raises: [].} =
  ## The dispatcher's inspect is the truth: a computer it does not report
  ## as running is stopped here (the container died, or the host rebooted).
  if rt.dispatch.inspect == nil:
    return
  for c in rt.fleet.mitems:
    let running = rt.dispatch.inspect(c.name).valueOr(false)
    c.state = if running: csRunning else: csStopped
  discard nowMs

proc publishFleet(rt: ComputerRuntime) {.gcsafe, raises: [].} =
  ## E27.3: publica o tamanho e a memória reservada da frota de pé.
  var running = 0
  var memoryMb = 0
  for c in rt.fleet:
    if c.state == csRunning:
      inc running
      ## O limite REAL daquela máquina, não um padrão (PR-Agent no #371).
      memoryMb += (if c.memoryMb > 0: c.memoryMb else: ComputerDefaultMemoryMb)
  recordComputerRunning(running)
  recordComputerMemoryMb(memoryMb)

proc ensure*(rt: ComputerRuntime; userId: string; paddockDir: string;
             nowMs: int64): Result[ComputerUse, string] {.gcsafe, raises: [].} =
  ## A pessoa vai trabalhar: sobe o computador dela (cedendo a vaga mais
  ## ociosa quando a frota está cheia) e reusa quando já está de pé.
  rt.refresh(nowMs)
  let plan = planComputerUse(rt.fleet, userId, nowMs, rt.idleTimeoutMs,
                             rt.maxRunning)
  if plan.action == caWait:
    ## E27.3: frota cheia e nada ocioso é um evento contável, não um
    ## erro silencioso.
    recordComputerLimitReached()
    return err("no computer available now: every computer is in use; " &
               "try again shortly")
  if plan.victim.len > 0:
    ## Só uma máquina OCIOSA cede a vaga — nunca uma em uso.
    let stopped = rt.dispatch.browserStop(plan.victim)
    if stopped.isErr:
      return err(stopped.error)
    for c in rt.fleet.mitems:
      if c.name == plan.victim:
        c.state = csStopped
  let index = findFor(rt.fleet, userId)
  if index >= 0 and rt.fleet[index].state == csRunning:
    rt.fleet[index].lastUsedMs = nowMs
    return ok(ComputerUse(action: caReuse, name: plan.name))
  let spec = computerStartSpec(userId, plan.name, rt.image, paddockDir)
  let started = rt.dispatch.computerStart(spec)
  if started.isErr:
    return err(started.error)
  if index >= 0:
    rt.fleet[index].state = csRunning
    rt.fleet[index].lastUsedMs = nowMs
    rt.fleet[index].startedMs = nowMs
    ## Uma máquina que volta carrega o limite com que foi iniciada agora
    ## (PR-Agent no #372: o entry antigo guardava o limite anterior).
    rt.fleet[index].memoryMb = spec.memoryMb
  else:
    rt.fleet.add Computer(name: plan.name, userId: userId, state: csRunning,
                          lastUsedMs: nowMs, startedMs: nowMs,
                          memoryMb: spec.memoryMb)
  rt.publishFleet()
  ok(ComputerUse(action: caStart, name: plan.name))

proc exec*(rt: ComputerRuntime; userId: string; paddockDir: string;
           cmd: seq[string]; nowMs: int64; timeoutSec: int;
           maxOutputBytes: int): Result[RunOnceOutcome, string]
           {.gcsafe, raises: [].} =
  ## E27.2: o comandos do shell rodam DENTRO do computador da pessoa: o
  ## arquivo criado por um `bash` é lido pelo seguinte (o volume persiste)
  ## e ninguém vê os de outra pessoa (containers diferentes).
  let ready = rt.ensure(userId, paddockDir, nowMs)
  if ready.isErr:
    return err(ready.error)
  if ready.get().action == caWait:
    return err("no computer available now: every computer is in use")
  let spec = ExecSpec(name: computerContainerName(userId), cmd: cmd,
                      workdir: "/workspace", user: "1000:1000",
                      timeoutSec: timeoutSec, maxOutputBytes: maxOutputBytes)
  let ran = rt.dispatch.exec(spec)
  ## PR-Agent no #370: um comando que rodou é USO — sem tocar o lastUsedMs
  ## a varredura pararia a máquina no meio de uma sessão de trabalho.
  if ran.isOk:
    for c in rt.fleet.mitems:
      if c.userId == userId:
        c.lastUsedMs = nowMs
  ran

proc sweep*(rt: ComputerRuntime; nowMs: int64): seq[string] {.gcsafe, raises: [].} =
  ## The heartbeat calls this: idle computers go down and free their slots.
  rt.refresh(nowMs)
  result = planIdleStop(rt.fleet, nowMs, rt.idleTimeoutMs)
  for name in result:
    discard rt.dispatch.browserStop(name)
  for c in rt.fleet.mitems:
    if c.name in result:
      c.state = csStopped
  rt.publishFleet()

proc remove*(rt: ComputerRuntime; userId: string;
             nowMs: int64): Result[void, string] {.gcsafe, raises: [].} =
  ## Apagar a pessoa apaga o computador (e o volume) dela (C-I7).
  discard nowMs
  let target = planRemoval(rt.fleet, userId)
  if target.name.len == 0:
    return ok()
  let stopped = rt.dispatch.browserStop(target.name)
  if stopped.isErr:
    return err(stopped.error)
  ## C-I7: o disco vai junto — sem isso, recriar a pessoa herdaria dados.
  let volumeGone = rt.dispatch.volumeRemove(target.name)
  if volumeGone.isErr:
    return err(volumeGone.error)
  rt.fleet.keepItIf(it.userId != userId)
  ## O gauge da frota não pode ficar velho depois de uma remoção.
  rt.publishFleet()
  ok()
