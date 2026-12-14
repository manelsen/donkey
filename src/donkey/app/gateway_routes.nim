## gateway_routes — the dashboard request handlers of the HTTP gateway:
## status/logs/events bodies and the sessions/providers/session-action
## handlers. Socket handling lives in gateway_server; the pure dashboard
## rendering lives in domain/gateway/dashboard_pure.

import std/[json, jsonutils]
import ../core/pipeops
import ../core/agent_events
import ../ports/ipc
import ../domain/gateway/dashboard_pure
import ../domain/gateway/redact_pure
import ../domain/gateway/auth_pure
import ../domain/agent_message
import ./gateway_types

func buildStatusBody*(st: DaemonStatus): string =
  $st.toJson()

func buildLogsBody*(entries: seq[IpcLogEntry]): string =
  var arr = newJArray()
  for e in entries:
    arr.add(e.toJson())
  $arr

func buildAgentEventsBody*(events: seq[AgentEvent]): string =
  var arr = newJArray()
  for e in events:
    arr.add(e.toJson())
  $arr

func dashboardError*(status: int; message: string): GatewayResponse =
  ## Every dashboard error path leaves through `redactForClient`, so an echoed
  ## parser/provider message can never carry `Bearer`, `sk-`, `key=` or
  ## `token=` values to the browser.
  GatewayResponse(status: status, contentType: "application/json",
                  body: $(%*{"error": redactForClient(message)}))

proc handleSessionsRequest*(sessionsFn: GatewaySessionsFn;
                            rawLimit, rawOffset: int): GatewayResponse {.gcsafe.} =
  ## `GET /api/sessions`. The hook returns every row; paging/clamping is pure,
  ## so no query value can turn into a 500.
  if sessionsFn == nil:
    return dashboardError(503, "sessions hook not configured")
  GatewayResponse(status: 200, contentType: "application/json",
                  body: buildSessionsJson(sessionsFn(), rawLimit, rawOffset))

proc handleProvidersRequest*(providersFn: GatewayProvidersFn): GatewayResponse
                            {.gcsafe.} =
  ## `GET /api/providers`. The wiring builds the body with the pure provider
  ## builder, which derives health from availability, cooldowns and metrics.
  if providersFn == nil:
    return dashboardError(503, "providers hook not configured")
  GatewayResponse(status: 200, contentType: "application/json",
                  body: providersFn())

proc handleSessionActionRequest*(actionFn: GatewaySessionActionFn;
                                 rawUserId, body, authHeader,
                                 authToken: string): GatewayResponse {.gcsafe.} =
  ## `POST /api/sessions/{userId}/task`. The raw session key is never passed
  ## through `apiUserId`; auth is checked here as well as in the socket
  ## handler, and a missing hook fails closed. An empty token is a `401` here
  ## like in the socket handler: `/api/*` never runs unauthenticated.
  if authToken.len == 0:
    return dashboardError(401, "api routes require DONKEY_HTTP_TOKEN")
  if not isAuthorized(authHeader, authToken):
    return dashboardError(401, "unauthorized")
  if actionFn == nil:
    return dashboardError(503, "session action hook not configured")
  let parsed = parseSessionAction(body)
  if parsed.isErr:
    return dashboardError(400, parsed.error)
  case actionFn(rawUserId, tkNew, "")
  of gsaoAccepted:
    GatewayResponse(status: 202, contentType: "application/json",
                    body: "{\"status\":\"accepted\"}")
  of gsaoNotFound:
    dashboardError(404, "session not found")
  of gsaoRevoked:
    dashboardError(403, "access revoked")
