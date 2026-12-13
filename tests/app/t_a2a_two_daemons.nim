## E15.5: dois Donkeys em loopback — um pareia o outro pelo caminho do
## operador (`ctl editor confirm`, outra instância do registry sobre o
## mesmo arquivo) e delega uma tarefa pelo fio real: B monta o pedido,
## A executa o turno (bridge falsa, provider falso) e B traz a resposta.
## Sem rede externa: dois gateways em portas livres, homes temporários.

import std/[json, locks, nativesockets, net, os, strutils, times, unittest]
import chronos
import chronos/transports/stream
import donkey/adapters/filesystem/fs_adapter
import donkey/adapters/http/gateway_server
import donkey/adapters/tools/offloop_jobs
import donkey/app/approval_runtime
import donkey/app/blocking_executor
import donkey/app/chat_bridge
import donkey/app/credential_runtime
import donkey/app/editor_registry
import donkey/app/native_tools
import donkey/app/offloop_io
import donkey/app/session_state
import donkey/config/environment
import donkey/core/agent_events
import donkey/core/log
import donkey/core/pipeops
import donkey/core/security/approval
import donkey/core/types
import donkey/domain/a2a/a2a_client_pure
import donkey/domain/gateway/identity_pure
import donkey/domain/message
import donkey/ports/approval
import donkey/ports/http
import donkey/ports/ipc

var
  gLock: Lock
  gBridgeA: ChatBridge
  gClock = 1_800_000_000_000'i64
  gCounter = 0'u8
initLock(gLock)

proc clockMs(): int64 {.gcsafe, raises: [].} = int64(epochTime() * 1000)
proc nap(ms: int) {.gcsafe, raises: [].} = os.sleep(ms)

proc registryClock(): int64 {.gcsafe, raises: [].} = gClock

proc fakeRandom(n: int): Result[seq[byte], string] {.gcsafe.} =
  var bytes = newSeq[byte](n)
  inc gCounter
  for i in 0 ..< n: bytes[i] = byte((int(gCounter) * 7 + i) mod 256)
  ok(bytes)

proc statusFn(): DaemonStatus {.gcsafe.} = DaemonStatus(uptimeSec: 1)

proc logFn(n: int): seq[IpcLogEntry] {.gcsafe.} =
  discard n
  @[]

proc authorizeFn(userId: UserId): AuthVerdict {.gcsafe, raises: [].} =
  discard userId
  avAllowed

proc echoDispatch(msg: InboundMessage) {.gcsafe.} =
  ## O "provider falso" do lado A: ecoa o texto que o turno recebeu.
  {.cast(gcsafe).}:
    discard gBridgeA.deliver(OutboundMessage(
      userId: msg.userId, text: "A respondeu: " & msg.text,
      replyKind: rkFinalAnswer, bridgeToken: msg.bridgeToken), msg.bridgeToken)

proc freePort(): int =
  let s = newSocket()
  defer: s.close()
  s.bindAddr(Port(0), "127.0.0.1")
  int(s.getLocalAddr()[1])

type Reply = object
  status: int
  body: string

proc exchange(port: int; raw: string): Future[string] {.async.} =
  let transport = await connect(initTAddress("127.0.0.1", port))
  defer: await transport.closeWait()
  discard await transport.write(raw)
  var received = ""
  let deadline = Moment.now() + chronos.milliseconds(5000)
  while Moment.now() < deadline:
    var buf = newSeq[byte](4096)
    let readFut = transport.readOnce(addr buf[0], buf.len)
    if not await readFut.withTimeout(deadline - Moment.now()):
      break
    let n = readFut.read()
    if n <= 0: break
    received.add cast[string](buf[0 ..< n])
  received

proc request(port: int; meth, path, body = ""; token = ""): Reply =
  var raw = meth & " " & path & " HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n"
  if token.len > 0: raw.add "Authorization: Bearer " & token & "\r\n"
  if body.len > 0 or meth == "POST":
    raw.add "Content-Type: application/json\r\nContent-Length: " & $body.len & "\r\n"
  raw.add "\r\n" & body
  let text =
    try: waitFor exchange(port, raw)
    except CatchableError: ""
  let split = text.find("\r\n\r\n")
  result.body = if split >= 0: text[split + 4 .. ^1] else: ""
  let parts = (if split >= 0: text[0 ..< split] else: text).splitWhitespace()
  if parts.len >= 2:
    try: result.status = parseInt(parts[1]) except ValueError: discard

