## E16.2: o IRC do Donkey contra um Ergo real, com certificado próprio.
##
## Opcional: só roda com DONKEY_TEST_ERGO=1 (o roteiro scripts/irc-ergo-test.sh
## sobe o Ergo, gera a CA e compila o binário do donkey). Sem a variável,
## pula com aviso — a suíte normal não depende de Ergo instalado.
##
## O que prova, contra o servidor real: a CA extra do E16.1 é a que permite
## o handshake; registro + SASL PLAIN de verdade (contas criadas via
## NickServ); uma mensagem chega ao adapter e a resposta volta; e o modo
## processo-filho (E12.3) conecta, morre com stopIrc e reconecta.

import std/[base64, net, os, strutils, unittest]
import donkey/adapters/channel/irc
import donkey/core/log
import donkey/core/pipeops
import donkey/infra/connection_state

proc testPort(): int =
    let raw = getEnv("DONKEY_TEST_IRC_PORT")
    if raw.len > 0: parseInt(raw) else: 6697

proc testCa(): string = getEnv("DONKEY_TEST_IRC_CA")
proc donkeyBin(): string = getEnv("DONKEY_BIN")

const
  ObserverPass = "test-password-observer"
  BotPass = "test-password-bot"

proc ergoEnabled(): bool =
  getEnv("DONKEY_TEST_ERGO") == "1" and donkeyBin().len > 0 and
    fileExists(donkeyBin()) and testCa().len > 0

proc waitUntil(cond: proc(): bool; ms = 10000): bool =
  var waited = 0
  while waited < ms:
    if cond(): return true
    sleep(25)
    waited += 25
  cond()

proc tlsConnect(): Socket =
  result = newSocket()
  result.connect("localhost", Port(testPort()), 5000)
  ircTlsContext(testCa()).wrapConnectedSocket(result, handshakeAsClient, "localhost")

proc sendLine(sock: Socket; line: string) =
  if getEnv("DONKEY_TEST_IRC_DEBUG") == "1": echo "OBS> " & line
  sock.send(line & "\r\n")

proc readUntil(sock: Socket; needle: string; timeoutMs = 8000): bool =
  ## Lê linhas até uma conter `needle` (case-insensitive); falso no timeout.
  let lowered = needle.toLowerAscii
  var waited = 0
  while waited < timeoutMs:
    var line = ""
    try:
      line = sock.recvLine(500)
    except TimeoutError:
      waited += 500
      continue
    if line.len == 0: return false
    if getEnv("DONKEY_TEST_IRC_DEBUG") == "1": echo "OBS< " & line
    if lowered in line.toLowerAscii: return true
    waited += 100
  false

proc registerAccount(nick, password: string) =
  ## NickServ REGISTER numa conexão crua, depois desliga.
  let sock = tlsConnect()
  defer: sock.close()
  sock.sendLine("NICK " & nick)
  sock.sendLine("USER " & nick & " 0 * :" & nick)
  check readUntil(sock, "001")
  sock.sendLine("PRIVMSG NickServ :REGISTER " & password & " " & nick & "@example.com")
  check readUntil(sock, "registered")

proc login(nick, password: string): Socket =
  ## Conexão crua já autenticada via SASL PLAIN e registrada (001).
  result = tlsConnect()
  result.sendLine("CAP LS 302")
  check readUntil(result, "sasl")
  result.sendLine("CAP REQ :sasl")
  check readUntil(result, "ACK")
  result.sendLine("AUTHENTICATE PLAIN")
  check readUntil(result, "AUTHENTICATE +")
  let cred = base64.encode("\x00" & nick & "\x00" & password)
  result.sendLine("AUTHENTICATE " & cred)
  check readUntil(result, "903")
  result.sendLine("CAP END")
  result.sendLine("NICK " & nick)
  result.sendLine("USER " & nick & " 0 * :" & nick)
  check readUntil(result, "001")

