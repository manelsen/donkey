## WhatsAppAdapter — ChannelPort for WhatsApp Cloud API (webhook).
##
## Receiving: Meta POSTs webhook events to the HTTP layer.
##   The HTTP layer calls pushEvent() with the parsed JSON payload.
##   The daemon calls tryRecvEvent() (non-blocking) in its main loop.
##
## Webhook verification: Meta sends a GET with hub.mode, hub.challenge,
##   hub.verify_token.
##   Call verifyChallenge(mode, challenge, token, configToken) — non-empty
##   result means echo the challenge back; return 403 otherwise.
##
## Sending: Meta Graph API POST /{phone-number-id}/messages with Bearer token.
##   Target is a WhatsApp phone number in international format (no +).
##
## Media: The adapter must resolve a media ID to a URL via the Media API
##   (GET /{media-id}) before the InboundMessage mediaUrl is useful.

import std/[base64, json, strutils, sysrand]
import ../../core/types
import ../../core/pipeops
import ../../core/media_download
import ../../domain/message
import ../../domain/media/inbound_pure
import ../../domain/channels/whatsapp_pure
import ../../domain/channels/gowa_pure

export gowa_pure
import ../../ports/http
import ../../ports/channel
import ../../domain/media/audio_pure   # buildMultipartBody
import ../filesystem/confined_read
import ../filesystem/paths
import ../http/std_http
import ../identity/identity_resolver
import ../../infra/event_queue
import ../../infra/thread_owner

export identity_resolver
export FileDownload

const
  WaApiBase*    = "https://graph.facebook.com/v19.0"
  WaMaxChars*   = 4096  ## Meta hard limit for text messages

# ── Public event type ──────────────────────────────────────────────────────────

type
  WaRawEventKind* = enum
    wrkText        ## text message
    wrkInteractive ## button_reply or list_reply
    wrkMedia       ## image / audio / video / document / sticker

  WaRawEvent* = object
    kind*:          WaRawEventKind
    waUserId*:      string  ## sender phone number (international, no +)
    text*:          string  ## body text, interactive id, or "" for media
    messageId*:     string  ## wamid — unique message id for dedup / ack
    phoneNumberId*: string  ## receiving business phone number id
    mediaId*:       string  ## non-empty for wrkMedia (resolve via Media API)
    mediaKind*:     InboundMediaKind  ## tipo classificado da mídia (E17.3)
    replyToId*:     string  ## the wamid this replies to, if any
    lid*:           string  ## GOWA (E30.2/W7): LID do remetente, quando veio junto
    forwarded*:     bool    ## GOWA: forwarding_score > 0 (marcado, E18.2)
    isGroup*:       bool    ## GOWA: chat_id @g.us
    mediaDurationSec*: int64  ## GOWA: media_info.seconds

# ── Module-level event queue ───────────────────────────────────────────────────

## Thread-safe: an `EventQueue` (shared memory, events moved, not copied),
## created with the module; the receiving thread pushes, the daemon loop polls.
var gWaEvents* = initEventQueue[WaRawEvent]("whatsapp")

## Quedas do device GOWA (device.logged_out/temporary_ban): quem drena é o
## drain do WhatsApp no laço (E31.3: status down + aviso por outro canal).
var gWaDownEvents* = initEventQueue[GowaParseResult]("whatsapp-gowa-down")

## Recent message texts by wamid, for reply context: received ones (the
## drain) and sent ones (sendChunk), both on the daemon loop.
var gRecentWaTexts {.threadvar.}: RecentWaTexts
var gRecentWaOwner: ThreadOwner

proc rememberWaText*(id, text: string) {.gcsafe.} =
  if gRecentWaOwner.isOwner("whatsapp recent texts"):
    gRecentWaTexts.remember(id, text)

proc quotedWaText*(id: string): string {.gcsafe.} =
  ## The text of the message `id`, when this daemon saw or sent it.
  if gRecentWaOwner.isOwner("whatsapp recent texts"):
    gRecentWaTexts.lookup(id)
  else: ""

# ── Inbound helpers (called by HTTP layer) ─────────────────────────────────────

