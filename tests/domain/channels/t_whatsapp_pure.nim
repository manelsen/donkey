## Tests for domain/channels/whatsapp_pure.nim — pure WhatsApp Cloud API parser.
## No I/O or HTTP; all input is constructed directly as JsonNode.

import std/[json, strutils, unittest]
import donkey/domain/channels/whatsapp_pure
import donkey/domain/media/inbound_pure
import donkey/core/pipeops
import donkey/core/types

# ── Fixtures ──────────────────────────────────────────────────────────────────

func makeWebhook(messages: seq[JsonNode]; phoneNumberId = "PN-1"): JsonNode =
  let msgsNode = newJArray()
  for m in messages: msgsNode.add(m)
  %* {
    "object": "whatsapp_business_account",
    "entry": [{
      "id": "WABA-1",
      "changes": [{
        "value": {
          "messaging_product": "whatsapp",
          "metadata": {
            "display_phone_number": "+1234",
            "phone_number_id": phoneNumberId,
          },
          "contacts": [{"profile": {"name": "Alice"}, "wa_id": "5511999999999"}],
          "messages": msgsNode,
        },
        "field": "messages",
      }],
    }],
  }

func makeTextMsg(fromId, wamid, body: string): JsonNode =
  %* {
    "from":      fromId,
    "id":        wamid,
    "timestamp": "1700000000",
    "type":      "text",
    "text":      {"body": body},
  }

func makeInteractiveButtonMsg(fromId, wamid, btnId: string): JsonNode =
  %* {
    "from":        fromId,
    "id":          wamid,
    "timestamp":   "1700000001",
    "type":        "interactive",
    "interactive": {
      "type":         "button_reply",
      "button_reply": {"id": btnId, "title": "Yes"},
    },
  }

func makeInteractiveListMsg(fromId, wamid, itemId: string): JsonNode =
  %* {
    "from":        fromId,
    "id":          wamid,
    "timestamp":   "1700000002",
    "type":        "interactive",
    "interactive": {
      "type":       "list_reply",
      "list_reply": {"id": itemId, "title": "Option A"},
    },
  }

func makeMediaMsg(fromId, wamid, mediaType, mediaId: string): JsonNode =
  result = %* {
    "from":      fromId,
    "id":        wamid,
    "timestamp": "1700000003",
    "type":      mediaType,
  }
  result[mediaType] = %* {"id": mediaId, "mime_type": "image/jpeg"}

func makeStatusWebhook(): JsonNode =
  ## Webhook carrying only a status update (no messages array).
  %* {
    "object": "whatsapp_business_account",
    "entry": [{
      "id": "WABA-1",
      "changes": [{
        "value": {
          "messaging_product": "whatsapp",
          "metadata": {"phone_number_id": "PN-1"},
          "statuses": [{"id": "wamid.xxx", "status": "delivered"}],
        },
        "field": "messages",
      }],
    }],
  }

# ── parseWebhook — text messages ──────────────────────────────────────────────

