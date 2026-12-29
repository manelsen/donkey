## HTTP transport with a wall-clock deadline for the whole request.
##
## `std/httpclient` times out each read, not the request: connecting and
## reading a chunk-size line are not covered, and a server that sends a byte
## now and then never trips it. A provider or channel call could hold its
## caller forever.
##
## Here every request runs on a small pool of worker threads, each with its
## own Chronos loop, under `wait(deadline)`: when the deadline passes the
## request future is cancelled, which closes its connection. The caller blocks
## as before, but only until the deadline (plus a short grace for the reply):
## it never waits on a request that does not end.
##
## The caller never runs a Chronos loop itself. Callers include code that
## already runs inside the daemon's loop, and a nested `waitFor` there would
## re-enter it.
##
## Not covered by the deadline: name resolution (Chronos resolves with the
## blocking getaddrinfo in the worker). The caller still returns at the
## deadline; the worker is held until the resolver answers.

import std/[locks, monotimes, os, strutils, uri]
import chronos
import chronos/apps/http/httpclient
import chronos/streams/asyncstream
import threading/channels
import ../../core/pipeops
import ../../core/dns
import ../../core/network
import ../../core/security/net_boundary
import ../../infra/[event_queue, fixed, thread_handle]

const
  TransportWorkers* = 8
  TransportQueueDepth = 256
  DefaultDeadlineMs = 60_000
  ReplyGraceMs = 1_000
    ## Past the deadline the worker cancels and replies; the caller waits this
    ## much longer for that reply before giving up on its own.

const BodyTooLargeError* = "response body larger than "
  ## The start of the error for a body over the cap; StdHttpAdapter matches
  ## it (not retried, not a host failure), so both sides use this constant.

const
  BodyBudgetError* = "HTTP response buffer budget exhausted"
  DownloadWriteError* = "could not write HTTP download"
  DefaultMaxBodyBytes* = 64 * 1024 * 1024
  DefaultMaxJsonBytes = 8 * 1024 * 1024
  BufferedBodyBudgetBytes = 80 * 1024 * 1024

type
  TransportRequest* = object
    meth*:          string   ## GET, POST, PUT, PATCH or DELETE
    url*:           string
    body*:          string
    headers*:       seq[(string, string)]
    redirectLimit*: int      ## 0: a 3xx comes back as the response
    proxy*:         string   ## egress proxy URL, tunnelled with CONNECT
    allowlist*:     seq[string]
      ## hosts every hop may reach (empty: any). Checked before each
      ## connection, so a redirect cannot lead outside it.
    deadlineMs*:    int      ## the whole request; <= 0 uses the default
    maxBodyBytes*:  int
      ## the most of a response body that is read; a larger one is refused
      ## before the rest arrives. <= 0 selects a default by content type.
    downloadPath*:  string
      ## A temporary file the caller owns and removes. An interrupted or
      ## failed download can leave partial content in it.

  TransportResponse* = object
    status*:  int
    body*:    string
    headers*: seq[(string, string)]  ## lower-case names

  TransportReply = Result[TransportResponse, string]

  TransportJob = object
    request:   TransportRequest
    expiresAt: int64  ## monotonic nanoseconds; a job dequeued after it is dropped
    reply:     Chan[TransportReply]  ## capacity 1, counted atomically

  WorkerArg = object
    id: int

static:
  doAssert sharesNothing(TransportJob),
    "transport jobs cross to worker threads: plain data only"

proc newJobQueue(): ptr EventQueue[TransportJob] =
  ## In shared memory, never freed: the workers wait on it for the life of
  ## the process. A global value would be destroyed at exit while they wait,
  ## and destroying a condition variable with waiters blocks the exit.
  result = cast[ptr EventQueue[TransportJob]](allocShared0(sizeof(EventQueue[TransportJob])))
  result[] = initEventQueue[TransportJob]("http transport", TransportQueueDepth)