proc verifyChallenge*(hubMode, hubChallenge, hubVerifyToken,
                      configToken: string): string =
  ## Returns the challenge string if hub.mode == "subscribe" and the token
  ## matches.  Empty string means reject the request (return HTTP 403).
  if hubMode == "subscribe" and hubVerifyToken == configToken:
    hubChallenge
  else:
    ""

proc pushEvent*(payload: JsonNode) =
  ## Parses an incoming WhatsApp Cloud API webhook payload and enqueues events.
  ## Ignores status updates and unknown message types.
  let msgs = payload |> parseWebhook
  for r in msgs:
    case r.kind
    of wmkText:
      gWaEvents.push(WaRawEvent(
        kind:          wrkText,
        waUserId:      r.rawId,
        text:          r.text,
        messageId:     r.messageId,
        phoneNumberId: r.phoneNumberId,
        replyToId:     r.replyToId,
      ))
    of wmkInteractive:
      gWaEvents.push(WaRawEvent(
        kind:          wrkInteractive,
        waUserId:      r.rawId,
        text:          r.text,
        messageId:     r.messageId,
        phoneNumberId: r.phoneNumberId,
        replyToId:     r.replyToId,
      ))
    of wmkMedia:
      gWaEvents.push(WaRawEvent(
        kind:          wrkMedia,
        waUserId:      r.rawId,
        text:          r.text,   ## a legenda, quando o tipo a traz (E17.3)
        messageId:     r.messageId,
        phoneNumberId: r.phoneNumberId,
        mediaId:       r.mediaId,
        mediaKind:     r.mediaKind,
        replyToId:     r.replyToId,
      ))
    of wmkUnknown:
      discard

proc pushGowaEvent*(payload: JsonNode; allowGroups: bool): GowaParseResult =
  ## E30.2: um envelope GOWA → fila de eventos ou de quedas.
  ## Grupo com a política desligada (W5) e mensagem nossa (W-I5) não entram
  ## em fila nenhuma: não viram turno nem identidade.
  result = parseGowaEvent(payload)
  case result.kind
  of gmkDown:
    gWaDownEvents.push(result)
  of gmkText, gmkMedia:
    if result.isFromMe:
      discard
    elif result.isGroup and not allowGroups:
      discard
    else:
      let isMedia = result.kind == gmkMedia
      gWaEvents.push(WaRawEvent(
        kind:         (if isMedia: wrkMedia else: wrkText),
        waUserId:     (if result.rawId.len > 0: result.rawId elif result.lid.len > 0: result.lid & "@lid" else: ""),
        lid:          result.lid,
        text:         result.text,
        messageId:    result.messageId,
        phoneNumberId: result.slotId,
        mediaId:      (if isMedia: gowaMediaRef(result.messageId, result.chatJid) else: ""),
        mediaKind:    result.mediaKind,
        replyToId:    result.replyToId,
        forwarded:    result.forwarded,
        isGroup:      result.isGroup,
        mediaDurationSec: result.mediaDurationSec,
      ))
  of gmkOther:
    discard

# ── WhatsAppAdapter ────────────────────────────────────────────────────────────

type
  WhatsAppAdapter* = object
    accessToken*:    string
    phoneNumberId*:  string   ## business phone number id for sending (Cloud);
                              ## no GOWA, o slot do device (chave de roteamento)
    apiBase*:        string   ## override for testing
    resolver*:       IdentityResolver
    http*:           StdHttpAdapter
    mode*:           WaMode   ## wamCloud (padrão) ou wamGowa (E30.1)
    gowaBaseUrl*:    string   ## endpoint do GOWA (W3: container próprio)
    gowaBasicAuth*:  string
    gowaDeviceId*:   string   ## slot no GOWA (X-Device-Id)
    allowGroups*:    bool     ## GOWA: grupo entra no turno (W5, padrão desligado)

func authHeader(a: WhatsAppAdapter): (string, string) =
  ("Authorization", "Bearer " & a.accessToken)

func base(a: WhatsAppAdapter): string =
  if a.apiBase.len > 0: a.apiBase else: WaApiBase

# ── REST response helpers ──────────────────────────────────────────────────────

