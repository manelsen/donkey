## StdHttpAdapter — the HttpPort every adapter uses: allowlist, per-host
## circuit breaker, retries with backoff, 429 and 409 handling. Each attempt
## runs on `deadline_transport` (Chronos + bearssl), which bounds the whole
## request by the adapter timeout: connecting, headers and every body read.
## std/httpclient bounded each read only, so a server that dripped bytes held
## the caller forever.

import std/[httpcore, strutils, os, json, options, tempfiles]
import ../../ports/http
import ../../core/pipeops
import ./circuit_breakers
import ../../core/security/net_boundary
import ../network/dns_resolver
import ./deadline_transport

type StdHttpAdapter* = object
  timeout*: int ## Timeout in seconds.
  maxRetries*: int ## Maximum number of retries.
  allowlist*: seq[string] ## Allowed hosts.
  circuitBreaker*: bool ## Record failures/check the global per-host breaker.
  proxy*: string ## Optional filtering egress proxy URL.
  retryNonIdempotent*: bool ## false → POST/PATCH make a single attempt.
  retryConflict*: bool ## true → a 409 on an idempotent call is retried.
  returnServerError*: bool ## true → once attempts run out, a 5xx response is
                           ## returned as `ok` so the caller can read its body.
  maxResponseBytes*: int   ## the most of a body that is read (0: the transport's default)

proc newStdHttpAdapter*(timeout = 60, maxRetries = 3, allowlist: seq[string] = @[],
                        circuitBreaker = true, proxy = "",
                        retryNonIdempotent = true,
                        retryConflict = false,
                        returnServerError = false,
                        maxResponseBytes = 0): StdHttpAdapter =
  StdHttpAdapter(timeout: timeout, maxRetries: maxRetries, allowlist: allowlist,
                 circuitBreaker: circuitBreaker, proxy: proxy,
                 retryNonIdempotent: retryNonIdempotent,
                 retryConflict: retryConflict,
                 returnServerError: returnServerError,
                 maxResponseBytes: maxResponseBytes)

type RetryKind* = enum
  rkIdempotent
  rkNonIdempotent

func retryKind*(meth: HttpMethod): RetryKind =
  if meth in {HttpPost, HttpPatch}: rkNonIdempotent else: rkIdempotent

func shouldRetryStatus*(status: int; kind: RetryKind;
                        retryConflict: bool): bool =
  ## Behavior derived from hermes-agent (MIT) fix 488a30e879; see
  ## docs/hermes-mining/telegram/CASES.md#tg-020
  ##
  ## A second getUpdates while another poller is active answers 409 Conflict.
  ## The call is idempotent, so it is safe to retry with backoff; a send is
  ## not, and a conflict there means something else is wrong.
  if status >= 500:
    return true
  status == 409 and retryConflict and kind == rkIdempotent

func maxAttempts*(a: StdHttpAdapter; kind: RetryKind): int =
  ## Behavior derived from hermes-agent (MIT) fix 85cefc7a5a; see
  ## docs/hermes-mining/telegram/CASES.md#tg-021
  ##
  ## A POST that timed out may already have been accepted by the server.
  ## Retrying it duplicates the side effect, so channels that send messages
  ## disable retries for non-idempotent methods.
  if not a.retryNonIdempotent and kind == rkNonIdempotent:
    1
  else:
    a.maxRetries

const
  RateLimitDefaultWaitMs* = 5_000
  RateLimitMaxWaitMs*     = 60_000
    ## Longer waits (a global ban can ask for hours) are not slept: the call
    ## fails with the 429 instead of holding its caller.
  RateLimitMinWaitMs      = 100

func secondsToMs(node: JsonNode): Option[int] =
  case node.kind
  of JInt: some(node.getInt * 1000)
  of JFloat: some(int(node.getFloat * 1000))
  else: none(int)

proc rateLimitWaitMs*(resp: HttpResponse): Option[int] =
  ## How long a 429 asks the caller to wait: the `Retry-After` header, else
  ## Telegram's `parameters.retry_after` or Discord's top-level (fractional)
  ## `retry_after`, all in seconds; 5 s without a hint. `none` when the wait
  ## exceeds `RateLimitMaxWaitMs`.
  var waitMs = none(int)
  for (name, value) in resp.headers:
    if name.toLowerAscii == "retry-after":
      try:
        waitMs = some(int(parseFloat(value.strip) * 1000))
      except ValueError:
        discard
      break
  if waitMs.isNone:
    try:
      let j = parseJson(resp.body)
      if j.kind == JObject:
        let params = j.getOrDefault("parameters")
        if params != nil and params.kind == JObject and
            params.hasKey("retry_after"):
          waitMs = secondsToMs(params["retry_after"])
        elif j.hasKey("retry_after"):
          waitMs = secondsToMs(j["retry_after"])
    except JsonParsingError, ValueError:
      discard
  let ms = waitMs.get(RateLimitDefaultWaitMs)
  if ms > RateLimitMaxWaitMs: none(int)
  else: some(max(ms, RateLimitMinWaitMs))

