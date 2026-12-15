## gowa_pure — pure rules of the WhatsApp GOWA mode (E30/W2): which mode a
## number runs in, the GOWA settings a device needs, and the JID shapes the
## GOWA webhook speaks (`<phone>@s.whatsapp.net`, `<group>@g.us`, `<id>@lid`).
## Envelope/message parsing lives below as the inbound side grows (E30.2).

import std/[json, strutils, uri]
import ../../core/pipeops
import ../media/inbound_pure

type
  WaMode* = enum
    wamCloud  ## Meta Cloud API (default; WHATSAPP_MODE unset or "cloud")
    wamGowa   ## GOWA bridge (unofficial, opt-in per number)

  GowaConfig* = object
    baseUrl*:       string  ## WHATSAPP_GOWA_URL (loopback in W4 deployments)
    basicAuth*:     string  ## WHATSAPP_GOWA_BASIC_AUTH ("user:password")
    webhookSecret*: string  ## WHATSAPP_GOWA_WEBHOOK_SECRET (HMAC do webhook)
    deviceId*:      string  ## slot id no GOWA (header X-Device-Id); vazio = default do canário
    allowGroups*:   bool    ## WHATSAPP_ALLOW_GROUPS=1 (W5: desligado por padrão)

func parseWhatsAppMode*(raw: string): Result[WaMode, string] =
  ## `WHATSAPP_MODE` / `mode` de um bot: vazio e "cloud" são a Cloud API;
  ## "gowa" liga a ponte. Qualquer outro valor é erro nomeado.
  case raw.strip.toLowerAscii
  of "", "cloud": ok(wamCloud)
  of "gowa": ok(wamGowa)
  else: err("WhatsApp mode inválido: '" & raw.strip & "' (use cloud ou gowa)")

func isComplete*(cfg: GowaConfig): bool =
  ## O mínimo para um adapter GOWA funcionar: endpoint, credencial, segredo
  ## do webhook e o slot do device. Sem qualquer um, o modo não liga.
  cfg.baseUrl.strip.len > 0 and cfg.basicAuth.strip.len > 0 and
    cfg.webhookSecret.strip.len > 0 and cfg.deviceId.strip.len > 0

func settingsComplete*(cfg: GowaConfig): bool =
  ## As settings compartilhadas (sem o slot, que é por número/bot).
  cfg.baseUrl.strip.len > 0 and cfg.basicAuth.strip.len > 0 and
    cfg.webhookSecret.strip.len > 0

# ── JID helpers ────────────────────────────────────────────────────────────────

func jidUser*(jid: string): string =
  ## A parte do usuário de um JID ("5511" de "5511@s.whatsapp.net").
  let at = jid.strip.find('@')
  if at >= 0: jid[0 ..< at] else: jid.strip

func phoneJid*(phone: string): string =
  ## O JID de telefone de um número ("5511" ou "5511@s.whatsapp.net").
  let raw = phone.strip
  let user = jidUser(if raw.startsWith('+'): raw[1 .. ^1] else: raw)
  user & "@s.whatsapp.net"

func isGroupJid*(jid: string): bool =
  jid.strip.endsWith("@g.us")

func isLidJid*(jid: string): bool =
  jid.strip.endsWith("@lid")

func recipientJid*(rawId: string): string =
  ## O JID de destino de um envio GOWA: um rawId LID (`<n>@lid`, de quem só
  ## tem LID) fica como está; um número vira `<n>@s.whatsapp.net`. Sem isto,
  ## um LID-only viraria um telefone inventado `<lid>@s.whatsapp.net`.
  let value = rawId.strip
  if value.endsWith("@lid") or value.endsWith("@s.whatsapp.net") or
     value.endsWith("@g.us"):
    value
  else:
    phoneJid(value)

func isPhoneJid*(jid: string): bool =
  jid.strip.endsWith("@s.whatsapp.net")

func gowaEndpointExposed*(url: string): bool =
  ## W4: o endpoint do GOWA com credenciais em claro fora do loopback.
  ## Loopback (127.0.0.1/localhost/::1) em http é o deployment esperado;
  ## https em qualquer host não vaza credencial; http remoto vaza.
  let value = url.strip
  if value.len == 0: return false
  let parsed = parseUri(value)
  if parsed.scheme.toLowerAscii == "https":
    return false
  let host = parsed.hostname.toLowerAscii
  host notin ["127.0.0.1", "localhost", "::1"]

