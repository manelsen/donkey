## HTTP gateway — embedded HTTP/1.1 server for browser/UI clients.
##
## Runs on the Chronos event loop of the thread that starts it (the daemon's
## main loop): no worker threads, no shared state, no global callbacks. The
## providers below are captured by the connection handler, and every wait
## (request reads, agent turns, event streams) is an `await`, so one slow
## client never holds up the others.
## Port: DONKEY_HTTP_PORT env var, default 8080.
##
## Endpoints:
##   GET /             → 200 OK, plain-text info (public health probe)
##   GET /health       → 200 OK, plain-text "ok" (public health probe)
##   GET /api/status   → DaemonStatus JSON
##   GET /api/logs     → recent log entries JSON (?n=N, default 50)
##   GET /api/events    → SSE stream of log events (long-lived connection)
##   POST /api/chat     → receive inbound message from web UI (bidirectional SSE)
##
## CORS: Access-Control-Allow-Origin: * for local browser access.
##
## Auth: `GET /`, `/health` and `/dashboard` are public (liveness probes plus a
## data-free shell that asks for the Bearer token and keeps it in
## sessionStorage). Every `/api/*` route, including `/api/sessions` and
## `/api/providers`, requires `Authorization: Bearer <DONKEY_HTTP_TOKEN>` even on
## loopback and even for `OPTIONS`: there is no unauthenticated mode for the
## data routes, so a gateway started without a token answers `401` there and the
## shell is the only thing left open. The `/v1/*` agent routes keep their
## historical local-only behaviour for an empty token; the agent itself already
## refuses to run without one.
##
## The token authenticates the client against the instance, never a user: the
## `user` field of a request is caller-asserted, so any token holder may act as
## any `api:<name>`. Per-user authentication is an explicit PRD non-goal and is
## pinned by `tests/app/t_http_gateway.nim` so the limitation stays deliberate.

import std/[json, options, os, strutils, times]
import chronos

## Implementation split (ported from refactor/god-modules): types in
## gateway_types, dashboard handlers in gateway_routes, serving in
## gateway_server. This module is the facade: every public name keeps its
## `app/http_gateway` path.

import ./gateway_types
import ./gateway_routes
import ./gateway_server
import ../domain/gateway/auth_pure
import ../domain/gateway/routing_pure
import ../domain/gateway/dashboard_html

export gateway_types, gateway_routes, gateway_server,
       auth_pure, routing_pure, dashboard_html
