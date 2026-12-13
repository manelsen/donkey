## telegram_pure.nim — pure parsing of Telegram Bot API update objects.
##
## No I/O, no side effects. All parsing functions are `func`.
##
## Topology (pipeops):
##   |>    — unary pure transform  (upd |> parseUpdate)
##   |>->  — last-arg pipe         (tgMsg |>-> extractTextFrom)
##   >>=   — Result chain          (parseResult >>= validateContent)
##
## Contract:
##   1. parseUpdate(JsonNode) → TgParseResult        (single update)
##   2. parseUpdates(JsonNode) → seq[TgParseResult]  (batch, filters unknowns)
##   3. toInbound(r, userId, mediaUrl) → InboundMessage
##   4. maxNextOffset(JsonNode, int64) → int64        (next polling offset)

import std/[json, strutils]
import ../../core/pipeops
import ../../domain/message
import ../media/inbound_pure

# ── Domain types ──────────────────────────────────────────────────────────────

type
  TgUpdateKind* = enum
    tukMessage        ## regular text / caption message
    tukCallbackQuery  ## inline keyboard button press
    tukUnknown        ## unsupported / no actionable content

  TgParseResult* = object
    kind*:        TgUpdateKind
    rawId*:       string   ## channel_user_id (before identity resolution)
    sessionKey*:  string   ## group: chat.id; private: from.id
    text*:        string   ## message text or /callback <data>
    channelId*:   string   ## message_id for ack / dedup
    callbackId*:  string   ## callback_query.id (non-empty → must ack)
    hasMedia*:    bool     ## true when a photo/document/voice is attached
    mediaFileId*: string   ## Telegram file_id for download (if hasMedia)
    mediaFileName*: string ## original document name, when provided
    mediaMimeType*: string ## original MIME type, when provided
    mediaKind*:   InboundMediaKind  ## tipo classificado (E17.2); imkUnknown sem mídia
    mediaDurationSec*: int64        ## duração de voz/áudio/vídeo, quando declarada
    isForwarded*: bool              ## forward_origin (novo) ou forward_from/date (legado)
    mediaGroupId*: string  ## album id, when the message belongs to one
    threadId*:    string   ## message_thread_id for forum topics
    isGroup*:     bool     ## true for group/supergroup chats
    chatId*:      string   ## source chat id (group id in groups)
    quotedText*:  string   ## the message replied to (or the selected quote)

# ── Internal pure helpers ─────────────────────────────────────────────────────

func idAsString(node: JsonNode; key: string): string =
  ## Telegram sends ids as numbers; some fields accept a string too.
  let value = node.getOrDefault(key)
  if value.isNil:
    return ""
  case value.kind
  of JInt: $value.getInt
  of JString: value.getStr
  else: ""

func extractTextFrom(node: JsonNode): string =
  ## Returns "text" field, or "caption" for media messages.
  let t = node.getOrDefault("text").getStr("")
  if t.len > 0: t
  else: node.getOrDefault("caption").getStr("")

func senderId(tgMsg: JsonNode): int64 =
  ## Behavior derived from hermes-agent (MIT) fix 1a9a2d7fe8; see
  ## docs/hermes-mining/telegram/CASES.md#tg-004
  ##
  ## `from` is optional: anonymous admins in groups and channel posts arrive
  ## without it. Falling back to the chat id keeps the update addressable
  ## instead of raising on a missing key.
  ## Anonymous admins carry `sender_chat` (the channel behind the admin) and a
  ## synthetic `from` (GroupAnonymousBot). `sender_chat.id` is the author, not
  ## the destination: in a discussion group the reply must go to `chat.id`.
  let senderChat = tgMsg.getOrDefault("sender_chat")
  if senderChat != nil and senderChat.kind == JObject:
    let chatNode = tgMsg.getOrDefault("chat")
    if chatNode != nil and chatNode.kind == JObject:
      let chatId = chatNode.getOrDefault("id")
      if chatId != nil and chatId.kind == JInt:
        return chatId.getBiggestInt
  let fromNode = tgMsg.getOrDefault("from")
  if fromNode != nil and fromNode.kind == JObject:
    let id = fromNode.getOrDefault("id")
    if id != nil and id.kind == JInt:
      return id.getBiggestInt
  let chatNode = tgMsg.getOrDefault("chat")
  if chatNode != nil and chatNode.kind == JObject:
    let id = chatNode.getOrDefault("id")
    if id != nil and id.kind == JInt:
      return id.getBiggestInt
  0