proc parseWaBody(resp: HttpResponse): Result[JsonNode, string]
                {.gcsafe, raises: [].} =
  ## Validates HTTP status and returns the parsed JSON body.
  ## Designed for >>= chaining.
  if resp.status < 200 or resp.status >= 300:
    return err("WhatsApp HTTP " & $resp.status & ": " & resp.body)
  try:
    ok(parseJson(resp.body))
  except CatchableError as e:
    err(e.msg)

proc postJson(a: WhatsAppAdapter; path: string;
              body: JsonNode): Result[JsonNode, string] =
  ## POSTs JSON to a Meta Graph API endpoint; validates the response.
  let headers = @[a.authHeader(), ("Content-Type", "application/json")]
  a.http.post(a.base() & "/" & path, $body, headers) >>= parseWaBody

proc getJson(a: WhatsAppAdapter; path: string): Result[JsonNode, string] =
  ## GETs a Meta Graph API resource and returns the parsed JSON body.
  let headers = @[a.authHeader()]
  a.http.get(a.base() & "/" & path, headers) >>= parseWaBody

# ── Media URL resolution and download ──────────────────────────────────────────

proc resolveMediaUrl*(a: WhatsAppAdapter; mediaId: string): Result[string, string] =
  ## Resolves a WhatsApp media ID to a download URL via the Media API.
  ## GET /{media-id} → {"url": "https://..."}
  let j = ? a.getJson(mediaId)
  try:
    let url = j.getOrDefault("url").getStr("")
    if url.len == 0:
      return err("WhatsApp Media API: missing url field for id=" & mediaId)
    ok(url)
  except CatchableError as e:
    err(e.msg)

proc downloadMediaFile*(a: WhatsAppAdapter; mediaId: string): Result[seq[byte], string] =
  ## Resolves media ID and downloads the file content.
  ## Combines resolveMediaUrl with binary download.
  let url = ? a.resolveMediaUrl(mediaId)
  # WhatsApp media URLs need authorization header
  a.http.fetchBytes(url, @[a.authHeader()])

proc gowaHeaders(a: WhatsAppAdapter; contentType: string): seq[(string, string)] {.gcsafe.} =
  @[("Authorization", "Basic " & encode(a.gowaBasicAuth)),
    ("X-Device-Id", a.gowaDeviceId),
    ("Content-Type", contentType)]

proc downloadFile*(a: WhatsAppAdapter; mediaId: string): Result[FileDownload, string] =
  ## Downloads a WhatsApp media file by its media ID.
  ## Returns FileDownload with metadata and content.
  if a.mode == wamGowa:
    ## E30.4: o endpoint de download baixa no GOWA e devolve file_url sob
    ## /statics; o daemon busca esse arquivo (base configurada, W4) com o
    ## teto de anexo do canal decidido antes do fetch.
    let (messageId, phone) = parseGowaMediaRef(mediaId)
    if messageId.len == 0 or phone.len == 0:
      return err("WhatsApp GOWA: referência de mídia inválida: " & mediaId)
    let dlResp = a.http.get(a.gowaBaseUrl & "/message/" & messageId &
                            "/download?phone=" & phone,
                            a.gowaHeaders(""))
    if dlResp.isErr:
      return err(dlResp.error)
    if dlResp.get().status < 200 or dlResp.get().status >= 300:
      return err("GOWA download HTTP " & $dlResp.get().status & ": " &
                 dlResp.get().body)
    let dl = ? parseGowaDownloadResponse(dlResp.get().body)
    if gowaDownloadTooLarge(dl.fileSize):
      return err("WhatsApp GOWA: mídia maior que o limite do canal (25 MB)")
    let bytes = ? a.http.fetchBytes(gowaFileUrl(a.gowaBaseUrl, dl.fileUrl),
                                    a.gowaHeaders(""))
    if gowaDownloadTooLarge(bytes.len.int64):
      return err("WhatsApp GOWA: mídia maior que o limite do canal (25 MB)")
    return ok(FileDownload(
      fileName: (if dl.filename.len > 0: dl.filename else: messageId),
      fileSize: dl.fileSize,
      mimeType: extractMimeType(dl.filename),
      localPath: "",
      data: bytes,
    ))
  let data = ? a.downloadMediaFile(mediaId)
  
  # Try to get file metadata from Media API
  let infoResult = a.getJson(mediaId)
  var fileName = "whatsapp_" & mediaId
  var fileSize = data.len.int64
  var mimeType = "application/octet-stream"
  
  if infoResult.isOk:
    let info = infoResult.value
    fileName = info.getOrDefault("filename").getStr(fileName)
    fileSize = info.getOrDefault("file_size").getInt(fileSize).int64
    mimeType = info.getOrDefault("mime_type").getStr(mimeType)
  
  ok(FileDownload(
    fileName: fileName,
    fileSize: fileSize,
    mimeType: mimeType,
    localPath: "",
    data: data,
  ))

