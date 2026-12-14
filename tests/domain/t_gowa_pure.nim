## E30.1/W2: o modo do WhatsApp (Cloud API padrão, GOWA opt-in) e os JIDs
## do GOWA (telefone@s.whatsapp.net, grupo @g.us, LID @lid).

import std/[strutils, unittest]
import donkey/core/pipeops
import donkey/domain/channels/gowa_pure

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

when isMainModule:
  runTests()