proc runTests*() =
  suite "whatsapp_pure.parseWebhook — text messages":

    test "returns one result for a text message":
      let payload = makeWebhook(@[makeTextMsg("5511", "wamid.1", "hello")])
      check parseWebhook(payload).len == 1

    test "kind is wmkText":
      let payload = makeWebhook(@[makeTextMsg("5511", "wamid.1", "hello")])
      check parseWebhook(payload)[0].kind == wmkText

    test "rawId is the from field":
      let payload = makeWebhook(@[makeTextMsg("5511999", "wamid.1", "hi")])
      check parseWebhook(payload)[0].rawId == "5511999"

    test "text is the body":
      let payload = makeWebhook(@[makeTextMsg("5511", "wamid.1", "test content")])
      check parseWebhook(payload)[0].text == "test content"

    test "messageId is the wamid":
      let payload = makeWebhook(@[makeTextMsg("5511", "wamid.abc123", "hi")])
      check parseWebhook(payload)[0].messageId == "wamid.abc123"

    test "phoneNumberId is captured from metadata":
      let payload = makeWebhook(@[makeTextMsg("5511", "wamid.1", "hi")], phoneNumberId = "PN-42")
      check parseWebhook(payload)[0].phoneNumberId == "PN-42"

    test "empty text body returns no results":
      let payload = makeWebhook(@[makeTextMsg("5511", "wamid.1", "")])
      check parseWebhook(payload).len == 0

    test "multiple messages returns multiple results":
      let msgs = @[
        makeTextMsg("5511", "wamid.1", "first"),
        makeTextMsg("5512", "wamid.2", "second"),
      ]
      check parseWebhook(makeWebhook(msgs)).len == 2

  # ── parseWebhook — interactive messages ──────────────────────────────────────

  suite "whatsapp_pure.parseWebhook — interactive messages":

    test "button_reply returns wmkInteractive":
      let payload = makeWebhook(@[makeInteractiveButtonMsg("5511", "wamid.2", "btn-yes")])
      check parseWebhook(payload)[0].kind == wmkInteractive

    test "button_reply text is the button id":
      let payload = makeWebhook(@[makeInteractiveButtonMsg("5511", "wamid.2", "confirm-delete")])
      check parseWebhook(payload)[0].text == "confirm-delete"

    test "list_reply returns wmkInteractive":
      let payload = makeWebhook(@[makeInteractiveListMsg("5511", "wamid.3", "item-42")])
      check parseWebhook(payload)[0].kind == wmkInteractive

    test "list_reply text is the item id":
      let payload = makeWebhook(@[makeInteractiveListMsg("5511", "wamid.3", "option-B")])
      check parseWebhook(payload)[0].text == "option-B"

    test "rawId captured for interactive":
      let payload = makeWebhook(@[makeInteractiveButtonMsg("5511777", "wamid.2", "b1")])
      check parseWebhook(payload)[0].rawId == "5511777"

    test "messageId captured for interactive":
      let payload = makeWebhook(@[makeInteractiveButtonMsg("5511", "wamid.interact-1", "b1")])
      check parseWebhook(payload)[0].messageId == "wamid.interact-1"

    test "interactive with unknown sub-type returns no results":
      let msg = %* {
        "from": "5511", "id": "wamid.x", "timestamp": "1700000001",
        "type": "interactive",
        "interactive": {"type": "unknown_type"},
      }
      check parseWebhook(makeWebhook(@[msg])).len == 0

    test "interactive with missing reply id returns no results":
      let msg = %* {
        "from": "5511", "id": "wamid.x", "timestamp": "1700000001",
        "type": "interactive",
        "interactive": {"type": "button_reply", "button_reply": {"title": "Yes"}},
      }
      check parseWebhook(makeWebhook(@[msg])).len == 0

  # ── parseWebhook — media messages ─────────────────────────────────────────────

  suite "whatsapp_pure.parseWebhook — media messages":

    test "image returns wmkMedia":
      let payload = makeWebhook(@[makeMediaMsg("5511", "wamid.4", "image", "media-img-1")])
      check parseWebhook(payload)[0].kind == wmkMedia

    test "audio returns wmkMedia":
      let payload = makeWebhook(@[makeMediaMsg("5511", "wamid.5", "audio", "media-aud-1")])
      check parseWebhook(payload)[0].kind == wmkMedia

    test "video returns wmkMedia":
      let payload = makeWebhook(@[makeMediaMsg("5511", "wamid.6", "video", "media-vid-1")])
      check parseWebhook(payload)[0].kind == wmkMedia

    test "document returns wmkMedia":
      let payload = makeWebhook(@[makeMediaMsg("5511", "wamid.7", "document", "media-doc-1")])
      check parseWebhook(payload)[0].kind == wmkMedia

    test "sticker returns wmkMedia":
      let payload = makeWebhook(@[makeMediaMsg("5511", "wamid.8", "sticker", "media-stk-1")])
      check parseWebhook(payload)[0].kind == wmkMedia

    test "mediaId is captured":
      let payload = makeWebhook(@[makeMediaMsg("5511", "wamid.4", "image", "MEDIA-ID-XYZ")])
      check parseWebhook(payload)[0].mediaId == "MEDIA-ID-XYZ"

    test "hasMedia returns true for media":
      let payload = makeWebhook(@[makeMediaMsg("5511", "wamid.4", "image", "media-1")])
      check parseWebhook(payload)[0].hasMedia

    test "text is empty for media":
      let payload = makeWebhook(@[makeMediaMsg("5511", "wamid.4", "image", "media-1")])
      check parseWebhook(payload)[0].text == ""

    test "rawId captured for media":
      let payload = makeWebhook(@[makeMediaMsg("5511888", "wamid.4", "image", "m1")])
      check parseWebhook(payload)[0].rawId == "5511888"

    test "messageId captured for media":
      let payload = makeWebhook(@[makeMediaMsg("5511", "wamid.media-99", "image", "m1")])
      check parseWebhook(payload)[0].messageId == "wamid.media-99"

  # ── parseWebhook — unknown / filtered payloads ────────────────────────────────

  suite "whatsapp_pure.parseWebhook — unknown payloads":

    test "nil payload returns empty":
      check parseWebhook(nil).len == 0

    test "empty object returns empty":
      check parseWebhook(%* {}).len == 0

    test "status-only webhook returns empty":
      check parseWebhook(makeStatusWebhook()).len == 0

    test "unknown message type returns no results":
      let msg = %* {
        "from": "5511", "id": "wamid.x", "timestamp": "1700000001",
        "type": "reaction",
      }
      check parseWebhook(makeWebhook(@[msg])).len == 0

    test "contentless envelopes start no turn: system, unsupported (WA-003)":
      ## Meta sends number and BSUID changes as type=system, and what it
      ## cannot render as unsupported/unknown. (Reaction virou nota no
      ## E17.3 — suíte media notes abaixo.)
      let msgs = @[
        %* {"from": "5511", "id": "wamid.s", "type": "system",
            "system": {"body": "User changed number", "type": "user_changed_number"}},
        %* {"from": "5511", "id": "wamid.u", "type": "unsupported",
            "errors": [{"code": 131051}]},
        %* {"from": "5511", "id": "wamid.k", "type": "unknown"},
        %* {"from": "5511", "id": "wamid.e", "type": "text", "text": {"body": ""}},
      ]
      check parseWebhook(makeWebhook(msgs)).len == 0

    test "missing entry array returns empty":
      check parseWebhook(%* {"object": "whatsapp_business_account"}).len == 0

    test "entry with no changes returns empty":
      let payload = %* {"object": "whatsapp_business_account", "entry": [{"id": "X"}]}
      check parseWebhook(payload).len == 0

    test "mixed valid and unknown messages returns only valid":
      let msgs = @[
        makeTextMsg("5511", "wamid.1", "hello"),
        %* {"from": "5512", "id": "wamid.2", "type": "reaction"},
        makeTextMsg("5513", "wamid.3", "world"),
      ]
      check parseWebhook(makeWebhook(msgs)).len == 2

  suite "whatsapp_pure — replies":
    test "a reply carries the quoted message's id":
      var msg = makeTextMsg("5511", "wamid.2", "e isso?")
      msg["context"] = %* {"from": "PN", "id": "wamid.1"}
      let r = parseWebhook(makeWebhook(@[msg]))
      check r[0].replyToId == "wamid.1"
      check parseWebhook(makeWebhook(@[makeTextMsg("5511", "wamid.3", "oi")]))[0].replyToId == ""

    test "recent texts by id, bounded":
      var recent = RecentWaTexts()
      recent.remember("wamid.1", "a senha é girassol42")
      check recent.lookup("wamid.1") == "a senha é girassol42"
      check recent.lookup("wamid.x") == ""
      for i in 0 ..< RecentWaTextCapacity:
        recent.remember("filler." & $i, "x")
      check recent.lookup("wamid.1") == ""      ## the oldest went
      check recent.lookup("filler." & $(RecentWaTextCapacity - 1)) == "x"
      ## a refreshed entry is the newest: the next eviction takes an older one
      var aged = RecentWaTexts()
      for i in 0 ..< RecentWaTextCapacity:
        aged.remember("m" & $i, "t" & $i)
      aged.remember("m0", "t0 again")        ## m0 was the oldest; now newest
      aged.remember("new", "fresh")           ## evicts m1, not m0
      check aged.lookup("m0") == "t0 again"
      check aged.lookup("m1") == ""
      check aged.lookup("new") == "fresh"
      recent.remember("again", "first")
      recent.remember("again", "second")
      check recent.lookup("again") == "second"
      recent.remember("", "ignored")
      check recent.lookup("") == ""

  # ── hasMedia ──────────────────────────────────────────────────────────────────

  suite "whatsapp_pure.hasMedia":

    test "false for text":
      let payload = makeWebhook(@[makeTextMsg("5511", "wamid.1", "hi")])
      check not parseWebhook(payload)[0].hasMedia

    test "false for interactive":
      let payload = makeWebhook(@[makeInteractiveButtonMsg("5511", "wamid.2", "b1")])
      check not parseWebhook(payload)[0].hasMedia

    test "true for image":
      let payload = makeWebhook(@[makeMediaMsg("5511", "wamid.4", "image", "m1")])
      check parseWebhook(payload)[0].hasMedia

  # ── toInbound ─────────────────────────────────────────────────────────────────

  suite "whatsapp_pure.toInbound":

    test "converts text WaParseResult to InboundMessage":
      let payload = makeWebhook(@[makeTextMsg("5511", "wamid.t1", "hello world")])
      let r       = parseWebhook(payload)[0]
      let uid     = UserId("uuid-wa-1")
      let msg     = r.toInbound(uid)
      check msg.userId    == uid
      check msg.channel   == ckWhatsApp
      check msg.channelId == "wamid.t1"
      check msg.text      == "hello world"
      check msg.mediaUrl  == ""

    test "converts interactive WaParseResult to InboundMessage":
      let payload = makeWebhook(@[makeInteractiveButtonMsg("5511", "wamid.i1", "btn-42")])
      let r       = parseWebhook(payload)[0]
      let uid     = UserId("uuid-wa-2")
      let msg     = r.toInbound(uid)
      check msg.channel   == ckWhatsApp
      check msg.text      == "btn-42"
      check msg.channelId == "wamid.i1"

    test "converts media WaParseResult — mediaId goes to mediaUrl":
      let payload = makeWebhook(@[makeMediaMsg("5511", "wamid.m1", "image", "MEDIA-ABC")])
      let r       = parseWebhook(payload)[0]
      let msg     = r.toInbound(UserId("uuid-wa-3"))
      check msg.channel   == ckWhatsApp
      check msg.channelId == "wamid.m1"
      check msg.mediaUrl  == "MEDIA-ABC"
      check msg.text      == ""

