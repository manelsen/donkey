## Servidor A2A do Donkey, mínimo para o E15.2: só o card e o RPC, com um
## turno ecoando ("<pessoa> leu: <texto>"; "falhe" -> erro do provider).
## Sem autenticação e sem daemon: é um arnês de gravação loopback, não um
## modo de operação. Compilar a partir da raiz do repo:
##
##   nim c --mm:orc -u:withPostgres --out:/tmp/donkey-a2a-test-server \
##     dev/a2a/donkey_test_server.nim
##   /tmp/donkey-a2a-test-server 41261 &
##
## O cliente oficial (verify_server.py) conversa com ele; as trocas viram
## fixture em tests/fixtures/a2a/.

import std/[json, os, strutils]
import chronos
import donkey/core/pipeops
import donkey/core/types
import donkey/domain/a2a/a2a_pure
import donkey/app/a2a_server

var gSeq = 0
proc nextId(): string {.gcsafe, raises: [].} =
  inc gSeq
  "id" & $gSeq

proc echoTurn(person: UserId; text: string): Future[Result[string, string]] {.async.} =
  if text == "falhe": return err("o provider caiu")
  ok($person & " leu: " & text)

proc timestamp(): string {.gcsafe, raises: [].} = "2026-12-12T00:00:00Z"

proc respond(client: StreamTransport; status: int; body: string): Future[void] {.async.} =
  let reason = if status == 200: "OK" else: "Error"
  discard await client.write("HTTP/1.1 " & $status & " " & reason &
    "\r\nContent-Type: application/json\r\nContent-Length: " & $body.len &
    "\r\nConnection: close\r\n\r\n" & body)

proc headerValue(headers: seq[string]; name: string): string =
  for line in headers:
    let parts = line.split(':', 1)
    if parts.len == 2 and parts[0].strip.toLowerAscii == name:
      return parts[1].strip
  ""

proc serve(srv: A2aServer; server: StreamServer; client: StreamTransport) {.async: (raises: []).} =
  try:
    let requestLine = await client.readLine(4096)
    let parts = requestLine.split(' ')
    var headers: seq[string]
    while true:
      let line = await client.readLine(4096)
      if line.len == 0: break
      headers.add line
    var body = ""
    let lengthText = headerValue(headers, "content-length")
    let length = if lengthText.len > 0: parseInt(lengthText) else: 0
    if length > 0:
      body = cast[string](await client.read(length.int))
    if parts.len >= 2 and parts[0].startsWith("GET") and
        parts[1] == "/.well-known/agent-card.json":
      await respond(client, 200, $agentCard(CardInfo(name: "Donkey",
        description: "Assistente do Donkey para o teste do cliente oficial (E15.2).",
        url: "http://127.0.0.1:" & $server.localAddress().port & "/a2a",
        version: "0.0.0-test")))
    elif parts.len >= 2 and parts[0].startsWith("POST") and parts[1] == "/a2a":
      let node = await srv.handleRpc(UserId("ana"), body)
      await respond(client, 200, $node)
    else:
      await respond(client, 404, """{"error":"not found"}""")
  except CatchableError:
    discard
  finally:
    await client.closeWait()

proc main() {.async.} =
  let port = if paramCount() > 0: parseInt(paramStr(1)) else: 41261
  let srv = newA2aServer(echoTurn, nextId, timestamp)
  proc handler(server: StreamServer; client: StreamTransport) {.async: (raises: []).} =
    await serve(srv, server, client)
  let server = createStreamServer(initTAddress("127.0.0.1:" & $port), handler,
                                  {ServerFlags.ReuseAddr})
  server.start()
  echo "donkey test server on http://127.0.0.1:" & $port & "/a2a"
  await sleepAsync(chronos.days(365))

when isMainModule:
  waitFor main()
