## The dispatch port (E26.1, C4): how the daemon asks the dispatcher
## process (the only one with the container runtime) to run things.
## Implementations fail closed: no dispatcher, no containers.

import ../core/pipeops
import ../domain/dispatch_pure

type DispatchPort* = object
  runOnce*:      proc(spec: RunOnceSpec):
                   Result[RunOnceOutcome, string] {.gcsafe, raises: [].}
  browserStart*: proc(spec: BrowserSpec):
                   Result[string, string] {.gcsafe, raises: [].}
  computerStart*: proc(spec: RunOnceSpec):
                   Result[string, string] {.gcsafe, raises: [].}
    ## E27.1: sobe o computador (detached, nomeado, com o volume da pessoa).
  exec*:         proc(spec: ExecSpec):
                   Result[RunOnceOutcome, string] {.gcsafe, raises: [].}
    ## E27.2: um comando dentro do computador já de pé (o shell persiste).
  browserStop*:  proc(name: string):
                   Result[void, string] {.gcsafe, raises: [].}
  volumeRemove*: proc(name: string):
                   Result[void, string] {.gcsafe, raises: [].}
    ## C-I7: o volume nomeado da pessoa sai junto com ela.
  inspect*:      proc(name: string):
                   Result[bool, string] {.gcsafe, raises: [].}

proc unavailableDispatch*(): DispatchPort =
  ## The fail-closed default: an unfilled field (or this whole port,
  ## when no dispatcher is configured) never silently runs locally.
  let fail = proc(): Result[void, string] {.gcsafe, raises: [].} =
    err("dispatch unavailable: no dispatcher configured")
  DispatchPort(
    runOnce: proc(spec: RunOnceSpec): Result[RunOnceOutcome, string]
        {.gcsafe, raises: [].} =
      discard spec
      err("dispatch unavailable: no dispatcher configured"),
    browserStart: proc(spec: BrowserSpec): Result[string, string]
        {.gcsafe, raises: [].} =
      discard spec
      err("dispatch unavailable: no dispatcher configured"),
    computerStart: proc(spec: RunOnceSpec): Result[string, string]
        {.gcsafe, raises: [].} =
      discard spec
      err("dispatch unavailable: no dispatcher configured"),
    exec: proc(spec: ExecSpec): Result[RunOnceOutcome, string]
        {.gcsafe, raises: [].} =
      discard spec
      err("dispatch unavailable: no dispatcher configured"),
    browserStop: proc(name: string): Result[void, string]
        {.gcsafe, raises: [].} =
      discard name
      fail(),
    volumeRemove: proc(name: string): Result[void, string]
        {.gcsafe, raises: [].} =
      discard name
      err("dispatch unavailable: no dispatcher configured"),
    inspect: proc(name: string): Result[bool, string]
        {.gcsafe, raises: [].} =
      discard name
      err("dispatch unavailable: no dispatcher configured"))
