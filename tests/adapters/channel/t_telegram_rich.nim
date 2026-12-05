## TelegramAdapter — replies as rich messages (Bot API 10.1).
##
## The transport is a fake HttpRuntimePort injected as `apiHttp`: no network,
## no real token, no real Telegram. Each test scripts how the fake answers
## sendRichMessage / editMessageText and checks which calls the adapter made.

import std/[json, os, strutils, unittest]
import donkey/adapters/channel/telegram
import donkey/core/pipeops
import donkey/core/types
import donkey/domain/channels/telegram_pure
import donkey/domain/message
import donkey/ports/http

type
  Call = object
    meth: string
    body: JsonNode

  Answer = object
    status: int
    body:   string
    transportError: string ## non-empty: the port fails without an answer

  FakeApi = ref object
    calls:   seq[Call]
    scripts: seq[(string, Answer)] ## method → first answer for that method

func okAnswer(messageId = 1): Answer =
  Answer(status: 200,
         body: $(%*{"ok": true, "result": {"message_id": messageId}}))

func refusal(code: int; description: string): Answer =
  Answer(status: code,
         body: $(%*{"ok": false, "error_code": code, "description": description}))

proc script(f: FakeApi; meth: string; answer: Answer) =
  f.scripts.add((meth, answer))

proc methodOf(url: string): string =
  url.rsplit('/', maxsplit = 1)[^1]

proc handle(f: FakeApi; url, body: string): Result[HttpResponse, string] =
  let meth = methodOf(url)
  let parsed = try: parseJson(body) except CatchableError: newJNull()
  f.calls.add Call(meth: meth, body: parsed)
  for i, (m, answer) in f.scripts:
    if m == meth:
      f.scripts.delete(i)
      if answer.transportError.len > 0:
        return err(answer.transportError)
      return ok(HttpResponse(status: answer.status, body: answer.body))
  ok(HttpResponse(status: 200, body: okAnswer().body))

proc port(f: FakeApi): HttpRuntimePort =
  HttpRuntimePort(
    post: proc (url, body: string; headers: seq[HttpHeader] = @[]):
               Result[HttpResponse, string] {.gcsafe.} =
      handle(f, url, body))

proc methods(f: FakeApi): seq[string] =
  for c in f.calls: result.add c.meth

var idsSeq = 0

proc newAdapter(f: FakeApi): (TelegramAdapter, UserId) =
  inc idsSeq
  let idsPath = getTempDir() / ("donkey_tg_rich_ids_" & $getCurrentProcessId() &
                                "_" & $idsSeq & ".tsv")
  removeFile(idsPath)
  let a = newTelegramAdapter("TOK", idsPath, apiBase = "https://tg.test",
                             apiHttp = port(f))
  let uid = a.resolver.resolve(ckTelegram, "42")
  (a, uid)

const Reply = "## Resumo\n\n**negrito**, _itálico_ e ~~riscado~~\n\n" &
              "| A | B |\n|---|---|\n| 1 | 2 |\n\n```nim\necho 1\n```"