proc parseGowaPairCode*(body: string): Result[string, string] =
  ## A resposta de login-with-code: results.pair_code é o código a digitar
  ## no celular (spec LoginWithCodeResponse/DeviceLoginWithCodeResponse).
  let node = try:
    parseJson(body)
  except CatchableError as e:
    return err("resposta de pareamento ilegível: " & e.msg)
  let code = node{"code"}.getStr("")
  if code.len > 0 and code != "SUCCESS":
    return err("GOWA " & code & ": " & node{"message"}.getStr(""))
  let pairCode = node{"results"}{"pair_code"}.getStr("")
  if pairCode.len == 0:
    return err("GOWA: pareamento sem código na resposta")
  ok(pairCode)

type
  GowaDeviceStatus* = object
    connected*: bool
    loggedIn*:  bool

proc parseGowaDeviceStatus*(body: string): Result[GowaDeviceStatus, string] =
  ## GET /devices/{id}/status (spec DeviceStatusResponse).
  let node = try:
    parseJson(body)
  except CatchableError as e:
    return err("status do GOWA ilegível: " & e.msg)
  let code = node{"code"}.getStr("")
  if code.len > 0 and code != "SUCCESS":
    return err("GOWA " & code & ": " & node{"message"}.getStr(""))
  ok(GowaDeviceStatus(connected: node{"results"}{"is_connected"}.getBool(false),
                      loggedIn: node{"results"}{"is_logged_in"}.getBool(false)))

proc parseGowaSendResponse*(body: string): Result[string, string] =
  ## O envelope SendResponse da spec: `code` SUCCESS com o id em
  ## `results.message_id`. Tolerante à forma da Cloud (`messages[0].id`),
  ## que os fakes antigos servem — o id é o que interessa.
  let node = try:
    parseJson(body)
  except CatchableError as e:
    return err("resposta do GOWA ilegível: " & e.msg)
  let code = node{"code"}.getStr("")
  if code.len > 0 and code != "SUCCESS":
    return err("GOWA " & code & ": " & node{"message"}.getStr(""))
  var id = node{"results"}{"message_id"}.getStr("")
  if id.len == 0:
    let msgs = node{"messages"}
    if msgs != nil and msgs.kind == JArray and msgs.len > 0:
      id = msgs[0]{"id"}.getStr("")
  if id.len == 0:
    return err("GOWA: resposta sem message id")
  ok(id)

# ── Webhook envelope parsing (E30.2) ───────────────────────────────────────────
## Fonte dos shapes: docs/webhook-payload.md do upstream na tag v9.10.0
## (fixtures derivadas em tests/fixtures/gowa/v9.10.0, provisórias).

type
  GowaMsgKind* = enum
    gmkText
    gmkMedia
    gmkDown    ## device.logged_out / temporary_ban / reachout_timelock
    gmkOther   ## ack, reaction, presence, malformado: sem turno

  GowaParseResult* = object
    kind*:             GowaMsgKind
    event*:            string
    slotId*:           string  ## session_id do slot; sem ele, o device_id (JID)
    deviceId*:         string  ## device_id do envelope (JID do número do device)
    sessionId*:        string
    rawId*:            string  ## telefone do remetente (dígitos); vazio se só LID
    lid*:              string  ## LID do remetente (user part), quando vem junto
    text*:             string  ## body (ou legenda da mídia)
    messageId*:        string
    chatJid*:          string
    isGroup*:          bool
    isFromMe*:         bool
    forwarded*:        bool    ## forwarding_score > 0
    replyToId*:        string
    mediaKind*:        InboundMediaKind
    mediaRef*:         string  ## path/URL da mídia como veio no payload
    mediaDurationSec*: int64
    downReason*:       string
    downDetail*:       string

func gowaMediaRef*(messageId, phoneJid: string): string =
  ## A referência de mídia que o drain carrega no mediaUrl: o endpoint de
  ## download do GOWA busca por message id + phone do chat.
  messageId & "|" & phoneJid

func parseGowaMediaRef*(mediaRef: string): tuple[messageId, phoneJid: string] =
  let bar = mediaRef.rfind('|')
  if bar < 0: return (mediaRef, "")
  (mediaRef[0 ..< bar], mediaRef[bar + 1 .. ^1])

const GowaMaxDownloadBytes* = 25 * 1024 * 1024  ## teto dos anexos de canal

func gowaDownloadTooLarge*(size: int64): bool =
  size > GowaMaxDownloadBytes

type
  GowaDownload* = object
    fileUrl*:   string
    filename*:  string
    fileSize*:  int64
    mediaType*: string

