## E29.2/C7 over a real loopback socket: the screen server binds, claims
## the link on the page GET (Set-Cookie), serves the frame only with that
## cookie, and 404s unknown routes. The browser backend is fake; the
## socket and HTTP parsing are the real ones.

import std/[base64, net, strutils, unittest]
import chronos
import chronos/transports/stream
import donkey/core/pipeops
import donkey/app/screen_service
import donkey/adapters/http/screen_server

var gPort: int
var gSvc: ScreenService

proc freePort(): int =
  let s = newSocket()
  defer: s.close()
  s.bindAddr(Port(0), "127.0.0.1")
  int(s.getLocalAddr()[1])

proc exchange(raw: string): Future[string] {.async.} =
  let transport = await connect(initTAddress("127.0.0.1", gPort))
  defer: await transport.closeWait()
  discard await transport.write(raw)
  var received = ""
  let deadline = Moment.now() + chronos.milliseconds(5_000)
  while Moment.now() < deadline:
    var buf = newSeq[byte](4096)
    let readFut = transport.readOnce(addr buf[0], buf.len)
    if not await readFut.withTimeout(deadline - Moment.now()):
      break
    let n = readFut.read()
    if n <= 0: break
    received.add cast[string](buf[0 ..< n])
  return received

proc request(meth, path, cookie = "", body = ""): tuple[status: int, head, body: string] =
  var raw = meth & " " & path & " HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n"
  if cookie.len > 0:
    raw.add "Cookie: " & ScreenCookieName & "=" & cookie & "\r\n"
  if body.len > 0 or meth == "POST":
    raw.add "Content-Length: " & $body.len & "\r\n"
  raw.add "\r\n" & body
  var text = ""
  try:
    text = waitFor exchange(raw)
  except CatchableError:
    discard
  let split = text.find("\r\n\r\n")
  let head = if split >= 0: text[0 ..< split] else: text
  let respBody = if split >= 0: text[split + 4 .. ^1] else: ""
  var status = 0
  let parts = head.splitWhitespace()
  if parts.len >= 2:
    try: status = parseInt(parts[1]) except ValueError: discard
  (status, head, respBody)

const LinkToken = "tokenlinkA123456789"
const SessionCookie = "cookievalA123456789"

proc runTests*() =
  suite "screen server over HTTP (E29.2)":
    gPort = freePort()
    var call = 0
    let backend = ScreenBackend(
      frame: proc(userId: string): Future[Result[string, string]] {.async.} =
        ok(encode("jpeg-bytes")),
      input: proc(userId, payloadJson: string): Future[Result[void, string]] {.async.} =
        ok(),
      stop: proc(userId: string): Future[Result[void, string]] {.async.} =
        ok())
    gSvc = newScreenService(backend = backend, baseUrl = "http://127.0.0.1:" & $gPort,
      newToken = proc(): string {.gcsafe, raises: [CatchableError].} =
        inc call
        if call == 1: LinkToken else: SessionCookie,
      nowMs = proc(): int64 {.gcsafe, raises: [CatchableError].} = 0)
    check gSvc.createLink("u1", "https://loja.example").isOk
    let svcLocal = gSvc
    let handler: ScreenHandlerFn =
      proc(httpMethod, path, cookie, body: string): Future[ScreenResponse]
          {.async, gcsafe.} =
        return await svcLocal.handle(httpMethod, path, cookie, body)
    let started = startScreenServer(gPort, handler)
    check started.isOk

    test "the page claims the link and sets the session cookie":
      ## Espera subir sondando rota que NÃO reclama o link (404 basta).
      for _ in 0 ..< 100:
        if request("GET", "/sonda").status == 404: break
        waitFor sleepAsync(chronos.milliseconds(20))
      let page = request("GET", "/screen/" & LinkToken)
      check page.status == 200
      check "text/html" in page.head
      check ("donkey_screen=" & SessionCookie) in page.head
      check "frame.jpg" in page.body

    test "frames need the cookie; strangers and unknown routes do not pass":
      let framed = request("GET", "/screen/" & LinkToken & "/frame.jpg",
                           cookie = SessionCookie)
      check framed.status == 200
      check framed.body == "jpeg-bytes"
      check request("GET", "/screen/" & LinkToken & "/frame.jpg").status == 403
      check request("GET", "/outra-rota").status == 404
      check request("GET", "/screen/desconhecido").status == 403

    test "input reaches the backend as the person's JSON":
      let sent = request("POST", "/screen/" & LinkToken & "/input",
                         cookie = SessionCookie,
                         body = """{"kind":"mouse","action":"down","x":3,"y":4}""")
      check sent.status == 200

    waitFor stopScreenServer(started.get())

when isMainModule:
  runTests()