# ── ChannelPort procs ──────────────────────────────────────────────────────────

proc sendChunk(a: WhatsAppAdapter; toPhone, text: string): Result[void, string] =
  let sent = ? a.postJson(a.phoneNumberId & "/messages", %* {
    "messaging_product": "whatsapp",
    "to":   toPhone,
    "type": "text",
    "text": {"body": text},
  })
  ## Remembered by its wamid, so a reply to it can show what it said.
  let id = sent{"messages"}{0}{"id"}.getStr("")
  rememberWaText(id, text)
  ok()

proc sendMedia*(a: WhatsAppAdapter; toPhone, url, caption: string): Result[void, string] =
  ## Sends media (image, video, document, audio) to a WhatsApp user.
  ## URL can be HTTP(S) link or local file path.
  ## WhatsApp Cloud API supports sending media by URL or by uploading directly.
  let isImage = url.endsWith(".jpg") or url.endsWith(".jpeg") or
                url.endsWith(".png") or url.endsWith(".gif") or
                url.endsWith(".webp")
  let isVideo = url.endsWith(".mp4") or url.endsWith(".webm")
  let isAudio = url.endsWith(".mp3") or url.endsWith(".ogg") or url.endsWith(".wav")
  
  let mediaType = 
    if isImage: "image"
    elif isVideo: "video"
    elif isAudio: "audio"
    else: "document"
  
  var body = %* {
    "messaging_product": "whatsapp",
    "to": toPhone,
    "type": mediaType,
  }
  
  # Check if URL is HTTP(S) or local file path
  if url.startsWith("http://") or url.startsWith("https://"):
    body[mediaType] = %* {"link": url, "caption": caption}
  else:
    # For local files, we'd need to upload via Media API first
    # For now, fall back to sending URL as text
    return err("WhatsApp sendMedia: local file paths not yet supported, use HTTP URL: " & url)
  
  discard ? a.postJson(a.phoneNumberId & "/messages", body)
  ok()

proc sendLocalFile(a: WhatsAppAdapter; toPhone, path, mediaRoot, caption: string): Result[void, string] =
  ## A paddock file (E9, send_file), read only inside the paddock, uploaded
  ## to the media API and sent by id, within WhatsApp's limit for its kind.
  let safePath = ? resolveConfinedMediaPath(mediaRoot, path)
  var opened = ? openPathComponent(mediaRoot, safePath)
  let media = waMediaKind(opened.name)
  let data = opened.readPathComponent(media.limit)
  opened.closeComponent()
  let bytes = ? data
  var raw: array[16, byte]
  if not urandom(raw): return err("WhatsApp: no randomness for the upload boundary")
  var boundary = "donkey-"
  for b in raw: boundary.add b.toHex(2).toLowerAscii
  let mime = extractMimeType(opened.name)
  let resp = ? a.http.post(a.base() & "/" & a.phoneNumberId & "/media",
    buildMultipartBody(boundary, "file", opened.name, mime, bytes,
                       @[("messaging_product", "whatsapp"), ("type", mime)]),
    @[a.authHeader(), ("Content-Type", "multipart/form-data; boundary=" & boundary)])
  if resp.status < 200 or resp.status >= 300:
    return err("WhatsApp media upload HTTP " & $resp.status)
  let id = ? parseMediaId(resp.body)
  discard ? a.postJson(a.phoneNumberId & "/messages",
                       mediaMessageBody(toPhone, media.kind, id, opened.name, caption))
  ok()

