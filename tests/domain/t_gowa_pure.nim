## E30.1/W2: o modo do WhatsApp (Cloud API padrão, GOWA opt-in) e os JIDs
## do GOWA (telefone@s.whatsapp.net, grupo @g.us, LID @lid).

import std/[json, strutils, unittest]
import donkey/core/pipeops
import donkey/domain/channels/gowa_pure
import donkey/domain/media/inbound_pure

proc fixture(name: string): JsonNode =
  parseJson(readFile("tests/fixtures/gowa/v9.10.0/" & name))

proc runTests*() =
  suite "whatsapp mode (E30.1)":
    test "empty and cloud are the Cloud API; gowa is the opt-in":
      check parseWhatsAppMode("").get() == wamCloud
      check parseWhatsAppMode("cloud").get() == wamCloud
      check parseWhatsAppMode(" GOWA ").get() == wamGowa
      check parseWhatsAppMode("telegram").isErr

    test "a GOWA config is complete only with url, auth, secret and device":
      var cfg = GowaConfig(baseUrl: "http://127.0.0.1:3000", basicAuth: "u:p",
                           webhookSecret: "s3cr3t", deviceId: "slot-1")
      check cfg.isComplete
      cfg.deviceId = ""
      check not cfg.isComplete
      cfg.deviceId = "slot-1"
      cfg.webhookSecret = ""
      check not cfg.isComplete

    test "JID helpers: phone, group and LID user parts":
      check phoneJid("5511999887766") == "5511999887766@s.whatsapp.net"
      check phoneJid("5511999887766@s.whatsapp.net") == "5511999887766@s.whatsapp.net"
      check jidUser("5511999887766@s.whatsapp.net") == "5511999887766"
      check jidUser("251556368777322@lid") == "251556368777322"
      check isGroupJid("120363012345678901@g.us")
      check not isGroupJid("5511999887766@s.whatsapp.net")
      check isLidJid("251556368777322@lid")
      check not isLidJid("5511999887766@s.whatsapp.net")
      check isPhoneJid("5511999887766@s.whatsapp.net")

  suite "gowa envelope parsing (E30.2, fixtures v9.10.0)":
    test "text: phone and LID side by side, device slot from session":
      let r = parseGowaEvent(fixture("message-text.json"))
      check r.kind == gmkText
      check r.rawId == "628123456789"
      check r.lid == "251556368777322"
      check r.text == "Hello, how are you?"
      check r.messageId == "3EB0C127D7BACC83D6A1"
      check not r.isGroup
      check not r.isFromMe
      check not r.forwarded
      check r.slotId == "628987654321@s.whatsapp.net"  ## sem session_id: device_id

    test "reply carries the quoted id; group is flagged":
      let reply = parseGowaEvent(fixture("message-reply.json"))
      check reply.kind == gmkText
      check reply.replyToId == "3EB0C127D7BACC83D6A1"
      let group = parseGowaEvent(fixture("message-group.json"))
      check group.isGroup
      check group.chatJid.endsWith("@g.us")

    test "media: image, audio and document carry kind and ref":
      let img = parseGowaEvent(fixture("message-image.json"))
      check img.kind == gmkMedia
      check img.mediaKind == imkImage
      check ".jpeg" in img.mediaRef
      let audio = parseGowaEvent(fixture("message-audio.json"))
      check audio.kind == gmkMedia
      check audio.mediaKind in {imkAudio, imkVoice}
      check ".ogg" in audio.mediaRef
      let doc = parseGowaEvent(fixture("message-document.json"))
      check doc.mediaKind == imkDocument
      check doc.text == "Monthly report"

    test "is_from_me and forwarding flags ride along":
      let own = parseGowaEvent(fixture("message-from-me.json"))
      check own.isFromMe
      let fwd = parseGowaEvent(parseJson("""{"event":"message","payload":{
        "id":"X1","chat_id":"5511@s.whatsapp.net","from":"5511@s.whatsapp.net",
        "is_from_me":false,"body":"oi","forwarding_score":2}}"""))
      check fwd.forwarded

    test "a LID-only sender has no phone, wings the LID identity":
      let r = parseGowaEvent(parseJson("""{"event":"message","payload":{
        "id":"X2","chat_id":"999888@lid","from":"999888@lid",
        "is_from_me":false,"body":"oi"}}"""))
      check r.rawId == ""
      check r.lid == "999888"

    test "device events parse as down with the reason":
      let out1 = parseGowaEvent(fixture("device-logged-out.json"))
      check out1.kind == gmkDown
      check out1.event == "device.logged_out"
      check "logged out" in out1.downReason
      let ban = parseGowaEvent(fixture("device-temporary-ban.json"))
      check ban.kind == gmkDown
      check ban.event == "device.temporary_ban"
      check ban.downDetail.len > 0

    test "other events are other; garbage is other, never a crash":
      check parseGowaEvent(parseJson("{}")).kind == gmkOther
      check parseGowaEvent(parseJson("""{"event":"message.ack","payload":{}}""")).kind == gmkOther
      check parseGowaEvent(JsonNode(nil)).kind == gmkOther

  suite "gowa send responses (E30.3, spec SendResponse)":
    test "SUCCESS carries the message id under results":
      let ok = parseGowaSendResponse(
        """{"code":"SUCCESS","message":"Success","results":{"message_id":"3EB0ABC","status":"sent"}}""")
      check ok.isOk
      check ok.get() == "3EB0ABC"

    test "an error envelope names code and message":
      let bad = parseGowaSendResponse(
        """{"code":"DEVICE_NOT_FOUND","message":"device not found"}""")
      check bad.isErr
      check "DEVICE_NOT_FOUND" in bad.error
      check "device not found" in bad.error

    test "the Cloud-shaped answer still yields its id (fake-server tolerance)":
      let ok = parseGowaSendResponse("""{"messages":[{"id":"wamid.1"}]}""")
      check ok.get() == "wamid.1"
      check parseGowaSendResponse("não é json").isErr

  suite "gowa media download (E30.4, spec /message/{id}/download)":
    test "the download response carries file_url, name and size":
      let d = parseGowaDownloadResponse("""{"code":"SUCCESS","results":{
        "message_id":"3EB0ABC","media_type":"audio","filename":"audio.ogg",
        "file_url":"http://localhost:3000/statics/media/55/audio.ogg","file_size":524288}}""")
      check d.isOk
      check d.get().filename == "audio.ogg"
      check d.get().fileSize == 524288

    test "an error envelope is named, garbage is refused":
      check parseGowaDownloadResponse(
        """{"code":"DEVICE_NOT_FOUND","message":"device not found"}""").isErr
      check parseGowaDownloadResponse("não é json").isErr

    test "file_url is remapped onto the configured base, path preserved":
      check gowaFileUrl("http://127.0.0.1:8899",
                        "http://localhost:3000/statics/media/55/audio.ogg") ==
        "http://127.0.0.1:8899/statics/media/55/audio.ogg"
      check gowaFileUrl("http://127.0.0.1:8899/", "/statics/x.png") ==
        "http://127.0.0.1:8899/statics/x.png"
      check gowaFileUrl("http://127.0.0.1:8899", "http://127.0.0.1:8899/statics/x.png") ==
        "http://127.0.0.1:8899/statics/x.png"

    test "recipient JID: LID stays LID, bare numbers become phone JIDs":
      check recipientJid("999888@lid") == "999888@lid"
      check recipientJid("5511999") == "5511999@s.whatsapp.net"
      check recipientJid("5511999@s.whatsapp.net") == "5511999@s.whatsapp.net"

    test "the 25 MB channel cap is decided before fetching":
      check gowaDownloadTooLarge(25 * 1024 * 1024 + 1)
      check not gowaDownloadTooLarge(25 * 1024 * 1024)
      check gowaMediaRef("M1", "5511@s.whatsapp.net") == "M1|5511@s.whatsapp.net"
      check parseGowaMediaRef("M1|5511@s.whatsapp.net") == ("M1", "5511@s.whatsapp.net")

  suite "gowa pairing and status (E31.2, spec)":
    test "the pair code comes from results.pair_code":
      let ok = parseGowaPairCode(
        """{"code":"SUCCESS","message":"Login with code started","results":{"device_id":"slot-1","pair_code":"ABCD-1234"}}""")
      check ok.isOk
      check ok.get() == "ABCD-1234"
      check parseGowaPairCode("""{"code":"ERROR","message":"boom"}""").isErr

    test "device status reads connected and logged-in flags":
      let st = parseGowaDeviceStatus(
        """{"code":"SUCCESS","results":{"device_id":"slot-1","is_connected":true,"is_logged_in":false}}""")
      check st.isOk
      check st.get().connected
      check not st.get().loggedIn

  suite "gowa endpoint exposure (E32.1/W4)":
    test "loopback or https is fine; plain http off-loopback is exposed":
      check not gowaEndpointExposed("http://127.0.0.1:3000")
      check not gowaEndpointExposed("http://localhost:3000")
      check not gowaEndpointExposed("https://gowa.example.com")
      check gowaEndpointExposed("http://192.168.1.50:3000")
      check gowaEndpointExposed("http://gowa.local:3000")
      check not gowaEndpointExposed("")

when isMainModule:
  runTests()