let gJobs = newJobQueue()
var gPoolLock: Lock
var gPoolStarted = false
var gPoolError: FixedText[256]  ## why the pool did not start; not GC memory
var gReservedBodyBytes: int    ## protected by gPoolLock
var gWorkers: array[TransportWorkers, ThreadHandle[WorkerArg]]
initLock(gPoolLock)

type TransportResolveFn* = proc(hostname: string; port: int):
    Result[seq[TransportAddress], string] {.nimcall, gcsafe, raises: [].}
  ## Resolução injetável do transporte. Nimcall de propósito: sem ambiente
  ## de closure, o ponteiro mora em memória compartilhada sem tocar no GC
  ## (a fila de jobs só carrega dados puros pelo mesmo motivo). Nil
  ## (produção) usa `resolveTAddress`; o teste injeta o resolvedor falso
  ## para provar que o endereço conferido é o conectado, sem DNS de verdade.

proc newResolverSlot(): ptr TransportResolveFn =
  ## O resolvedor injetado mora em memória compartilhada, como a fila de
  ## jobs: os workers leem de suas threads, o teste escreve da sua, e o
  ## lock de acesso serializa os dois lados. Nil = resolver do sistema.
  cast[ptr TransportResolveFn](allocShared0(sizeof(TransportResolveFn)))

let gResolverSlot = newResolverSlot()

proc setTransportResolver*(fn: TransportResolveFn) {.gcsafe.} =
  withLock gPoolLock:
    gResolverSlot[] = fn

proc currentResolver(): TransportResolveFn {.gcsafe.} =
  withLock gPoolLock:
    result = gResolverSlot[]

func deadlineOf(request: TransportRequest): int =
  if request.deadlineMs > 0: request.deadlineMs else: DefaultDeadlineMs

func urlOrigin*(url: string): string =
  ## Only scheme, host and optional port are shown in errors: the userinfo,
  ## path, query and fragment often carry credentials (a Telegram bot token
  ## in the path, a Gemini key in the query, a webhook secret in the path),
  ## and error text reaches the logs.
  let schemeEnd = url.find("://")
  if schemeEnd <= 0:
    return "(invalid URL)"
  let scheme = url[0 ..< schemeEnd]
  if scheme[0] notin {'A' .. 'Z', 'a' .. 'z'}:
    return "(invalid URL)"
  for ch in scheme:
    if ch notin {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '+', '-', '.'}:
      return "(invalid URL)"
  let restStart = schemeEnd + 3
  if restStart >= url.len:
    return "(invalid URL)"
  var authorityEnd = url.len
  for i in restStart ..< url.len:
    if url[i] in {'/', '?', '#'}:
      authorityEnd = i
      break
  let authority = url[restStart ..< authorityEnd]
  let at = authority.rfind('@')
  let hostPort = if at >= 0: authority[at + 1 .. ^1] else: authority
  if hostPort.len == 0:
    return "(invalid URL)"
  var host: string
  var portPart = ""
  if hostPort[0] == '[':
    let close = hostPort.find(']')
    if close < 0:
      return "(invalid URL)"
    host = hostPort[0 .. close]
    if close + 1 < hostPort.len:
      if hostPort[close + 1] != ':' or close + 2 >= hostPort.len:
        return "(invalid URL)"
      let port = hostPort[close + 2 .. ^1]
      for ch in port:
        if ch notin {'0' .. '9'}: return "(invalid URL)"
      portPart = ":" & port
  else:
    let colon = hostPort.rfind(':')
    if colon >= 0:
      host = hostPort[0 ..< colon]
      let port = hostPort[colon + 1 .. ^1]
      if port.len > 0:
        for ch in port:
          if ch notin {'0' .. '9'}: return "(invalid URL)"
        portPart = ":" & port
    else:
      host = hostPort
  if host.len == 0:
    return "(invalid URL)"
  if host[0] == '[':
    let inner = host[1 ..< host.len - 1]
    if inner.len == 0 or ':' notin inner:
      return "(invalid URL)"
    for ch in inner:
      if ch notin {'0' .. '9', 'a' .. 'f', 'A' .. 'F', ':', '.'}:
        return "(invalid URL)"
  else:
    for ch in host:
      if ch notin {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '-', '.', '_'}:
        return "(invalid URL)"
  scheme & "://" & host & portPart

