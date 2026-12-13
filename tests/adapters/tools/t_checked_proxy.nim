## E25.2: o proxy de saída conferida do navegador. O resolvedor falso
## (nimcall, modo em Atomic) aponta todo nome para o servidor eco local:
## sem declaração interna, um nome que resolve para endereço privado é
## recusado antes de conectar (rebinding fechado — o eco nunca vê a
## conexão); `localhost` declara loopback e tunela.

import std/[atomics, strutils, unittest]
import chronos
import donkey/adapters/http/deadline_transport
import donkey/adapters/tools/checked_proxy

var gMode {.global.}: Atomic[int]
var gEchoConns {.global.}: Atomic[int]
var gEchoHead {.global.}: string
var gEchoPort {.global.}: Atomic[int]

proc fakeResolve(hostname: string; port: int):
    Result[seq[TransportAddress], string] {.nimcall, gcsafe, raises: [].} =
  try:
    case gMode.load()
    of 2: ok(@[initTAddress("8.8.8.8", Port(port)),
               initTAddress("127.0.0.1", Port(port))])
    else: ok(@[initTAddress("127.0.0.1", Port(port))])
  except TransportAddressError as e: err(e.msg)

proc echoHandler(server: StreamServer; transp: StreamTransport) {.async.} =
  {.cast(gcsafe).}:
    discard gEchoConns.fetchAdd(1)
  var buf = newSeq[byte](4096)
  while true:
    let n = await transp.readOnce(addr buf[0], buf.len)
    if n <= 0:
      break
    {.cast(gcsafe).}:
      if gEchoHead.len == 0:
        gEchoHead = cast[string](buf[0 ..< n])
    discard await transp.write(addr buf[0], n)

proc readHeadStr(transp: StreamTransport): Future[string] {.async.} =
  var buf = newSeq[byte](4096)
  var acc = ""
  while "\r\n\r\n" notin acc:
    let n = await transp.readOnce(addr buf[0], buf.len).wait(chronos.seconds(5))
    if n <= 0:
      break
    acc.add cast[string](buf[0 ..< n])
  acc

proc runAsync(): Future[void] {.async: (raises: [Exception]).} =
  # Servidor eco em loopback, porta efêmera.
  let echoServer = createStreamServer(
    initTAddress("127.0.0.1", Port(0)),
    proc(server: StreamServer; transp: StreamTransport) {.async.} =
      await echoHandler(server, transp))
  echoServer.start()
  let echoPort = int(localAddress(echoServer).port)
  gEchoPort.store(echoPort)
  let proxy = startCheckedProxy(bindAll = false).get()
  let proxyAddr = initTAddress("127.0.0.1", Port(proxy.port))

  proc connectToProxy(): Future[StreamTransport] {.async.} =
    await connect(proxyAddr)

  block:  # rebinding recusado antes de conectar
    gMode.store(1)
    discard gEchoConns.fetchSub(gEchoConns.load())
    let client = await connectToProxy()
    discard await client.write("CONNECT example.test:443 HTTP/1.1\r\nHost: example.test:443\r\n\r\n")
    let head = await readHeadStr(client)
    check "403" in head
    check gEchoConns.load() == 0
    client.close()

  block:  # misto público+ privado recusa o nome inteiro
    gMode.store(2)
    let client = await connectToProxy()
    discard await client.write("CONNECT example.test:443 HTTP/1.1\r\nHost: example.test:443\r\n\r\n")
    let head = await readHeadStr(client)
    check "403" in head
    client.close()

  block:  # localhost declarado tunela e ecoa
    gMode.store(1)
    {.cast(gcsafe).}:
      gEchoHead = ""
    let client = await connectToProxy()
    discard await client.write("CONNECT localhost:" & $echoPort & " HTTP/1.1\r\nHost: localhost\r\n\r\n")
    let head = await readHeadStr(client)
    check "200" in head
    discard await client.write("ping-data")
    var buf = newSeq[byte](64)
    let n = await client.readOnce(addr buf[0], buf.len).wait(chronos.seconds(5))
    check cast[string](buf[0 ..< n]) == "ping-data"
    client.close()

  block:  # HTTP absoluto vira origin-form no destino conferido
    gMode.store(1)
    {.cast(gcsafe).}:
      gEchoHead = ""
    let client = await connectToProxy()
    discard await client.write("GET http://localhost:" & $echoPort &
                               "/some/path?q=1 HTTP/1.1\r\nHost: localhost\r\n\r\n")
    var buf = newSeq[byte](4096)
    var acc = ""
    while "GET /some/path?q=1 HTTP/1.1" notin acc:
      let n = await client.readOnce(addr buf[0], buf.len).wait(chronos.seconds(5))
      if n <= 0:
        break
      acc.add cast[string](buf[0 ..< n])
    check "GET /some/path?q=1 HTTP/1.1" in acc
    client.close()

  proxy.close()
  echoServer.close()

when isMainModule:
  suite "checked egress proxy (E25.2)":
    test "rebinding refused, localhost tunnels, absolute-form rewritten":
      setTransportResolver(fakeResolve)
      waitFor runAsync()
      setTransportResolver(nil)