proc readUntilCapture(sock: Socket; needle: string; timeoutMs = 8000): string =
  ## Como readUntil, mas devolve a linha que casou (ou "").
  let lowered = needle.toLowerAscii
  var waited = 0
  while waited < timeoutMs:
    var line = ""
    try:
      line = sock.recvLine(500)
    except TimeoutError:
      waited += 500
      continue
    if line.len == 0: return ""
    if lowered in line.toLowerAscii: return line
    waited += 100
  ""

proc nickOf(line: string): string =
  ## O nick de um prefixo IRC (`:nick!u@h PRIVMSG ...`).
  if line.len == 0 or line[0] != ':': return ""
  let bang = line.find('!')
  if bang > 1: line[1 ..< bang] else: ""

proc botSettings(): IrcSettings =
  IrcSettings(host: "localhost", port: testPort(), nick: "donkeybot",
              realName: "Donkey", password: BotPass,
              channels: @["#ergotest"], tls: true, tlsCaFile: testCa())

proc runTests*() =
  suite "irc against a real Ergo (E16.2)":
    test "registration, SASL, a message and a reply; the child dies and restarts":
      if not ergoEnabled():
        echo "[skip] E16.2: DONKEY_TEST_ERGO/DONKEY_BIN/DONKEY_TEST_IRC_CA ausentes"
        skip()
        return   ## o skip() do unittest2 aborta; este return é o cinto para o std
      while tryRecvIrc()[0]: discard
      while tryTakeOutLine()[0]: discard

      registerAccount("observer", ObserverPass)
      registerAccount("donkeybot", BotPass)

      let observer = login("observer", ObserverPass)
      defer: observer.close()
      observer.sendLine("JOIN #ergotest")
      check readUntil(observer, "JOIN")

      # Thread: registro+SASL de verdade, mensagem que chega, resposta que volta.
      check startIrc(botSettings(), newLogger("test.irc.ergo", lvlError)).isOk
      ## O Ergo renomeia o nick do bot (a conta é dona dele e o NICK parte
      ## antes do SASL): vale o nick real, o da linha JOIN.
      let botNick = nickOf(readUntilCapture(observer, "JOIN #ergotest"))
      check botNick.len > 0
      check waitUntil(proc(): bool = connectionCounts(ckIrc).connected == 1)
      observer.sendLine("PRIVMSG " & botNick & " :hello from observer")
      var got: IrcPrivmsg
      check waitUntil(proc(): bool =
        let (has, m) = tryRecvIrc()
        if has: got = m
        has)
      check got.account == "observer" and got.text == "hello from observer"
      check pushOutLine("PRIVMSG observer :pong from thread")
      check readUntil(observer, "pong from thread")
      stopIrc()
      check waitUntil(proc(): bool = connectionCounts(ckIrc).connected == 0)

      # Processo filho (E12.3): o binário do donkey lê o ambiente; o teste
      # processa o protocolo do worker como o daemon processa.
      putEnv("IRC_SERVER", "localhost:" & $testPort())
      putEnv("IRC_NICK", "donkeybot")
      putEnv("IRC_PASSWORD", BotPass)
      putEnv("IRC_CHANNELS", "#ergotest")
      putEnv("IRC_TLS_CA", testCa())
      putEnv("IRC_REALNAME", "Donkey")
      check startIrcProcess(donkeyBin(), botSettings(),
                            newLogger("test.irc.ergo", lvlError)).isOk
      let childNick = nickOf(readUntilCapture(observer, "JOIN #ergotest"))
      check childNick.len > 0
      observer.sendLine("PRIVMSG " & childNick & " :hello via child")
      check waitUntil(proc(): bool =
        let (has, m) = tryRecvIrc()
        if has: got = m
        has)
      check got.account == "observer" and got.text == "hello via child"
      check pushOutLine("PRIVMSG observer :pong from child")
      check readUntil(observer, "pong from child")
      stopIrc()
      check waitUntil(proc(): bool = connectionCounts(ckIrc).connected == 0)

      # Reinicia o filho: volta a entrar no canal.
      check startIrcProcess(donkeyBin(), botSettings(),
                            newLogger("test.irc.ergo", lvlError)).isOk
      check nickOf(readUntilCapture(observer, "JOIN #ergotest")).len > 0
      stopIrc()

when isMainModule:
  runTests()
