## The screen's socket side (E29.2/C7): a small Chronos HTTP server on the
## daemon loop that hands each request to `app/screen_service.handle`.
## Requests are bounded (deadline, header and body caps); responses are
## the service's, verbatim. Frames and input cross here — nowhere near
## the conversation history.

import std/[strutils]
import chronos
import chronos/transports/stream
import ../../core/log
import ../../core/pipeops
import ../../ports/gateway_connection
import ../../app/screen_service
import ./gateway_server

export screen_service

type
  ScreenServer* = ref object
    server: StreamServer
    port*:  int

  ScreenHandlerFn* = proc(httpMethod, path, cookie, body: string):
      Future[ScreenResponse] {.gcsafe, raises: [CatchableError].}

const
  ScreenReadDeadlineMs = 10_000
  MaxScreenBodyBytes = 65_536
  MaxScreenHeaders = 64

proc reasonPhrase(status: int): string =
  case status
  of 200: "OK"
  of 204: "No Content"
  of 400: "Bad Request"
  of 403: "Forbidden"
  of 404: "Not Found"
  of 413: "Payload Too Large"
  of 502: "Bad Gateway"
  else: "Internal Server Error"

proc cookieValue(headerValue, name: string): string =
  ## The value of one cookie in a Cookie header ("" when absent).
  for part in headerValue.split(';'):
    let kv = part.strip().split('=', 1)
    if kv.len == 2 and kv[0].strip() == name:
      return kv[1].strip()
  ""

proc serveScreenConnection(conn: GatewayConnection; handler: ScreenHandlerFn)
    {.async: (raises: []).} =
  ## One request, one response, then the server closes the connection.
  let deadline = Moment.now() + milliseconds(ScreenReadDeadlineMs)
  proc respond(status: int; contentType, body, setCookie: string)
      {.async: (raises: []).} =
    var head = "HTTP/1.1 " & $status & " " & reasonPhrase(status) & "\r\n" &
               "Content-Type: " & contentType & "\r\n" &
               "Content-Length: " & $body.len & "\r\n"
    if setCookie.len > 0:
      head.add "Set-Cookie: " & setCookie & "\r\n"
    head.add "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
    discard await conn.write(head & body)

  let requestLine = await conn.readLine(8192, deadline)
  if requestLine.isErr:
    return
  let words = requestLine.get().strip().splitWhitespace()
  if words.len < 2:
    await respond(400, "text/plain; charset=utf-8", "pedido inválido", "")
    return
  let httpMethod = words[0]
  let path = words[1]

  var cookieHeader = ""
  var contentLength = 0
  var headerCount = 0
  while true:
    let line = await conn.readLine(8192, deadline)
    if line.isErr:
      return
    let text = line.get().strip()
    if text.len == 0:
      break
    inc headerCount
    if headerCount > MaxScreenHeaders:
      await respond(413, "text/plain; charset=utf-8", "cabeçalhos demais", "")
      return
    let kv = text.split(':', 1)
    if kv.len == 2:
      let name = kv[0].strip().toLowerAscii
      let value = kv[1].strip()
      if name == "cookie":
        cookieHeader = cookieHeader & "; " & value
      elif name == "content-length":
        try:
          contentLength = parseInt(value)
        except ValueError:
          contentLength = 0
  if contentLength < 0 or contentLength > MaxScreenBodyBytes:
    await respond(413, "text/plain; charset=utf-8", "corpo grande demais", "")
    return

  var body = ""
  while body.len < contentLength and not conn.atEof():
    let chunk = await conn.readSome(contentLength - body.len, deadline)
    if chunk.isErr or chunk.get().len == 0:
      break
    body.add chunk.get()

  let cookie = cookieValue(cookieHeader, ScreenCookieName)
  let resp = try:
    await handler(httpMethod, path, cookie, body)
  except CatchableError:
    ScreenResponse(status: 500, contentType: "text/plain; charset=utf-8",
                   body: "erro interno")
  await respond(resp.status, resp.contentType, resp.body, resp.setCookie)

proc startScreenServer*(port: int; handler: ScreenHandlerFn;
                        bindAddr = "127.0.0.1";
                        log: Logger = newLogger("screen_server")):
    Result[ScreenServer, string] =
  ## Binds and starts on the calling thread's Chronos loop.
  proc onConnection(server: StreamServer; client: StreamTransport)
      {.async: (raises: []).} =
    try:
      await serveScreenConnection(streamConnection(client), handler)
    finally:
      await client.closeWait()

  let address = gatewayBindAddress(bindAddr, port).valueOr:
    let msg = "screen_server: bind " & bindAddr & ":" & $port & " failed — " & error
    log.error(msg)
    return err(msg)
  try:
    let server = createStreamServer(address, onConnection, {ServerFlags.ReuseAddr})
    server.start()
    ok(ScreenServer(server: server, port: port))
  except CatchableError as e:
    let msg = "screen_server: bind " & bindAddr & ":" & $port & " failed — " & e.msg
    log.error(msg)
    err(msg)

proc stopScreenServer*(screen: ScreenServer) {.async: (raises: []).} =
  ## Stops accepting and closes the listening socket.
  if screen == nil or screen.server == nil:
    return
  try:
    screen.server.stop()
  except CatchableError:
    discard
  await screen.server.closeWait()
