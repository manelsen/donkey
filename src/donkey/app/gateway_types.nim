## gateway_types — shared types of the HTTP gateway (split from
## app/http_gateway, ported from refactor/god-modules).
##
## Everything a connection needs to be shaped, without the serving logic:
## provider fn types, the response value, limits and GatewayContext.

import std/[options]
import ../core/pipeops
import ../core/types
import ../core/log
import ../core/agent_events
import ../ports/ipc
import ../domain/message
import ../domain/gateway/identity_pure
import ../domain/gateway/dashboard_pure
import ../domain/agent_message
import ./chat_bridge
import ./editor_registry
import ./editor_files
import ./a2a_server

const
  SseHeartbeatIntervalMs* = 5000   ## ms between SSE heartbeat/push cycles
  SseMaxPollCycles* = 60           ## bounded to ~5 minutes at 5s intervals
  MaxConcurrentHttpConnections* = 32
  GatewayMaxHeaderLines* = 64
  GatewayMaxHeaderBytes* = 64 * 1024
  GatewayRequestDeadlineSec* = 15

# ── StatusProvider / LogProvider (same types as ipc_server) ───────────────────

type
  GatewayStatusFn* = proc(): DaemonStatus {.gcsafe, raises: [CatchableError].}
  GatewayLogFn*    = proc(n: int): seq[IpcLogEntry] {.gcsafe, raises: [CatchableError].}
  GatewayEventFn*  = proc(n: int): seq[AgentEvent] {.gcsafe, raises: [CatchableError].}
  GatewayAgentDispatchFn* = proc(msg: InboundMessage) {.gcsafe, raises: [CatchableError].}
    ## Starts one agent turn through the same ingress used by `/api/chat`.

  GatewayResponse* = object
    ## Status + body of a dashboard request, so the socket handler and the
    ## tests exercise the same code.
    status*: int
    contentType*: string
    body*: string

  GatewaySessionsFn* = proc(): seq[SessionDetail] {.gcsafe, raises: [CatchableError].}
    ## Returns every session; paging is applied by `buildSessionsJson`.

  GatewayProvidersFn* = proc(): string {.gcsafe, raises: [CatchableError].}
    ## Returns the provider-health JSON built by `buildProvidersJson`.

  GatewaySessionActionOutcome* = enum
    gsaoAccepted
    gsaoNotFound
    gsaoRevoked

  GatewaySessionActionFn* = proc(rawUserId: string; taskKind: TaskKind;
                                  payload: string): GatewaySessionActionOutcome
                                 {.gcsafe, raises: [CatchableError].}
    ## Performs the one management action. The raw id is the session key, not
    ## an `api:`-prefixed identity; the wiring owns lookup and revocation.

# ── Inbound handler ───────────────────────────────────────────────────────────

type
  GatewayInboundFn* = proc(msg: InboundMessage) {.gcsafe, raises: [CatchableError].}
    ## Callback to handle inbound messages from web UI POST /api/chat.
    ## Called on the event loop that runs the gateway.

type
  GatewayApprovalInputFn* = proc(userId: UserId; text: string): Option[string] {.gcsafe, raises: [].}
    ## The channels' approval handler (`tryHandleApprovalInput`).

  GatewayContext* = ref object
    ## Everything a connection needs; built once by `newGatewayContext`.
    statusFn*:        GatewayStatusFn
    logFn*:           GatewayLogFn
    eventFn*:         GatewayEventFn
    inboundFn*:       GatewayInboundFn
    agentDispatchFn*: GatewayAgentDispatchFn
    sessionsFn*:      GatewaySessionsFn
    providersFn*:     GatewayProvidersFn
    sessionActionFn*: GatewaySessionActionFn
    authorizeFn*:     AuthorizeFn
    chatBridge*:      ChatBridge
    modelName*:       string
    agentTimeoutMs*:  int
    authToken*:       string
    editors*:         EditorRegistry   ## nil = no editor routes (E10.2)
    approvalInput*:   GatewayApprovalInputFn
    editorFiles*:     EditorFileRequests  ## E10.5: answers to requests sent to the editor
    a2a*:             A2aServer        ## nil = no A2A routes (E13.4)
    a2aCard*:         string           ## the agent card, JSON
      ## An approval's button pressed in the editor (E10.4); nil = refused.
    log*:             Logger