proc runUploadTests*() =
  suite "whatsapp — sending a file (E9, send_file)":
    test "the kind of media by name, with WhatsApp's size limits":
      check waMediaKind("foto.jpg") == (kind: "image", limit: 5 * 1024 * 1024)
      check waMediaKind("nota.ogg").kind == "audio"
      check waMediaKind("video.mp4").kind == "video"
      check waMediaKind("relatorio.pdf") == (kind: "document", limit: 100 * 1024 * 1024)

    test "the uploaded media's id":
      check parseMediaId("""{"id":"123456"}""").get == "123456"
      check parseMediaId("""{"error":{"message":"bad"}}""").isErr

    test "the message carries the media by id, a document with its name":
      let doc = mediaMessageBody("5511999990000", "document", "123", "relatorio.pdf", "segue")
      check doc == %* {"messaging_product": "whatsapp", "to": "5511999990000", "type": "document",
                       "document": {"id": "123", "filename": "relatorio.pdf", "caption": "segue"}}
      let audio = mediaMessageBody("5511999990000", "audio", "9", "nota.ogg", "ignored")
      check audio["audio"] == %* {"id": "9"}   ## audio takes no caption

proc runMediaNoteTests*() =
  suite "whatsapp_pure — media notes (E17.3)":
    proc oneMsg(msg: JsonNode): WaParseResult =
      let results = parseWebhook(makeWebhook(@[msg]))
      check results.len == 1
      results[0]

    test "media carries its kind and its caption":
      var img = makeMediaMsg("5511", "wamid.10", "audio", "mid1")
      img["audio"] = %* {"id": "mid1", "mime_type": "audio/ogg"}
      let r = oneMsg(img)
      check r.kind == wmkMedia and r.mediaKind == imkAudio
      var doc = makeMediaMsg("5511", "wamid.11", "document", "mid2")
      doc["document"] = %* {"id": "mid2", "mime_type": "application/pdf",
                            "filename": "boleto.pdf", "caption": "boleto de luz"}
      let d = oneMsg(doc)
      check d.kind == wmkMedia and d.mediaKind == imkDocument
      check d.text == "boleto de luz"
      let st = oneMsg(makeMediaMsg("5511", "wamid.12", "sticker", "mid3"))
      check st.mediaKind == imkSticker

    test "location, contact, poll and reaction become notes, not unknowns":
      let loc = oneMsg(%* {"from": "5511", "id": "wamid.20", "type": "location",
        "location": {"latitude": -23.5505, "longitude": -46.6333,
                     "name": "Parque", "address": "Av. Paulista"}})
      check loc.kind == wmkText
      check "Localização" in loc.text and "Av. Paulista" in loc.text
      let con = oneMsg(%* {"from": "5511", "id": "wamid.21", "type": "contacts",
        "contacts": [{"wa_id": "5511999990000", "profile": {"name": "Maria Silva"}}]})
      check con.kind == wmkText
      check "Contato" in con.text and "Maria Silva" in con.text and "99999" in con.text
      let pol = oneMsg(%* {"from": "5511", "id": "wamid.22", "type": "poll",
        "poll": {"question": "Almoço amanhã?",
                 "options": [{"option_text": "pizza"}, {"option_text": "sushi"}]}})
      check pol.kind == wmkText
      check "Enquete" in pol.text and "pizza" in pol.text
      let rea = oneMsg(%* {"from": "5511", "id": "wamid.23", "type": "reaction",
        "reaction": {"message_id": "wamid.9", "emoji": "👍"}})
      check rea.kind == wmkText
      check "Reação" in rea.text and "wamid.9" in rea.text

when isMainModule:
  runTests()
  runUploadTests()
  runMediaNoteTests()
