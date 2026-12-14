## The dispatcher and the person's computer, as the tools see them
## (E26.2/E27.2). Same pattern as the approval service: one configured
## value per thread, set at daemon start, read by whoever builds a
## NativeCtx. No dispatcher means the development direct path; a
## configured-but-unreachable dispatcher fails closed.

import ../ports/dispatch
import ./computer_runtime

var
  gDispatchPort {.threadvar.}: DispatchPort
  gDispatchConfigured {.threadvar.}: bool
  gComputers {.threadvar.}: ComputerRuntime

proc configureDispatch*(port: DispatchPort) {.gcsafe, raises: [].} =
  gDispatchPort = port
  gDispatchConfigured = true

proc resetDispatch*() {.gcsafe, raises: [].} =
  gDispatchPort = DispatchPort()
  gDispatchConfigured = false
  gComputers = nil

proc dispatchConfigured*(): bool {.gcsafe, raises: [].} =
  gDispatchConfigured

proc currentDispatchPort*(): DispatchPort {.gcsafe, raises: [].} =
  ## The port the tools use: all-nil means "direct path" (development);
  ## a configured port whose socket vanished returns errors (closed).
  gDispatchPort

proc configureComputers*(computers: ComputerRuntime) {.gcsafe, raises: [].} =
  ## E27.2: `DONKEY_COMPUTER_IMAGE` set = each person works inside her
  ## own persistent computer instead of a throwaway container.
  gComputers = computers

proc currentComputers*(): ComputerRuntime {.gcsafe, raises: [].} =
  gComputers