func extractChatKey(tgMsg: JsonNode): string =
  ## Returns the session key: chat.id for groups, from.id for private chats.
  ## Group keying lets all members of a group share one session.
  let chatType = tgMsg["chat"].getOrDefault("type").getStr("private")
  let chatId   = tgMsg["chat"]["id"].getBiggestInt()
  let fromId   = senderId(tgMsg)
  if chatType in ["group", "supergroup"]: $chatId else: $fromId

type
  MediaPick = object
    fileId, name, mime: string
    kind: InboundMediaKind
    durationSec: int64

func pickMedia(tgMsg: JsonNode): MediaPick =
  ## A melhor mídia da mensagem (E17.2): foto (maior variante), documento,
  ## voz, áudio, vídeo, nota de vídeo, figurinha ou animação — o tipo vai
  ## classificado, para a nota do turno dizer o que chegou.
  if tgMsg.hasKey("photo"):
    let photos = tgMsg["photo"]
    if photos.kind == JArray and photos.len > 0:
      return MediaPick(fileId: photos[^1].getOrDefault("file_id").getStr(""),
                       name: "photo.jpg", mime: "image/jpeg", kind: imkImage)
  if tgMsg.hasKey("document"):
    let doc = tgMsg["document"]
    let mime = doc.getOrDefault("mime_type").getStr("")
    let name = doc.getOrDefault("file_name").getStr("")
    return MediaPick(fileId: doc.getOrDefault("file_id").getStr(""),
                     name: (if name.len > 0: name else: "document"), mime: mime,
                     kind: mediaKindOf(mime, name),
                     durationSec: doc.getOrDefault("duration").getInt)
  if tgMsg.hasKey("voice"):
    let v = tgMsg["voice"]
    return MediaPick(fileId: v.getOrDefault("file_id").getStr(""),
                     name: "voice.ogg", mime: "audio/ogg", kind: imkVoice,
                     durationSec: v.getOrDefault("duration").getInt)
  if tgMsg.hasKey("audio"):
    let a = tgMsg["audio"]
    let mime = a.getOrDefault("mime_type").getStr("")
    let name = a.getOrDefault("file_name").getStr("")
    return MediaPick(fileId: a.getOrDefault("file_id").getStr(""),
                     name: (if name.len > 0: name else: "audio"), mime: mime,
                     kind: imkAudio,
                     durationSec: a.getOrDefault("duration").getInt)
  if tgMsg.hasKey("video"):
    let v = tgMsg["video"]
    return MediaPick(fileId: v.getOrDefault("file_id").getStr(""),
                     name: v.getOrDefault("file_name").getStr(""),
                     mime: v.getOrDefault("mime_type").getStr(""),
                     kind: imkVideo,
                     durationSec: v.getOrDefault("duration").getInt)
  if tgMsg.hasKey("video_note"):
    let v = tgMsg["video_note"]
    return MediaPick(fileId: v.getOrDefault("file_id").getStr(""),
                     name: "video_note.mp4", mime: "video/mp4", kind: imkVideo,
                     durationSec: v.getOrDefault("duration").getInt)
  if tgMsg.hasKey("sticker"):
    let s = tgMsg["sticker"]
    return MediaPick(fileId: s.getOrDefault("file_id").getStr(""),
                     name: "sticker.webp", mime: "image/webp", kind: imkSticker)
  if tgMsg.hasKey("animation"):
    let a = tgMsg["animation"]
    let mime = a.getOrDefault("mime_type").getStr("")
    let name = a.getOrDefault("file_name").getStr("")
    return MediaPick(fileId: a.getOrDefault("file_id").getStr(""),
                     name: (if name.len > 0: name else: "animation.gif"),
                     mime: (if mime.len > 0: mime else: "image/gif"),
                     kind: imkImage,
                     durationSec: a.getOrDefault("duration").getInt)
  MediaPick(kind: imkUnknown)