proc runTests*() =
  suite "TelegramAdapter — replies as rich messages":

    test "a reply goes as sendRichMessage with the raw markdown":
      let f = FakeApi()
      let (a, uid) = newAdapter(f)
      let target = telegramReplyTarget("42", "900", "7")
      check a.send(OutboundMessage(userId: uid, text: Reply, replyTo: target)).isOk
      check f.methods == @["sendRichMessage"]
      let body = f.calls[0].body
      check body["rich_message"]["markdown"].getStr() == Reply
      check body["reply_parameters"]["message_id"].getInt() == 900
      check body["message_thread_id"].getInt() == 7
      check not body.hasKey("text")
      check not body.hasKey("parse_mode")

    test "sendReturnId returns the id of the rich message":
      let f = FakeApi()
      f.script("sendRichMessage", okAnswer(555))
      let (a, uid) = newAdapter(f)
      let sent = a.sendReturnId(OutboundMessage(userId: uid, text: Reply))
      check sent.isOk
      check sent.value == "555"
      check f.methods == @["sendRichMessage"]

    test "a 400 refusal falls back to the regular HTML message":
      let f = FakeApi()
      f.script("sendRichMessage", refusal(400, "Bad Request: can't parse rich message"))
      let (a, uid) = newAdapter(f)
      check a.send(OutboundMessage(userId: uid, text: "**oi**")).isOk
      check f.methods == @["sendRichMessage", "sendMessage"]
      check f.calls[1].body["parse_mode"].getStr() == "HTML"
      check f.calls[1].body["text"].getStr() == "<b>oi</b>"

    test "a 404 from a Bot API server without rich messages falls back":
      let f = FakeApi()
      f.script("sendRichMessage", refusal(404, "Not Found"))
      let (a, uid) = newAdapter(f)
      let sent = a.sendReturnId(OutboundMessage(userId: uid, text: "oi"))
      check sent.isOk
      check f.methods == @["sendRichMessage", "sendMessage"]

    test "401 and 403 do not fall back":
      for code in [401, 403]:
        let f = FakeApi()
        f.script("sendRichMessage", refusal(code, "Forbidden"))
        let (a, uid) = newAdapter(f)
        check a.send(OutboundMessage(userId: uid, text: "oi")).isErr
        check f.methods == @["sendRichMessage"]

    test "429 does not fall back to the regular message":
      let f = FakeApi()
      f.script("sendRichMessage", refusal(429, "Too Many Requests"))
      let (a, uid) = newAdapter(f)
      check a.send(OutboundMessage(userId: uid, text: "oi")).isErr
      check "sendMessage" notin f.methods

    test "a timeout does not fall back (the message could arrive twice)":
      let f = FakeApi()
      f.script("sendRichMessage", Answer(transportError:
        "HTTP POST failed after 1 attempts. Last error: request deadline exceeded"))
      let (a, uid) = newAdapter(f)
      check a.send(OutboundMessage(userId: uid, text: "oi")).isErr
      check f.methods == @["sendRichMessage"]

    test "prebuilt HTML keeps the regular path":
      let f = FakeApi()
      let (a, uid) = newAdapter(f)
      check a.send(OutboundMessage(userId: uid, text: "<b>x</b>", isHtml: true)).isOk
      check f.methods == @["sendMessage"]

    test "a reply over the rich limit keeps the regular chunks":
      let f = FakeApi()
      let (a, uid) = newAdapter(f)
      let long = repeat("palavra ", (RichMaxChars div 8) + 10)
      check a.send(OutboundMessage(userId: uid, text: long)).isOk
      check "sendRichMessage" notin f.methods
      check f.methods.len > 1
      for m in f.methods: check m == "sendMessage"

    test "an edit goes as editMessageText with rich_message.markdown":
      let f = FakeApi()
      let (a, uid) = newAdapter(f)
      check a.editMessage(uid, "77", Reply).isOk
      check f.methods == @["editMessageText"]
      let body = f.calls[0].body
      check body["message_id"].getInt() == 77
      check body["rich_message"]["markdown"].getStr() == Reply
      check not body.hasKey("text")
      check not body.hasKey("parse_mode")

    test "an edit that changes nothing is success and does not fall back":
      let f = FakeApi()
      f.script("editMessageText", refusal(400,
        "Bad Request: message is not modified: specified new message content " &
        "and reply markup are exactly the same"))
      let (a, uid) = newAdapter(f)
      check a.editMessage(uid, "77", "oi").isOk
      check f.calls.len == 1

    test "a refused rich edit falls back to the HTML edit":
      let f = FakeApi()
      f.script("editMessageText", refusal(400, "Bad Request: can't parse rich message"))
      let (a, uid) = newAdapter(f)
      check a.editMessage(uid, "77", "**oi**").isOk
      check f.methods == @["editMessageText", "editMessageText"]
      check f.calls[1].body["parse_mode"].getStr() == "HTML"
      check f.calls[1].body["text"].getStr() == "<b>oi</b>"
      check not f.calls[1].body.hasKey("rich_message")

    test "a rich edit that timed out does not fall back":
      let f = FakeApi()
      f.script("editMessageText", Answer(transportError: "request deadline exceeded"))
      let (a, uid) = newAdapter(f)
      check a.editMessage(uid, "77", "oi").isErr
      check f.calls.len == 1

when isMainModule:
  runTests()