proc requestWithRetry(a: StdHttpAdapter; meth: HttpMethod; url, body: string;
                      headers: seq[HttpHeader];
                      redirectLimit = 5;
                      timeoutSec = 0; downloadPath = ""): Result[HttpResponse, string] {.gcsafe.} =
  # Extract host for circuit breaker and allowlist. A autoridade pode
  # trazer a porta (`127.0.0.1:9000`): a allowlist declara hosts, então a
  # checagem vale para a autoridade inteira e para o nome sem porta — um
  # agente A2A em loopback com porta explícita é o caso que expôs isto.
  # Userinfo (`user:pass@host`) sai antes de tudo: não é host, e deixá-lo
  # faria o nome errado passar na checagem (o destino real é o pós-@).
  let rawAuthority = if url.contains("//"): url.split("//")[1].split("/")[0] else: url
  let host =
    if '@' in rawAuthority: rawAuthority[rawAuthority.rfind('@') + 1 .. ^1]
    else: rawAuthority
  let hostOnly =
    if host.startsWith("["):
      let close = host.find(']')
      if close > 0: host[1 ..< close] else: host
    else:
      host.split(':')[0]

  if a.allowlist.len > 0 and not isHostAllowed(host, a.allowlist) and
     not isHostAllowed(hostOnly, a.allowlist):
    return err("Network egress BLOCKED: host '" & host & "' not in allowlist")

  if a.circuitBreaker and not checkCircuit(host):
    return err("Circuit breaker OPEN for host: " & host)

  var lastError = ""
  ## One decision for the whole call: the loop, the waits and the messages all
  ## use the same budget.
  let attemptLimit = a.maxAttempts(retryKind(meth))
  for attempt in 1 .. attemptLimit:
    let effectiveTimeout = if timeoutSec > 0: timeoutSec else: a.timeout
    let res = transportRequest(TransportRequest(
      meth: $meth, url: url, body: body, headers: headers,
      redirectLimit: redirectLimit, proxy: a.proxy, allowlist: a.allowlist,
      deadlineMs: effectiveTimeout * 1000, maxBodyBytes: a.maxResponseBytes,
      downloadPath: downloadPath,
    )).map(proc(r: TransportResponse): HttpResponse =
      HttpResponse(status: r.status, body: r.body, headers: r.headers))

    if res.isOk:
      let val = res.get()
      # HTTP 429 Too Many Requests: respeita retry-after se presente
      if val.status == 429:
        ## Flood control is not a transport failure: the host answered, so it
        ## closes the breaker (and releases a half-open probe) instead of
        ## leaving it open.
        if a.circuitBreaker:
          recordSuccess(host)
        if attemptLimit <= 1:
          ## The caller handles the penalty itself (per-chat window); hand the
          ## original response over so it can read `parameters.retry_after`.
          return ok(val)
        let wait = rateLimitWaitMs(val)
        lastError = "HTTP 429 (rate limited)"
        if wait.isNone:
          return err("HTTP 429 rate limited for longer than " &
                     $(RateLimitMaxWaitMs div 1000) & " s")
        if attempt < attemptLimit:
          sleep(wait.get)
          continue
        return err("HTTP 429 rate limited after " & $attemptLimit & " attempts. Last error: " & lastError)
      if not shouldRetryStatus(val.status, retryKind(meth), a.retryConflict):
        if a.circuitBreaker:
          recordSuccess(host)
        return ok(val)
      if val.status == 409:
        ## A polling conflict is not a host failure: retry with backoff
        ## without counting it against the circuit breaker.
        lastError = "HTTP 409 (conflict)"
        if attempt < attemptLimit:
          sleep(getBackoffMs(attempt))
          continue
        if a.circuitBreaker:
          recordSuccess(host)      ## the host answered; release the probe
        return err("HTTP 409 conflict after " & $attemptLimit & " attempts")
      lastError = "HTTP " & $val.status
      if a.returnServerError and attempt == attemptLimit:
        ## Still a host failure for the breaker, but the caller gets the
        ## status and body to build its own error.
        if a.circuitBreaker:
          recordFailure(host)
        return ok(val)
    else:
      lastError = res.error
      if res.error.startsWith(BodyTooLargeError) or
          res.error in [BodyBudgetError, DownloadWriteError]:
        ## These limits were reached after the host answered. Release any
        ## half-open probe without retrying the body read.
        if a.circuitBreaker:
          recordSuccess(host)
        return err(res.error)

    if a.circuitBreaker:
      recordFailure(host)
    if attempt < attemptLimit:
      sleep(getBackoffMs(attempt))

  err("HTTP " & $meth & " failed after " & $attemptLimit & " attempts. Last error: " & lastError)

proc get*(a: StdHttpAdapter; url: string;
          headers: seq[HttpHeader] = @[]): Result[HttpResponse, string] {.gcsafe.} =
  a.requestWithRetry(HttpGet, url, "", headers)