func specialNote(tgMsg: JsonNode): string =
  ## Localização, contato e enquete não têm arquivo: o que chega ao turno
  ## é a nota do E17.1 com o próprio dado (M1: nada some em silêncio).
  if tgMsg.hasKey("location"):
    let loc = tgMsg["location"]
    var detail = $loc.getOrDefault("latitude").getFloat &
                 ", " & $loc.getOrDefault("longitude").getFloat
    let venue = loc.getOrDefault("venue")
    let title = venue.getOrDefault("title").getStr("")
    let address = venue.getOrDefault("address").getStr("")
    if title.len > 0 or address.len > 0:
      detail.add " (" & title &
        (if address.len > 0: (if title.len > 0: ", " else: "") & address else: "") & ")"
    return mediaNote(InboundMedia(kind: imkLocation, detail: detail))
  if tgMsg.hasKey("contact"):
    let c = tgMsg["contact"]
    var detail = (c.getOrDefault("first_name").getStr("") & " " &
                  c.getOrDefault("last_name").getStr("")).strip
    let phone = c.getOrDefault("phone_number").getStr("")
    if phone.len > 0:
      if detail.len > 0: detail.add ", "
      detail.add phone
    if detail.len > 0:
      return mediaNote(InboundMedia(kind: imkContact, detail: detail))
  if tgMsg.hasKey("poll"):
    let p = tgMsg["poll"]
    var options: seq[string]
    for o in p.getOrDefault("options"):
      options.add o.getOrDefault("text").getStr("")
    let question = p.getOrDefault("question").getStr("")
    if question.len > 0:
      let detail = question & " (" & options.join(", ") & ")"
      return mediaNote(InboundMedia(kind: imkPoll, detail: detail))
  ""

# ── Public pure API ───────────────────────────────────────────────────────────

func isBotUpdate*(upd: JsonNode): bool =
  ## Behavior derived from hermes-agent (MIT) fix fbfe294882; see
  ## docs/hermes-mining/telegram/CASES.md#tg-003
  ##
  ## getUpdates delivers messages written by other bots in groups and can
  ## re-deliver the bot's own messages. Treating them as user input creates
  ## loops and answers nobody.
  let sender =
    if upd.hasKey("message"): upd["message"].getOrDefault("from")
    elif upd.hasKey("callback_query"): upd["callback_query"].getOrDefault("from")
    else: nil
  if sender.isNil or sender.kind != JObject:
    return false
  if not sender.getOrDefault("is_bot").getBool(false):
    return false
  ## Anonymous admins arrive as a synthetic bot user (GroupAnonymousBot) but
  ## carry `sender_chat`: the message is from a human admin, not from a bot.
  let msgNode = if upd.hasKey("message"): upd.getOrDefault("message") else: nil
  if msgNode != nil and msgNode.kind == JObject and msgNode.hasKey("sender_chat"):
    return false
  true

func parseUpdate*(upd: JsonNode): TgParseResult =
  ## Parses a single Telegram update object into a TgParseResult.
  ## Returns tukUnknown for updates with no actionable content.
  ##
  ## Usage:  let r = upd |> parseUpdate
  if upd.hasKey("callback_query"):
    let cq     = upd["callback_query"]
    let fromId = cq["from"]["id"].getBiggestInt()
    let cqMsg  = cq.getOrDefault("message")
    let msgId  = if cqMsg.isNil: "" else: cqMsg.idAsString("message_id")
    let threadId = if cqMsg.isNil: "" else: cqMsg.idAsString("message_thread_id")
    let chatId =
      if cqMsg.isNil: ""
      else: cqMsg.getOrDefault("chat").idAsString("id")
    let cqChatType =
      if cqMsg.isNil: "private"
      else: cqMsg.getOrDefault("chat").getOrDefault("type").getStr("private")
    return TgParseResult(
      kind:       tukCallbackQuery,
      rawId:      $fromId,
      sessionKey: $fromId,
      text:       "/callback " & cq["data"].getStr(""),
      channelId:  msgId,
      callbackId: cq["id"].getStr(""),
      threadId:   threadId,
      chatId:     chatId,
      isGroup:    cqChatType in ["group", "supergroup"],
    )

  if upd.hasKey("message"):
    let tgMsg   = upd["message"]
    if isBotUpdate(upd):
      return TgParseResult(kind: tukUnknown)
    let fromId  = senderId(tgMsg)
    var text      = tgMsg |> extractTextFrom
    let pick      = pickMedia(tgMsg)
    let mediaId   = pick.fileId
    let mediaName = pick.name
    let mediaMime = pick.mime
    if text.len == 0 and mediaId.len == 0:
      text = specialNote(tgMsg)   ## localização/contato/enquete viram nota (M1)
    let isForwarded = tgMsg.hasKey("forward_origin") or
                      tgMsg.hasKey("forward_from") or tgMsg.hasKey("forward_date")
    let sessKey   = tgMsg |> extractChatKey
    let chanId    = $tgMsg["message_id"].getInt()
    let chatType  = tgMsg["chat"].getOrDefault("type").getStr("private")
    let threadId  = tgMsg.idAsString("message_thread_id")
    let groupId   = tgMsg.idAsString("media_group_id")
    ## What this replies to: the part the person selected (`quote`), else
    ## the whole message. In a forum topic every message "replies" to the
    ## topic's creation, which is no quote.
    let replied = tgMsg.getOrDefault("reply_to_message")
    let selected = tgMsg.getOrDefault("quote").getOrDefault("text").getStr("")
    let quotedText =
      if selected.len > 0: selected
      elif replied.isNil or replied.hasKey("forum_topic_created"): ""
      else: replied |> extractTextFrom
    ## Skip updates that carry neither text nor a recognisable attachment.
    if text.len == 0 and mediaId.len == 0:
      return TgParseResult(kind: tukUnknown)
    return TgParseResult(
      kind:          tukMessage,
      rawId:         $fromId,
      sessionKey:    sessKey,
      text:          text,
      channelId:     chanId,
      hasMedia:      mediaId.len > 0,
      mediaFileId:   mediaId,
      mediaFileName: mediaName,
      mediaMimeType: mediaMime,
      mediaKind:     pick.kind,
      mediaDurationSec: pick.durationSec,
      isForwarded:   isForwarded,
      mediaGroupId:  groupId,
      threadId:      threadId,
      isGroup:       chatType in ["group", "supergroup"],
      chatId:        $tgMsg["chat"]["id"].getBiggestInt(),
      quotedText:    quotedText,
    )

  TgParseResult(kind: tukUnknown)

