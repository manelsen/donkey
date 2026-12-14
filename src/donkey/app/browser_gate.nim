## The browser gate at runtime (E28.1/E28.2): decides a paused request
## through the standing permissions (`browser:<origem>`) and writes the
## effect to the person's gate log (C-I6). The adapter calls this on each
## state-changing request; the decision is synchronous on purpose — the
## CDP loop must answer promptly.

import std/[os, strutils, times]
import ../core/log
import ../core/pipeops
import ../core/security/approval
import ../domain/browser_gate_pure
import ../ports/approval
import ./approval_runtime
import ../ports/fs

const GateLogFile* = "gate-log.jsonl"
const GateLogDir* = "state"

type
  BrowserGate* = ref object
    fs:        FsRuntimePort
    paddockDir: string
    userId:    string
    standing:  StandingApprovalPort
    log*:      Logger

  GateVerdict* = object
    decision*: GateDecision
    outcome*:  GateOutcome
    reason*:   string

proc newBrowserGate*(fs: FsRuntimePort; paddockDir: string; userId: string;
                     standing: StandingApprovalPort;
                     log: Logger): BrowserGate =
  BrowserGate(fs: fs, paddockDir: paddockDir, userId: userId,
              standing: standing, log: log)

proc record(gate: BrowserGate; verb, url: string; outcome: GateOutcome;
            reason: string) {.gcsafe, raises: [].} =
  ## Uma linha por tentativa no registro da pessoa (C-I6).
  let dir = gate.paddockDir / GateLogDir
  discard gate.fs.createDir(dir)
  let line = gateLogLine(int64(epochTime() * 1000), gate.userId, verb, url,
                         outcome, reason)
  let appended = gate.fs.appendFile(dir / GateLogFile, line & "\n")
  if appended.isErr:
    gate.log.warn("gate log: " & appended.error)

proc evaluate*(gate: BrowserGate; verb, url: string): GateVerdict
    {.gcsafe, raises: [].} =
  ## Autoriza ou barra um pedido que muda estado. Uma permissão
  ## permanente/prazo para a ORIGEM (chave `browser:<origem>`) libera;
  ## sem ela, o pedido é barrado e registrado como "asked" — a pessoa
  ## concede por `/permissoes`/aprovação, que é o caminho que preenche
  ## essa chave.
  result.decision = gateDecision(verb, url)
  if result.decision == gdAllow:
    result.outcome = goAllowed
    return
  let key = gateKey(url)
  if key.len > 0 and gate.standing.hasStanding and
     gate.standing.has(gate.userId, key):
    result.outcome = goAllowed
    result.reason = "autorização permanente para a origem"
    gate.record(verb, url, goAllowed, result.reason)
    return
  result.outcome = goBlocked
  result.reason = "sem autorização para a origem"
  gate.record(verb, url, goAsked, result.reason)

proc gateFactory*(fs: FsRuntimePort; paddockBase: string;
                  log: Logger): BrowserGateFactory {.gcsafe, raises: [].} =
  ## E28.1: a fábrica que o runtime do navegador usa para montar o portão
  ## de cada pessoa. As autorizações são lidas do serviço corrente no
  ## MOMENTO do uso (o serviço é configurado depois do navegador no boot).
  result = proc(userId: string): BrowserGateFn {.gcsafe, raises: [].} =
    let gate = newBrowserGate(fs, paddockBase / userId, userId,
                              standingApprovals(currentApprovalService()),
                              log)
    let g = gate
    proc(verb: string; url: string): bool {.gcsafe, raises: [].} =
      let verdict = g.evaluate(verb, url)
      verdict.outcome == goAllowed