func deadlineError(request: TransportRequest): string =
  let ms = request.deadlineOf
  "HTTP request exceeded its deadline of " &
    (if ms mod 1000 == 0: $(ms div 1000) & "s" else: $ms & "ms") &
    " (" & request.meth & " " & urlOrigin(request.url) & ")"

func methodOf(name: string): Result[HttpMethod, string] =
  case name
  of "GET": ok(MethodGet)
  of "POST": ok(MethodPost)
  of "PUT": ok(MethodPut)
  of "PATCH": ok(MethodPatch)
  of "DELETE": ok(MethodDelete)
  of "HEAD": ok(MethodHead)
  else: err("unsupported HTTP method: " & name)

type Hop = object
  ## What one request of a redirect chain sends. Each hop is derived from the
  ## previous one, never from the original request, so a change a redirect
  ## made (a 303 turning a POST into a GET, credentials dropped at another
  ## host) holds for the rest of the chain.
  address: HttpAddress
  meth:    HttpMethod
  body:    string
  headers: seq[(string, string)]

const CredentialHeaders = ["authorization", "cookie", "proxy-authorization"]

func sameHost(a, b: HttpAddress): bool =
  a.hostname == b.hostname and a.port == b.port

func authority(address: HttpAddress): string =
  ## host:port as a URL writes it: an IPv6 host keeps its brackets.
  let host = if ':' in address.hostname: "[" & address.hostname & "]"
             else: address.hostname
  host & ":" & $address.port

proc hopAllowed*(address: HttpAddress; allowlist: seq[string]): bool =
  ## Whether a hop may connect: an allowlist entry names the host alone or
  ## with its port (a test server, a self-hosted API), as StdHttpAdapter
  ## matches the URL's authority. An empty allowlist allows any host.
  allowlist.len == 0 or isHostAllowed(address.hostname, allowlist) or
    isHostAllowed(authority(address), allowlist)

func isDowngrade*(current, target: HttpAddress): bool =
  ## A redirect from https to http would send the next request, its headers
  ## and (for 307/308) its body in cleartext.
  current.scheme == HttpClientScheme.Secure and
    target.scheme == HttpClientScheme.NonSecure

func requestHeaders(headers: seq[(string, string)]): seq[(string, string)] =
  ## The caller's headers without the ones Chronos derives per request.
  for (name, value) in headers:
    if name.toLowerAscii notin ["host", "content-length"]:
      result.add((name, value))

func nextHop*(current: Hop; status: int; target: HttpAddress): Hop =
  ## 307 and 308 repeat the current method and body; 301, 302 and 303 become
  ## a GET without a body (and without its Content-Type), as browsers and
  ## std/httpclient do, except a HEAD, which stays a HEAD. Credentials do not follow to another host, and once
  ## dropped they stay dropped.
  let keepBody = status in [307, 308]
  let crossHost = not sameHost(target, current.address)
  result = Hop(address: target,
               meth: if keepBody or current.meth == MethodHead: current.meth
                     else: MethodGet,
               body: if keepBody: current.body else: "")
  for (name, value) in requestHeaders(current.headers):
    let lower = name.toLowerAscii
    if not keepBody and lower == "content-type": continue
    if crossHost and lower in CredentialHeaders: continue
    result.headers.add((name, value))

proc nowNs(): int64 = getMonoTime().ticks

func isIpLiteralHost(host: string): bool =
  ## Um literal na URL declara o destino por si: não há nome para rebindar.
  if ':' in host:
    return true
  try: parseIpv4(host).isOk
  except ValueError: false