# ── GOWA sending (E30.3/W8) ───────────────────────────────────────────────────


proc gowaPost(a: WhatsAppAdapter; path, body, contentType: string):
    Result[string, string] =
  ## POST no GOWA; devolve o message id do envelope SendResponse.
  let resp = a.http.post(a.gowaBaseUrl & path, body, a.gowaHeaders(contentType))
  if resp.isErr:
    return err(resp.error)
  if resp.get().status < 200 or resp.get().status >= 300:
    return err("GOWA HTTP " & $resp.get().status & ": " & resp.get().body)
  parseGowaSendResponse(resp.get().body)

proc sendGowaChunk(a: WhatsAppAdapter; toPhone, text, replyTo: string):
    Result[void, string] =
  var body = %* {"phone": recipientJid(toPhone), "message": text}
  if replyTo.len > 0:
    body["reply_message_id"] = %replyTo
  let id = ? a.gowaPost("/send/message", $body, "application/json")
  rememberWaText(id, text)
  ok()

proc gowaMediaEndpoint(kind: string): tuple[path, field: string] =
  case kind
  of "image": ("/send/image", "image")
  of "audio": ("/send/audio", "audio")
  else: ("/send/file", "file")

proc sendGowaLocalFile(a: WhatsAppAdapter; toPhone, path, mediaRoot,
                       caption: string): Result[void, string] =
  ## Como o sendLocalFile da Cloud (confinado, com limite por tipo), mas o
  ## upload é multipart direto do GOWA — áudio .ogg sai como nota de voz.
  let safePath = ? resolveConfinedMediaPath(mediaRoot, path)
  var opened = ? openPathComponent(mediaRoot, safePath)
  let fileName = opened.name
  let media = waMediaKind(fileName)
  let data = opened.readPathComponent(media.limit)
  opened.closeComponent()
  let bytes = ? data
  var raw: array[16, byte]
  if not urandom(raw): return err("WhatsApp GOWA: no randomness for the upload boundary")
  var boundary = "donkey-"
  for b in raw: boundary.add b.toHex(2).toLowerAscii
  let mime = extractMimeType(fileName)
  let (endpoint, field) = gowaMediaEndpoint(media.kind)
  var fields: seq[(string, string)] = @[("phone", recipientJid(toPhone))]
  if caption.len > 0:
    fields.add ("caption", caption)
  if media.kind == "audio":
    fields.add ("ptt", if fileName.toLowerAscii.endsWith(".ogg"): "true" else: "false")
  discard ? a.gowaPost(endpoint,
    buildMultipartBody(boundary, field, fileName, mime, bytes, fields),
    "multipart/form-data; boundary=" & boundary)
  ok()

proc sendGowaMediaUrl(a: WhatsAppAdapter; toPhone, url, caption: string):
    Result[void, string] =
  ## Link público de mídia: o GOWA busca a URL (campos *_url da spec).
  let lower = url.toLowerAscii
  var body = %* {"phone": recipientJid(toPhone)}
  if caption.len > 0:
    body["caption"] = %caption
  var endpoint = "/send/file"
  if lower.endsWith(".jpg") or lower.endsWith(".jpeg") or lower.endsWith(".png") or
     lower.endsWith(".gif") or lower.endsWith(".webp"):
    endpoint = "/send/image"
    body["image_url"] = %url
  elif lower.endsWith(".mp3") or lower.endsWith(".ogg") or lower.endsWith(".wav"):
    endpoint = "/send/audio"
    body["audio_url"] = %url
    body["ptt"] = %lower.endsWith(".ogg")
  else:
    body["file_url"] = %url
  discard ? a.gowaPost(endpoint, $body, "application/json")
  ok()

