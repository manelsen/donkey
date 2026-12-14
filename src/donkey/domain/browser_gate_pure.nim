## The browser gate (E28.1/C5): a request that changes state at a real
## destination asks the person before it leaves the browser. Pure rules —
## which methods ask, what the standing key is, and the log line that
## the person hears about (C-I6: the effect is told by the gate's
## record, never by the model's account).

import std/[strutils, uri]

type
  GateDecision* = enum
    gdAllow  ## safe method: it never changes anything on the server
    gdAsk    ## it changes state: needs authorization for this origin

  GateOutcome* = enum
    goAllowed = "allowed"
    goAsked   = "asked"
    goBlocked = "blocked"

type
  BrowserGateFn* = proc(verb, url: string): bool {.gcsafe, raises: [].}
    ## true = autorizado; false = barrado (quem monta a closure registra).

  BrowserGateFactory* = proc(userId: string): BrowserGateFn
      {.gcsafe, raises: [].}
    ## Monta o portão de uma pessoa (app/browser_gate).

const
  StateChangingMethods* = ["POST", "PUT", "PATCH", "DELETE"]

  BrowserGateKeyPrefix* = "browser:"
    ## A standing permission key per origin (E21 grants by tool; the gate
    ## uses the same store, keyed by origin).

func isStateChanging*(verb: string): bool =
  verb.strip.toUpperAscii in StateChangingMethods

func gateDecision*(verb: string; url: string): GateDecision =
  ## GET/HEAD/OPTIONS pass; everything that can change server state asks.
  ## An empty destination cannot be authorized, so it asks.
  if url.strip.len == 0:
    return gdAsk
  if isStateChanging(verb):
    gdAsk
  else:
    gdAllow

func originOf*(url: string): string =
  ## scheme://host[:port] — a query, a path or userinfo never reach the
  ## key (and never reach the log). `std/uri` splits the authority
  ## properly, inclusive de uma senha com `/` nela (PR-Agent no #374).
  let value = url.strip
  if value.len == 0:
    return ""
  let parsed = try:
    parseUri(value)
  except CatchableError:
    return ""
  let scheme = parsed.scheme.toLowerAscii
  if scheme notin ["http", "https"]:
    return ""
  let host = parsed.hostname
  if host.len == 0:
    return ""
  let shown = if ':' in host: "[" & host & "]" else: host
  if parsed.port.len > 0:
    scheme & "://" & shown & ":" & parsed.port
  else:
    scheme & "://" & shown

func gateKey*(url: string): string =
  ## The standing-permission key for the destination, or "" when the URL
  ## has no usable origin (it will always ask).
  let origin = originOf(url)
  if origin.len == 0:
    return ""
  BrowserGateKeyPrefix & origin

func gateLogLine*(nowMs: int64; userId, verb, url: string;
                  outcome: GateOutcome; reason: string): string =
  ## One line for `state/gate-log.jsonl`: who, what method, the ORIGIN
  ## (never the query string), the outcome and why.
  let origin = originOf(url)
  let shown = if origin.len > 0: origin else: "(origem desconhecida)"
  $nowMs & " | " & userId & " | " & verb.strip.toUpperAscii & " " & shown &
    " | " & $outcome & " | " & reason.strip.replace("|", "/")