func declaredInternal(address: HttpAddress; allowlist: seq[string]): bool =
  ## Destino interno declarado (decisão do mantenedor, 12/12/2026): a
  ## allowlist do adapter, um IP literal na URL, ou `localhost` — que
  ## declara loopback por definição.
  address.hostname.toLowerAscii == "localhost" or
    isIpLiteralHost(address.hostname) or
    isHostAllowed(address.hostname, allowlist) or
    isHostAllowed(authority(address), allowlist)

proc resolveChecked(address: var HttpAddress;
                      allowlist: seq[string]): Result[void, string] =
  ## Resolve once and check **every** address (the R1 rule): outside a
  ## declared-internal destination, a name resolving to any private
  ## address refuses the whole name, without trying any of them.
  var resolved: seq[TransportAddress]
  let resolver = currentResolver()
  if resolver != nil:
    let lookedUp = resolver(address.hostname, int(address.port))
    if lookedUp.isErr:
      return err("name lookup failed for " & address.hostname & ": " &
                 lookedUp.error)
    resolved = lookedUp.get()
  else:
    try:
      resolved = resolveTAddress(address.hostname, Port(address.port))
    except TransportAddressError as e:
      return err("name lookup failed for " & address.hostname & ": " & e.msg)
  if resolved.len == 0:
    return err("name lookup failed for " & address.hostname &
               ": no addresses")
  if not declaredInternal(address, allowlist):
    for candidate in resolved:
      let ip = candidate.host
      if blockIfPrivate(ip).isErr:
        return err("Network egress BLOCKED: '" & address.hostname &
                   "' resolved to a private address (" & ip & ")")
  address.addresses = resolved
  ok()

proc checkedAddresses*(hostname: string; port: int):
    Result[seq[TransportAddress], string] {.gcsafe.} =
  ## E25.2: resolve-and-check a destination name for the browser egress
  ## proxy — the same rule `readyToConnect` applies to provider traffic
  ## (empty allowlist: only IP literals and `localhost` are self-declared).
  let authorityHost = if ':' in hostname and not hostname.startsWith("["):
                        "[" & hostname & "]"
                      else:
                        hostname
  var address = getHttpAddress("http://" & authorityHost & ":" & $port).valueOr:
    return err("invalid destination: " & $error)
  if address.addresses.len == 0:
    let resolved = resolveChecked(address, @[])
    if resolved.isErr:
      return err(resolved.error)
  ok(address.addresses)

proc readyToConnect(address: var HttpAddress; expiresAt: int64;
                    proxied: bool; request: TransportRequest): Result[void, string] =
  ## Resolves the name before connecting, checks **every** resolved address,
  ## then checks the deadline: the resolver blocks this thread, and no
  ## connection or send may start after the caller was told the request
  ## failed. With an egress proxy the proxy resolves the target. Resolved
  ## addresses keep Chronos from resolving again — o endereço conferido é
  ## o conectado (E14/R1): fora de um destino declarado, um nome que
  ## resolve para endereço privado recusa a requisição inteira, sem
  ## tentar nenhum dos endereços.
  if not proxied and address.addresses.len == 0:
    let resolved = resolveChecked(address, request.allowlist)
    if resolved.isErr:
      return err(resolved.error)
  if nowNs() >= expiresAt:
    return err(deadlineError(request))
  ok()

func responseBodyLimit(request: TransportRequest; contentType: string): int =
  if request.maxBodyBytes > 0:
    return request.maxBodyBytes
  let mime = contentType.split(';', 1)[0].strip.toLowerAscii
  if mime == "application/json" or mime.endsWith("+json"):
    DefaultMaxJsonBytes
  else:
    DefaultMaxBodyBytes