func downloadAdapter(a: StdHttpAdapter): StdHttpAdapter =
  result = a
  if result.maxResponseBytes <= 0:
    result.maxResponseBytes = DefaultMaxBodyBytes

proc getDownload*(a: StdHttpAdapter; url: string;
                  headers: seq[HttpHeader]): Result[HttpResponse, string] {.gcsafe.} =
  a.downloadAdapter.get(url, headers)

proc downloadToTemp*(a: StdHttpAdapter; url: string;
                     headers: seq[HttpHeader] = @[]): Result[tuple[path: string, size: int64], string] {.gcsafe.} =
  ## On success the caller owns the temporary file.
  var path = ""
  var handedOff = false
  defer:
    if not handedOff and path.len > 0:
      discard tryRemoveFile(path)
  try:
    let temp = createTempFile("donkey-download-", "")
    path = temp.path
    temp.cfile.close()
    let reply = ? a.downloadAdapter.requestWithRetry(HttpGet, url, "", headers, downloadPath = path)
    if reply.status notin 200 .. 299:
      return err("download failed: HTTP " & $reply.status)
    let size = getFileSize(path)
    handedOff = true
    ok((path: path, size: size))
  except CatchableError:
    err(DownloadWriteError)

proc post*(a: StdHttpAdapter; url, body: string;
           headers: seq[HttpHeader] = @[]): Result[HttpResponse, string] {.gcsafe.} =
  a.requestWithRetry(HttpPost, url, body, headers)

proc postWithTimeout*(a: StdHttpAdapter; url, body: string;
                      headers: seq[HttpHeader] = @[];
                      timeoutSec: int): Result[HttpResponse, string] {.gcsafe.} =
  ## Behavior derived from hermes-agent (MIT) fix 85e673b4a5; see
  ## docs/hermes-mining/telegram/CASES.md#tg-030
  ##
  ## A media upload moves more bytes than a text call; it gets its own
  ## wall-clock deadline instead of the shared text timeout.
  a.requestWithRetry(HttpPost, url, body, headers, timeoutSec = timeoutSec)

proc put*(a: StdHttpAdapter; url, body: string;
          headers: seq[HttpHeader] = @[]): Result[HttpResponse, string] {.gcsafe.} =
  a.requestWithRetry(HttpPut, url, body, headers)

proc patch*(a: StdHttpAdapter; url, body: string;
            headers: seq[HttpHeader] = @[]): Result[HttpResponse, string] {.gcsafe.} =
  a.requestWithRetry(HttpPatch, url, body, headers)

proc delete*(a: StdHttpAdapter; url: string;
             headers: seq[HttpHeader] = @[]): Result[HttpResponse, string] {.gcsafe.} =
  a.requestWithRetry(HttpDelete, url, "", headers)

proc getNoRedirect*(a: StdHttpAdapter; url: string;
                    headers: seq[HttpHeader] = @[]): Result[HttpResponse, string] {.gcsafe.} =
  a.requestWithRetry(HttpGet, url, "", headers, redirectLimit = 0)

proc postNoRedirect*(a: StdHttpAdapter; url, body: string;
                     headers: seq[HttpHeader] = @[]): Result[HttpResponse, string] {.gcsafe.} =
  ## POST without following redirects, so auth headers cannot be forwarded to
  ## a different origin.
  a.requestWithRetry(HttpPost, url, body, headers, redirectLimit = 0)

proc toRuntimePort*(a: StdHttpAdapter): HttpRuntimePort =
  HttpRuntimePort(
    get: proc(url: string; headers: seq[HttpHeader] = @[]): Result[HttpResponse, string] {.gcsafe.} =
      result = a.get(url, headers)
    ,
    post: proc(url, body: string; headers: seq[HttpHeader] = @[]): Result[HttpResponse, string] {.gcsafe.} =
      result = a.post(url, body, headers)
    ,
    put: proc(url, body: string; headers: seq[HttpHeader] = @[]): Result[HttpResponse, string] {.gcsafe.} =
      result = a.put(url, body, headers)
    ,
    patch: proc(url, body: string; headers: seq[HttpHeader] = @[]): Result[HttpResponse, string] {.gcsafe.} =
      result = a.patch(url, body, headers)
    ,
    delete: proc(url: string; headers: seq[HttpHeader] = @[]): Result[HttpResponse, string] {.gcsafe.} =
      result = a.delete(url, headers)
    ,
    getNoRedirect: proc(url: string; headers: seq[HttpHeader] = @[]): Result[HttpResponse, string] {.gcsafe.} =
      result = a.getNoRedirect(url, headers)
    ,
    postNoRedirect: proc(url, body: string; headers: seq[HttpHeader] = @[]): Result[HttpResponse, string] {.gcsafe.} =
      result = a.postNoRedirect(url, body, headers)
    ,
    resolveHost: proc(host: string): Result[string, string] {.gcsafe.} =
      safeResolve(host)
    ,
  )