func parseUpdates*(updates: JsonNode): seq[TgParseResult] =
  ## Parses a getUpdates "result" array.
  ## Filters out tukUnknown entries; only actionable updates are returned.
  ##
  ## Usage:  let results = parsed["result"] |> parseUpdates
  for upd in updates:
    let r = upd |> parseUpdate
    if r.kind != tukUnknown:
      result.add(r)

func toInbound*(r: TgParseResult; userId: UserId;
                mediaUrl = ""): InboundMessage =
  ## Converts a TgParseResult + resolved UserId into an InboundMessage.
  ## `mediaUrl` is the resolved download URL (empty when no attachment).
  InboundMessage(
    userId:       userId,
    channel:      ckTelegram,
    channelId:    r.channelId,
    rawChannelId: r.rawId,
    callbackId:   r.callbackId,
    text:         r.text,
    mediaUrl:     mediaUrl,
    mediaFileName: r.mediaFileName,
    mediaMimeType: r.mediaMimeType,
    mediaKind:     r.mediaKind,
    mediaDurationSec: r.mediaDurationSec,
    isForwarded:   r.isForwarded,
    isGroup:       r.isGroup,
    mediaGroupId:  r.mediaGroupId,
    threadId:      r.threadId,
    chatId:        r.chatId,
    quotedText:    r.quotedText,
  )

func maxNextOffset*(currentOffset: int64; updates: JsonNode): int64 =
  ## Returns the next polling offset (max update_id + 1).
  ## Returns currentOffset unchanged when the result array is empty.
  ##
  ## Usage:  a.offset = parsed["result"] |>-> maxNextOffset(a.offset)
  var maxId = currentOffset - 1
  for upd in updates:
    let uid = upd["update_id"].getBiggestInt()
    if uid > maxId: maxId = uid
  if maxId >= currentOffset: maxId + 1 else: currentOffset

func hasCallbackId*(r: TgParseResult): bool =
  ## True when the update is a callback_query that requires an ack.
  r.kind == tukCallbackQuery and r.callbackId.len > 0

func telegramReplyTarget*(chatId, messageId, threadId: string): string =
  ## Behavior derived from hermes-agent (MIT) fix 928bb16da1; see
  ## docs/hermes-mining/telegram/CASES.md#tg-025
  ##
  ## A reply needs the destination chat, the message to anchor on and, in a
  ## forum topic, the thread. The three travel as one opaque channel target so
  ## the rest of the app keeps treating `replyTo` as a single string — and the
  ## chat travels with the message instead of being inferred from the user.
  result = if chatId.len > 0: chatId & "#c" & messageId else: messageId
  if threadId.len > 0:
    result.add("#t" & threadId)

func splitTelegramReplyTarget*(target: string):
    tuple[chatId, messageId, threadId: string] =
  ## Splits the composite produced by `telegramReplyTarget`. A legacy target
  ## without the markers yields an empty chat id.
  var rest = target
  var threadId = ""
  let threadAt = rest.find("#t")
  if threadAt >= 0:
    threadId = rest[threadAt + 2 .. ^1]
    rest = rest[0 ..< threadAt]
  let chatAt = rest.find("#c")
  if chatAt < 0:
    return ("", rest, threadId)
  (rest[0 ..< chatAt], rest[chatAt + 2 .. ^1], threadId)