proc send*(a: WhatsAppAdapter; msg: OutboundMessage): Result[void, string] =
  ## Sends a message to the user's WhatsApp phone number.
  ## Splits messages longer than WaMaxChars into multiple sends.
  ## If msg.mediaUrl is set, sends as media instead of text.
  if a.mode == wamGowa:
    # E30.3: o mesmo contrato da Cloud (divisão, link, arquivo do paddock),
    # falando com o GOWA; sem janela de 24h (W8) e nota de voz nativa.
    let gowaPhone = a.resolver.reverseChannel(msg.userId, ckWhatsApp)
    if gowaPhone.len == 0:
      return err("WhatsAppAdapter.send: no WhatsApp ID for user " & $msg.userId)
    if msg.mediaUrl.len > 0:
      if msg.mediaUrl.startsWith("http://") or msg.mediaUrl.startsWith("https://"):
        return a.sendGowaMediaUrl(gowaPhone, msg.mediaUrl, msg.text)
      if a.sendGowaLocalFile(gowaPhone, msg.mediaUrl, msg.mediaRoot, msg.text).isOk:
        return ok()
      return a.sendGowaChunk(gowaPhone,
        (if msg.text.len > 0: msg.text & "\n\n" else: "") &
        "(o arquivo não pôde ser enviado)", msg.replyTo)
    for chunk in splitChunks(msg.text, WaMaxChars):
      ? a.sendGowaChunk(gowaPhone, chunk, msg.replyTo)
    return ok()
  let waPhone = a.resolver.reverseChannel(msg.userId, ckWhatsApp)
  if waPhone.len == 0:
    return err("WhatsAppAdapter.send: no WhatsApp ID for user " & $msg.userId)
  
  # Send media if URL is provided: a link as is, a paddock file uploaded
  if msg.mediaUrl.len > 0:
    if msg.mediaUrl.startsWith("http://") or msg.mediaUrl.startsWith("https://"):
      return a.sendMedia(waPhone, msg.mediaUrl, msg.text)
    if a.sendLocalFile(waPhone, msg.mediaUrl, msg.mediaRoot, msg.text).isOk:
      return ok()
    ## Never the path: a neutral note instead of the file.
    return a.sendChunk(waPhone, (if msg.text.len > 0: msg.text & "\n\n" else: "") &
                                "(o arquivo não pôde ser enviado)")
  
  for chunk in splitChunks(msg.text, WaMaxChars):
    ? a.sendChunk(waPhone, chunk)
  ok()

proc sendToPhone*(a: WhatsAppAdapter;
                  toPhone, text: string): Result[void, string] =
  ## Sends a message directly to a WhatsApp phone number.
  ## Used by the runtime for event-context replies.
  for chunk in splitChunks(text, WaMaxChars):
    ? a.sendChunk(toPhone, chunk)
  ok()

proc extractMsgId(j: JsonNode): Result[string, string]
                 {.gcsafe, raises: [].} =
  ## Extracts the wamid from a messages API response. Designed for >>= chaining.
  try:
    let msgs = j.getOrDefault("messages")
    if msgs == nil or msgs.kind != JArray or msgs.len == 0:
      return err("WhatsApp send response: no messages array")
    ok(msgs[0].getOrDefault("id").getStr(""))
  except CatchableError as e:
    err(e.msg)

proc sendReturnId*(a: WhatsAppAdapter; msg: OutboundMessage): Result[string, string] =
  ## Sends a single chunk and returns the wamid (message id).
  ## Used by the streaming machinery for subsequent edits.
  if a.mode == wamGowa:
    let gowaPhone = a.resolver.reverseChannel(msg.userId, ckWhatsApp)
    if gowaPhone.len == 0:
      return err("WhatsAppAdapter.sendReturnId: no WhatsApp ID for " & $msg.userId)
    let chunks = splitChunks(msg.text, WaMaxChars)
    if chunks.len == 0:
      return err("WhatsAppAdapter.sendReturnId: empty text")
    var body = %* {"phone": recipientJid(gowaPhone), "message": chunks[0]}
    if msg.replyTo.len > 0:
      body["reply_message_id"] = %msg.replyTo
    return a.gowaPost("/send/message", $body, "application/json")
  let waPhone = a.resolver.reverseChannel(msg.userId, ckWhatsApp)
  if waPhone.len == 0:
    return err("WhatsAppAdapter.sendReturnId: no WhatsApp ID for " & $msg.userId)
  let cloudChunks = splitChunks(msg.text, WaMaxChars)
  if cloudChunks.len == 0:
    return err("WhatsAppAdapter.sendReturnId: empty text")
  let chunk = cloudChunks[0]
  a.postJson(a.phoneNumberId & "/messages", %* {
    "messaging_product": "whatsapp",
    "to":   waPhone,
    "type": "text",
    "text": {"body": chunk},
  }) >>= extractMsgId