proc reserveBodyBytes(bytes: int): bool =
  withLock gPoolLock:
    if bytes > BufferedBodyBudgetBytes - gReservedBodyBytes:
      return false
    gReservedBodyBytes += bytes
  true

proc releaseBodyBytes(bytes: int) =
  withLock gPoolLock:
    gReservedBodyBytes -= bytes

proc readBody(response: HttpClientResponseRef; limit: int; output: File):
    Future[Result[string, string]] {.async: (raises: [CancelledError, HttpError, AsyncStreamError]).} =
  if response.bodyFlag == HttpClientBodyFlag.NoBody:
    return ok("")
  let knownLength = response.bodyFlag == HttpClientBodyFlag.Sized
  if knownLength and response.contentLength > uint64(limit):
    return err(BodyTooLargeError & $limit & " bytes")
  let reservation =
    if output != nil: 0
    elif knownLength: int(response.contentLength)
    else: limit
  if not reserveBodyBytes(reservation):
    return err(BodyBudgetError)
  defer: releaseBodyBytes(reservation)

  let reader = response.getBodyReader()
  var data = newStringOfCap(if knownLength: reservation else: min(reservation, 16384))
  var received = 0
  var chunk: array[16384, char]
  try:
    while true:
      let remaining = limit - received
      let size = await reader.readOnce(addr chunk[0], min(chunk.len - 1, remaining) + 1)
      if size == 0:
        break
      if size > remaining:
        return err(BodyTooLargeError & $limit & " bytes")
      if output == nil:
        data.setLen(received + size)
        copyMem(addr data[received], addr chunk[0], size)
      else:
        try:
          if output.writeBuffer(addr chunk[0], size) != size:
            return err(DownloadWriteError)
        except IOError:
          return err(DownloadWriteError)
      received += size
  finally:
    await reader.closeWait()
  if knownLength and uint64(received) != response.contentLength:
    return err("HTTP response ended before Content-Length")
  await response.finish()
  return ok(move(data))

proc perform(request: TransportRequest; expiresAt: int64): Future[TransportReply] {.
    async: (raises: [CancelledError]).} =
  let meth = methodOf(request.meth).valueOr:
    return err(error)
  var hop = Hop(meth: meth, body: request.body,
                headers: requestHeaders(request.headers))
  hop.address = getHttpAddress(request.url).valueOr:
    return err("invalid request URL: " & $error)
  var flags: HttpClientFlags = {HttpClientFlag.NoAutomaticRedirect}
  var provider: HttpConnectionProvider = nil
  if request.proxy.len > 0:
    let proxy = getHttpAddress(request.proxy).valueOr:
      return err("invalid proxy URL: " & $error)
    provider = httpConnectProvider(proxy)
  let proxied = provider != nil
  let phase = chronos.milliseconds(max(1, int((expiresAt - nowNs()) div 1_000_000)))
  let session = HttpSessionRef.new(
    flags = flags, maxRedirections = max(request.redirectLimit, 0),
    connectTimeout = phase, headersTimeout = phase, provider = provider)
  var exchange: HttpClientRequestRef = nil
  var response: HttpClientResponseRef = nil
  try:
    var hops = 0
    while true:
      if not hopAllowed(hop.address, request.allowlist):
        return err("Network egress BLOCKED: host '" & hop.address.hostname &
                   "' not in allowlist" & (if hops > 0: " (redirect)" else: ""))
      ? readyToConnect(hop.address, expiresAt, proxied, request)
      exchange = HttpClientRequestRef.new(
        session, hop.address, hop.meth, headers = hop.headers,
        body = hop.body.toOpenArrayByte(0, hop.body.high))
      response = await exchange.send()
      ## Redirects are followed here, up to the limit: send() returns them.
      let location = response.headers.getString("location")
      if response.status notin 300 .. 399 or hops >= request.redirectLimit or
         location.len == 0:
        break
      let target = session.redirect(hop.address, parseUri(location)).valueOr:
        return err("redirect: " & error)
      if isDowngrade(hop.address, target):
        return err("redirect from https to http refused: " & urlOrigin(location))
      hop = nextHop(hop, response.status, target)
      await response.closeWait()
      response = nil
      await exchange.closeWait()
      exchange = nil
      inc hops
    let limit = responseBodyLimit(request, response.headers.getString("content-type"))
    var output: File
    if request.downloadPath.len > 0 and response.status in 200 .. 299:
      if not output.open(request.downloadPath, fmWrite, bufSize = 0):
        return err(DownloadWriteError)
    defer:
      if output != nil:
        output.close()
    let body = ? (await readBody(response, limit, output))
    var reply = TransportResponse(status: response.status, body: body)
    for key, value in response.headers.stringItems():
      reply.headers.add((key, value))
    return ok(reply)
  except HttpError as e:
    return err(e.msg)
  except AsyncStreamError as e:
    return err(e.msg)
  finally:
    if response != nil: await response.closeWait()
    if exchange != nil: await exchange.closeWait()
    await session.closeWait()

