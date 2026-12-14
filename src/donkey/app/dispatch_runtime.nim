## The dispatcher handle the turn's tools reach (E26.2/C4). Same pattern
## as the approval service (app/approval_runtime): one configured value
## per thread, set at daemon start from `DONKEY_DISPATCH_SOCKET`, read by
## whoever builds a NativeCtx. Unset (all-nil port) means the direct
## path of a development run; a configured-but-unreachable dispatcher
## fails closed (the client returns errors, never a silent fallback).

import ../ports/dispatch

var gDispatchPort {.threadvar.}: DispatchPort
var gDispatchConfigured {.threadvar.}: bool

proc configureDispatch*(port: DispatchPort) {.gcsafe, raises: [].} =
  gDispatchPort = port
  gDispatchConfigured = true

proc resetDispatch*() {.gcsafe, raises: [].} =
  gDispatchPort = DispatchPort()
  gDispatchConfigured = false

proc dispatchConfigured*(): bool {.gcsafe, raises: [].} =
  gDispatchConfigured

proc currentDispatchPort*(): DispatchPort {.gcsafe, raises: [].} =
  ## The port the tools use: all-nil means "direct path" (development);
  ## a configured port whose socket vanished returns errors (closed).
  gDispatchPort