proc parseGowaDownloadResponse*(body: string): Result[GowaDownload, string] =
  ## O envelope do GET /message/{id}/download (spec): results traz
  ## file_url (sob /statics), filename, file_size e media_type.
  let node = try:
    parseJson(body)
  except CatchableError as e:
    return err("resposta de download do GOWA ilegível: " & e.msg)
  let code = node{"code"}.getStr("")
  if code.len > 0 and code != "SUCCESS":
    return err("GOWA " & code & ": " & node{"message"}.getStr(""))
  let r = node{"results"}
  let url = r{"file_url"}.getStr("")
  if url.len == 0:
    return err("GOWA: download sem file_url")
  ok(GowaDownload(fileUrl: url,
                  filename: r{"filename"}.getStr(""),
                  fileSize: r{"file_size"}.getInt(0),
                  mediaType: r{"media_type"}.getStr("")))

func gowaFileUrl*(baseUrl, fileUrl: string): string =
  ## O file_url da resposta pode vir com o host de dentro do container
  ## (ex.: localhost:3000 da spec): o daemon busca pelo caminho, na base
  ## configurada (loopback no deployment W4).
  let base = baseUrl.strip(leading = false, trailing = true, chars = {'/'})
  if fileUrl.startsWith("http://") or fileUrl.startsWith("https://"):
    let parsed = parseUri(fileUrl)
    var path = parsed.path
    if parsed.query.len > 0: path.add "?" & parsed.query
    base & path
  else:
    base & "/" & fileUrl.strip(leading = true, chars = {'/'})

func mediaKindOf(field: string; payload: JsonNode): InboundMediaKind =
  case field
  of "image": imkImage
  of "audio":
    # media_info.ptt marca nota de voz (caminho de STT dos demais canais).
    if payload{"media_info"}{"ptt"}.getBool(false): imkVoice else: imkAudio
  of "video": imkVideo
  of "document": imkDocument
  of "sticker": imkSticker
  else: imkUnknown

func mediaRefOf(node: JsonNode): string =
  if node == nil: return ""
  if node.kind == JString: return node.getStr("")
  let path = node{"path"}.getStr("")
  if path.len > 0: return path
  node{"url"}.getStr("")

func parseGowaEvent*(payload: JsonNode): GowaParseResult =
  ## Um envelope GOWA → resultado puro. Nunca falha: o que não é mensagem
  ## nem queda vira gmkOther (sem turno), como os status da Cloud API.
  if payload == nil or payload.kind != JObject:
    return GowaParseResult(kind: gmkOther)
  result.event = payload{"event"}.getStr("")
  result.deviceId = payload{"device_id"}.getStr("")
  result.sessionId = payload{"session_id"}.getStr("")
  result.slotId = if result.sessionId.len > 0: result.sessionId
                  else: result.deviceId
  let p = payload{"payload"}
  if p == nil or p.kind != JObject:
    result.kind = gmkOther
    return
  if result.event in ["device.logged_out", "device.temporary_ban",
                      "device.reachout_timelock"]:
    result.kind = gmkDown
    result.downReason = p{"reason"}.getStr("")
    result.downDetail = result.event & ": " & result.downReason
    if p{"code"}.getInt(0) != 0:
      result.downDetail.add " (code " & $p{"code"}.getInt(0) & ")"
    if p{"expires_at"}.getStr("").len > 0:
      result.downDetail.add "; expira em " & p{"expires_at"}.getStr("")
    return
  if result.event != "message":
    result.kind = gmkOther
    return
  result.messageId = p{"id"}.getStr("")
  result.chatJid = p{"chat_id"}.getStr("")
  result.isGroup = isGroupJid(result.chatJid)
  result.isFromMe = p{"is_from_me"}.getBool(false)
  result.forwarded = p{"forwarding_score"}.getInt(0) > 0
  result.replyToId = p{"replied_to_id"}.getStr("")
  result.text = p{"body"}.getStr("")
  let fromJid = p{"from"}.getStr("")
  let fromLid = p{"from_lid"}.getStr("")
  result.lid = if fromLid.len > 0: jidUser(fromLid)
               elif isLidJid(fromJid): jidUser(fromJid)
               else: ""
  result.rawId = if isPhoneJid(fromJid) or (fromJid.len > 0 and '@' notin fromJid):
                   jidUser(fromJid)
                 else: ""
  for field in ["image", "audio", "video", "document", "sticker"]:
    let node = p{field}
    if node != nil:
      result.kind = gmkMedia
      result.mediaKind = mediaKindOf(field, p)
      result.mediaRef = mediaRefOf(node)
      result.mediaDurationSec = p{"media_info"}{"seconds"}.getInt(0)
      if result.text.len == 0 and node.kind == JObject:
        result.text = node{"caption"}.getStr("")
      return
  if result.text.len == 0:
    result.text = p{"interactive_reply"}{"title"}.getStr("")
  result.kind = if result.text.len > 0: gmkText else: gmkOther