proc requestPairingCode*(a: WhatsAppAdapter; phone: string): Result[string, string] =
  ## E31.3: um código novo de pareamento para o slot, no aviso de queda
  ## (POST /devices/{slot}/login/code?phone=… da spec).
  if a.mode != wamGowa:
    return err("pareamento por código é do modo GOWA")
  let digits = block:
    var acc = ""
    for c in jidUser(phone.strip):
      if c in {'0'..'9'}: acc.add c
    acc
  if digits.len == 0:
    return err("telefone inválido para pareamento: " & phone)
  let resp = a.http.post(a.gowaBaseUrl & "/devices/" & a.gowaDeviceId &
                         "/login/code?phone=" & digits, "",
                         a.gowaHeaders("application/json"))
  if resp.isErr:
    return err(resp.error)
  if resp.get().status < 200 or resp.get().status >= 300:
    return err("GOWA HTTP " & $resp.get().status & ": " & resp.get().body)
  parseGowaPairCode(resp.get().body)

proc ackGowa*(a: WhatsAppAdapter; senderPhone, messageId: string) =
  ## Marca como lida no GOWA (POST /message/{id}/read); erro não bloqueia.
  if a.mode != wamGowa:
    return
  discard a.gowaPost("/message/" & messageId & "/read",
                     $(%* {"phone": recipientJid(senderPhone)}), "application/json")

proc ack*(a: WhatsAppAdapter; phoneNumberId, messageId: string) =
  ## Marks a message as read via the Messages API status update.
  ## Errors are silently ignored — ack failures must not block processing.
  if a.mode == wamGowa:
    return  ## E30.3 liga o /message/{id}/read do GOWA
  discard a.postJson(phoneNumberId & "/messages", %* {
    "messaging_product": "whatsapp",
    "status": "read",
    "message_id": messageId,
  })

# ── Queue management ───────────────────────────────────────────────────────────

proc openQueue*(a: WhatsAppAdapter) =
  ## Kept for the startup sequence: the queue already exists with the module.
  discard

proc tryRecvEvent*(a: WhatsAppAdapter): (bool, WaRawEvent) =
  ## Non-blocking poll for webhook events. Returns (false, default) when empty.
  gWaEvents.tryTake()

# ── Constructor ────────────────────────────────────────────────────────────────

proc newWhatsAppAdapter*(accessToken:   string;
                         phoneNumberId: string;
                         identityPath:  string;
                         apiBase        = ""): WhatsAppAdapter =
  WhatsAppAdapter(
    accessToken:   accessToken,
    phoneNumberId: phoneNumberId,
    apiBase:       apiBase,
    resolver:      newIdentityResolver(identityPath),
    http:          newStdHttpAdapter(),
  )

proc newGowaWhatsAppAdapter*(baseUrl, basicAuth, deviceId: string;
                             identityPath: string;
                             allowGroups = false): WhatsAppAdapter =
  ## Um número via GOWA (E30.1/W2): o slot é o device_id do envio e a chave
  ## de roteamento (phoneNumberId carrega o slot, como botForNumber espera).
  WhatsAppAdapter(
    phoneNumberId: deviceId,
    resolver:      newIdentityResolver(identityPath),
    http:          newStdHttpAdapter(),
    mode:          wamGowa,
    gowaBaseUrl:   baseUrl.strip(leading = false, trailing = true, chars = {'/'}),
    gowaBasicAuth: basicAuth,
    gowaDeviceId:  deviceId,
    allowGroups:   allowGroups,
  )

proc pushGowaEvent*(a: WhatsAppAdapter; payload: JsonNode): GowaParseResult =
  ## A versão do adapter: a política de grupo é a dele (W5).
  pushGowaEvent(payload, a.allowGroups)

proc tryRecvDownEvent*(a: WhatsAppAdapter): (bool, GowaParseResult) =
  ## Non-blocking poll da fila de quedas do GOWA (E31.3 consome no drain).
  gWaDownEvents.tryTake()
