## Checked egress proxy for the browser (E25.2/C1, R1): the browser's
## traffic exits through here, and every destination name is resolved
## ONCE and checked here (`checkedAddresses` — the address checked is
## the address connected). The browser never resolves names itself, so
## the DNS-rebinding window between check and connect does not exist.
##
## Handles CONNECT (HTTPS tunnels) and absolute-form HTTP requests
## (rewritten to origin-form). Anything resolving to a private address
## (outside a self-declared destination: IP literal or `localhost`)
## is refused with 403 before any connection is made.

import std/[atomics, strutils]
import chronos
import ../../core/pipeops
import ../http/deadline_transport

const
  MaxHeadBytes = 16_384
  MaxProxyConns = 64
  IoTimeout = chronos.seconds(30)

type CheckedProxy* = ref object
  server: StreamServer
  port*: int

func peerAllowed(ip: string): bool =
  ## Loopback, or the Docker bridge range (172.16.0.0/12) a browser
  ## container runs in. Only consulted when the proxy also binds
  ## beyond loopback (container mode via host-gateway).
  if ip == "::1":
    return true
  let parts = ip.split('.')
  if parts.len != 4:
    return false
  try:
    let a = parseInt(parts[0])
    let b = parseInt(parts[1])
    result = a == 127 or (a == 172 and b in 16 .. 31)
  except ValueError:
    result = false

proc readHead(transp: StreamTransport): Future[(string, seq[byte])] {.async.} =
  ## Read until the header terminator (bounded), returning the head and
  ## any body bytes already buffered past it.
  var buf = newSeq[byte](4096)
  var acc: seq[byte]
  while true:
    let text = cast[string](acc)
    let at = text.find("\r\n\r\n")
    if at >= 0:
      return (text[0 ..< at], acc[at + 4 .. ^1])
    let atLf = text.find("\n\n")
    if atLf >= 0:
      return (text[0 ..< atLf], acc[atLf + 2 .. ^1])
    if acc.len > MaxHeadBytes:
      raise newException(ValueError, "proxy head too large")
    let n = await transp.readOnce(addr buf[0], buf.len).wait(IoTimeout)
    if n <= 0:
      raise newException(ValueError, "proxy client closed")
    acc.add buf[0 ..< n]

proc pump(src: StreamTransport; dst: StreamTransport) {.async.} =
  var buf = newSeq[byte](16_384)
  while true:
    let n = await src.readOnce(addr buf[0], buf.len)
    if n <= 0:
      break
    var sent = 0
    while sent < n:
      let w = await dst.write(addr buf[sent], n - sent)
      if w <= 0:
        return
      sent += w

proc splitAuthority(authority: string; defaultPort: int): (string, int) =
  ## host[:port] with bracketed IPv6 support.
  if authority.startsWith("["):
    let close = authority.find(']')
    if close < 0:
      return ("", defaultPort)
    let host = authority[1 ..< close]
    if authority.len > close + 1 and authority[close + 1] == ':':
      try:
        return (host, parseInt(authority[close + 2 .. ^1]))
      except ValueError:
        return ("", defaultPort)
    return (host, defaultPort)
  let colon = authority.rfind(':')
  if colon > 0:
    try:
      return (authority[0 ..< colon], parseInt(authority[colon + 1 .. ^1]))
    except ValueError:
      discard
  (authority, defaultPort)

proc handleClient(client: StreamTransport; bindAll: bool;
                  active: ptr Atomic[int]) {.async.} =
  var upstream: StreamTransport = nil
  defer:
    if upstream != nil:
      upstream.close()
    client.close()
    discard active[].fetchSub(1)
  if bindAll and not peerAllowed(remoteAddress(client).host):
    return
  let (head, leftover) = try:
    await readHead(client)
  except CatchableError as e:
    return
  let lines = head.splitLines
  if lines.len == 0:
    return
  let requestLine = lines[0]
  let parts = requestLine.split(' ')
  if parts.len < 2:
    discard await client.write("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n")
    return
  let methodUpper = parts[0].toUpperAscii
  var host = ""
  var port = 0
  var rewrittenLine = ""
  var isConnect = false
  if methodUpper == "CONNECT":
    isConnect = true
    (host, port) = splitAuthority(parts[1], 443)
  elif parts[1].startsWith("http://") or parts[1].startsWith("https://"):
    var uri = parts[1]
    let scheme = if uri.startsWith("https://"): "https" else: "http"
    uri = uri[len(scheme) + 3 .. ^1]
    let slash = uri.find('/')
    let authority = if slash >= 0: uri[0 ..< slash] else: uri
    let path = if slash >= 0: uri[slash .. ^1] else: "/"
    (host, port) = splitAuthority(authority, if scheme == "https": 443 else: 80)
    rewrittenLine = methodUpper & " " & path & " HTTP/1.1"
  else:
    discard await client.write("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n")
    return
  if host.len == 0 or port <= 0:
    discard await client.write("HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n")
    return
  let addresses = checkedAddresses(host, port).valueOr:
    discard await client.write("HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\n\r\n")
    return
  for candidate in addresses:
    try:
      upstream = await connect(candidate).wait(IoTimeout)
      break
    except CatchableError:
      discard
  if upstream == nil:
    discard await client.write("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n")
    return
  if isConnect:
    discard await client.write("HTTP/1.1 200 Connection Established\r\n\r\n")
    if leftover.len > 0:
      discard await upstream.write(addr leftover[0], leftover.len)
  else:
    var outHead = rewrittenLine & "\r\n"
    for line in lines[1 .. ^1]:
      outHead.add line & "\r\n"
    outHead.add "\r\n"
    discard await upstream.write(outHead)
    if leftover.len > 0:
      discard await upstream.write(addr leftover[0], leftover.len)
  let up = upstream
  asyncSpawn(pump(client, up))
  try:
    await pump(up, client)
  except CatchableError:
    discard

proc startCheckedProxy*(bindAll = false): Result[CheckedProxy, string] =
  ## Start the proxy on an ephemeral loopback port (all interfaces when
  ## `bindAll` — container mode, where peers are source-checked to
  ## loopback/Docker-bridge ranges).
  let active = cast[ptr Atomic[int]](allocShared0(sizeof(Atomic[int])))
  let hostAddr = if bindAll: initTAddress("0.0.0.0", Port(0))
                 else: initTAddress("127.0.0.1", Port(0))
  let server = try:
    createStreamServer(hostAddr,
      proc(server: StreamServer; transp: StreamTransport) {.async.} =
        if active[].load() >= MaxProxyConns:
          transp.close()
          return
        discard active[].fetchAdd(1)
        await handleClient(transp, bindAll, active))
  except CatchableError as e:
    return err("checked proxy start failed: " & e.msg)
  try:
    server.start()
  except CatchableError as e:
    return err("checked proxy listen failed: " & e.msg)
  ok(CheckedProxy(server: server, port: int(localAddress(server).port)))

proc close*(proxy: CheckedProxy) =
  if proxy.server != nil:
    proxy.server.close()
    proxy.server = nil