proc runJob(job: TransportJob) =
  ## Runs only within what is left of the deadline. A job that waited in the
  ## queue past it is dropped: its caller was already told it failed, and
  ## sending it now (a POST, say) would act after that.
  let leftMs = int((job.expiresAt - nowNs()) div 1_000_000)
  if leftMs <= 0:
    job.reply.send(TransportReply.err(deadlineError(job.request)))
    return
  var reply: TransportReply
  try:
    reply = waitFor perform(job.request, job.expiresAt).wait(chronos.milliseconds(leftMs))
  except AsyncTimeoutError:
    reply = TransportReply.err(deadlineError(job.request))
  except CancelledError as e:
    reply = TransportReply.err("HTTP request cancelled: " & e.msg)
  except CatchableError as e:
    reply = TransportReply.err(e.msg)
  job.reply.send(reply)

proc transportWorker(arg: WorkerArg) {.thread.} =
  while true:
    var job: TransportJob
    gJobs[].waitPop(job)
    runJob(job)

proc ensurePool(): Result[void, string] {.gcsafe.} =
  ## Starts the workers once, from whichever thread asks first.
  withLock gPoolLock:
    if not gPoolStarted and $gPoolError == "":
      var started = 0
      for i in 0 ..< TransportWorkers:
        try:
          gWorkers[i] = spawnThread(transportWorker, WorkerArg(id: i))
          inc started
        except CatchableError as e:
          gPoolError = toFixed[256]("HTTP transport: cannot start workers: " & e.msg)
      if started > 0:
        gPoolStarted = true
        gPoolError = toFixed[256]("")
    if not gPoolStarted:
      return err($gPoolError)
  ok()

proc transportRequest*(request: TransportRequest): Result[TransportResponse, string] {.gcsafe.} =
  ## Performs `request` and returns its response, or an error no later than
  ## its deadline (plus a short grace for the worker's reply).
  ? ensurePool()
  let reply = newChan[TransportReply](1)
  let expiresAt = nowNs() + int64(request.deadlineOf) * 1_000_000
  ## threading's isolate/destroy of a job holding a Chan is not annotated
  ## with what it raises; nothing in the job can raise on destruction.
  {.push warning[Effect]: off.}
  let queued = gJobs[].push(TransportJob(request: request, expiresAt: expiresAt,
                                         reply: reply))
  {.pop.}
  if not queued:
    return err("HTTP transport saturated: " & $TransportQueueDepth & " requests queued")
  ## Monotonic: a wall-clock step back must not stretch the wait.
  let giveUpAt = expiresAt + int64(ReplyGraceMs) * 1_000_000
  while true:
    var received: TransportReply  ## fresh each time: see EventQueue.tryPop
    if reply.tryRecv(received):
      return received
    if nowNs() >= giveUpAt:
      return err(deadlineError(request))
    sleep(5)