proc realPost(url, body: string; headers: seq[HttpHeader]; allowHosts: seq[string];
              timeoutSec: int): Future[Result[HttpResponse, string]] {.async: (raises: []).} =
  ## O caminho de produção: job de dados no executor bloqueante.
  try:
    let job = HttpPostJob(url: url, body: body, headers: headers,
                          allowHosts: allowHosts,
                          timeoutSec: if timeoutSec > 0: timeoutSec else: 30)
    return await runOffLoop(httpPostJob, job)
  except CatchableError as e:
    return err(e.msg)

proc runTests*() =
  suite "two daemons over loopback (E15.5)":
    test "B pairs with A through the operator, then delegates a task A answers":
      let homeA = getTempDir() / "donkey_two_daemons_a"
      let homeB = getTempDir() / "donkey_two_daemons_b"
      removeDir(homeA); removeDir(homeB)
      createDir(homeA / "state"); createDir(homeB / "state")
      defer:
        removeDir(homeA); removeDir(homeB)

      let fs = newFsAdapter()
      let editorsPath = homeA / "state" / "editors.json"
      let registryA = newEditorRegistry(fs, editorsPath, fakeRandom, registryClock).get
      gBridgeA = newChatBridge(clockMs, nap)
      let portA = freePort()
      let a2aUrl = "http://127.0.0.1:" & $portA & "/a2a"
      let startedA = startHttpGateway(portA, statusFn, logFn,
                                      agentDispatchFn = echoDispatch,
                                      authorizeFn = authorizeFn,
                                      chatBridge = gBridgeA,
                                      modelName = "fake-provider",
                                      agentTimeoutMs = 5000,
                                      editors = registryA,
                                      a2aUrl = a2aUrl)
      check startedA.isOk
      for _ in 0 ..< 100:
        if request(portA, "GET", "/health").status == 200: break
        waitFor sleepAsync(chronos.milliseconds(20))

      ## B pede pareamento a A (como um agente remoto faria):
      let pair = request(portA, "POST", "/a2a/pair", """{"name":"Donkey B"}""")
      check pair.status == 200
      let pairBody = parseJson(pair.body)
      let code = pairBody["code"].getStr
      let secret = pairBody["pairing"].getStr
      check code.len == 6 and secret.len > 0

      ## O operador confirma pela instância do registry que o `ctl` usaria
      ## (outro objeto, mesmo arquivo — E15.4):
      let ctlSide = newEditorRegistry(fs, editorsPath, fakeRandom, registryClock).get
      check ctlSide.confirmPairingByOperator(code, UserId("ana"), "test-operator").isOk
      check fileExists(homeA / "state" / "editor-audit.log")
      check "test-operator" in readFile(homeA / "state" / "editor-audit.log")

      ## B coleta a credencial e delega de verdade, pelo HTTP:
      let poll = request(portA, "POST", "/a2a/pair/poll",
                         $(%* {"pairing": secret}))
      check poll.status == 200
      let token = parseJson(poll.body)["token"].getStr
      check token.len > 0

      useOffLoopIo(OffLoopIo(httpPost: realPost))
      useCredentials(environmentOf({"A2A_OTHER_TOKEN": token}))
      useA2aAgents(@[A2aAgent(name: "other", url: a2aUrl,
                              tokenEnv: "A2A_OTHER_TOKEN", host: "127.0.0.1",
                              timeoutSec: 10)])
      configureApprovalService(ApprovalStorePort(
        create: proc(userId: string; channel: string; toolName, summary: string;
                     ttlMs: int64): Result[ApprovalRequest, string] {.gcsafe, raises: [].} =
          ok(ApprovalRequest(id: "abcdefgh", userId: userId, channel: channel,
                             toolName: toolName, summary: summary,
                             createdAtMs: 0, expiresAtMs: 60_000, status: apsPending)),
        status: proc(id: string): Result[ApprovalStatus, string] {.gcsafe, raises: [].} =
          ok(apsApproved),
        decide: proc(id, userId: string; approved: bool; admin: bool): Result[void, string] {.gcsafe, raises: [].} = ok(),
        listPending: proc(userId: string): Result[seq[ApprovalRequest], string] {.gcsafe, raises: [].} =
          ok(newSeq[ApprovalRequest]())), @[])

      let ctx = NativeCtx(uid: UserId("ana"), channel: ckTelegram, fs: fs,
                          outbox: newAsyncQueue[OutboundMessage](8),
                          approval: currentApprovalService(),
                          log: newLogger("t_a2a_two_daemons", lvlError))
      let input = %*{"agent": "other", "task": "hello from B"}
      let r = waitFor executeNativeTool(
        ToolCallRequest(id: "1", name: DelegateToolName, inputJson: $input),
        ctx, newSessionState(), @[])
      check "A respondeu: hello from B" in r.text

when isMainModule:
  runTests()
