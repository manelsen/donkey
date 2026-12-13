## SlackAdapter — ChannelPort for Slack Events API (webhook / Socket Mode).
##
## Receiving: Events arrive via HTTP POST from Slack to a webhook endpoint.
##   The HTTP layer calls pushEvent() with the parsed JSON payload.
##   The daemon calls tryRecvEvent() (non-blocking) in its main loop.
##
## URL verification: Slack sends a url_verification challenge on first setup.
##   Call parseChallenge(payload) — non-empty result means echo it back as-is.
##
## Sending: Slack Web API POST /api/chat.postMessage using bot token.
##   DM channel IDs are fetched on first send via conversations.open and cached.
##
## Slash commands arrive form-encoded; the HTTP layer must JSON-encode them and
## set "type": "slash_command" before calling pushEvent().

import std/[json, strutils, tables, times]
import ../../core/types
import ../../core/pipeops
import ../../domain/message
import ../../domain/channels/slack_pure
import ../../ports/channel
import ../../ports/http
import ../filesystem/confined_read
import ../filesystem/paths
import ../http/std_http
import ../identity/identity_resolver
import ../../infra/event_queue
import ../../core/channels/recent_ids

export identity_resolver

const
  SlackApiBase*  = "https://slack.com/api"
  SlackMaxChars* = 3000   ## practical per-message limit (avoids block API)

# ── Public event type ─────────────────────────────────────────────────────────

type
  SlackRawEventKind* = enum
    srMessage      ## regular message or app_mention → feed to session
    srSlashCommand ## slash command (text = "/command args")
    srBlockAction  ## block action (text = "actionId:value")

  SlackRawEvent* = object
    kind*:        SlackRawEventKind
    slackUserId*: string
    text*:        string
    channelId*:   string
    teamId*:      string
    eventId*:     string  ## Events API event_id, used for deduplication
    eventTs*:     string  ## message timestamp, unique per event
    responseUrl*: string  ## non-empty for slash commands and block actions
    triggerId*:   string
    files*:       seq[SlackFile]  ## anexos da mensagem (E17.4)

# ── Module-level event queue ──────────────────────────────────────────────────

## Thread-safe: an `EventQueue` (shared memory, events moved, not copied),
## created with the module; the receiving thread pushes, the daemon loop polls.
var gSlackEvents* = initEventQueue[SlackRawEvent]("slack")

# ── Inbound helpers (called by HTTP layer) ────────────────────────────────────

proc parseChallenge*(payload: JsonNode): string =
  ## Returns the challenge string if this is a url_verification payload.
  ## Empty string otherwise. HTTP layer must respond with this value verbatim.
  let r = payload |> parseEvent
  if r |> isVerification: r.challenge else: ""

proc pushEvent*(payload: JsonNode) =
  ## Parses an incoming Slack Events API webhook payload and enqueues it.
  ## Ignores unknown, filtered (bot), and verification payloads.
  let r = payload |> parseEvent
  case r.kind
  of sekVerification, sekUnknown: discard
  of sekMessage:
    gSlackEvents.push(SlackRawEvent(
      kind:        srMessage,
      slackUserId: r.rawId,
      text:        r.text,
      channelId:   r.channelId,
      teamId:      r.teamId,
      eventId:     r.eventId,
      eventTs:     r.eventTs,
      files:       r.files,
    ))
  of sekSlashCommand:
    gSlackEvents.push(SlackRawEvent(
      kind:        srSlashCommand,
      slackUserId: r.rawId,
      text:        r.text,
      channelId:   r.channelId,
      teamId:      r.teamId,
      responseUrl: r.responseUrl,
      triggerId:   r.triggerId,
    ))
  of sekBlockAction:
    gSlackEvents.push(SlackRawEvent(
      kind:        srBlockAction,
      slackUserId: r.rawId,
      text:        r.text,
      channelId:   r.channelId,
      teamId:      r.teamId,
      responseUrl: r.responseUrl,
      triggerId:   r.triggerId,
    ))

# ── SlackAdapter ──────────────────────────────────────────────────────────────

type
  SlackAdapter* = object
    botToken*:  string
    apiBase*:   string                     ## override for testing
    resolver*:  IdentityResolver
    dmChannels: ref Table[string, string]  ## slackUserId → dm_channel_id (ref = value receiver ok)
    seenEvents: ref RecentIds   ## event ids already handled
    http*:      StdHttpAdapter
    respondHttp*: StdHttpAdapter           ## short-timeout transport for response_url

func authHeader(a: SlackAdapter): (string, string) =
  ("Authorization", "Bearer " & a.botToken)

func base(a: SlackAdapter): string =
  if a.apiBase.len > 0: a.apiBase else: SlackApiBase

# ── REST response helpers ─────────────────────────────────────────────────────

proc parseSlackBody(resp: HttpResponse): Result[JsonNode, string]
                   {.gcsafe, raises: [].} =
  ## Validates HTTP status and Slack "ok" field. Designed for >>= chaining.
  if resp.status < 200 or resp.status >= 300:
    return err("Slack HTTP " & $resp.status & ": " & resp.body)
  try:
    let j = parseJson(resp.body)
    if not j.getOrDefault("ok").getBool(false):
      return err("Slack API error: " & j.getOrDefault("error").getStr("unknown"))
    ok(j)
  except CatchableError as e:
    err(e.msg)

proc postJson(a: SlackAdapter; endpoint: string;
              body: JsonNode): Result[JsonNode, string] =
  ## POSTs JSON to a Slack Web API endpoint; validates "ok" field.
  let headers = @[a.authHeader(), ("Content-Type", "application/json")]
  a.http.post(a.base() & "/" & endpoint, $withoutBroadcastMentions(body),
              headers) >>= parseSlackBody

# ── DM channel resolution (conversations.open) ────────────────────────────────

proc dmChannelFor(a: SlackAdapter; slackUserId: string): Result[string, string] =
  ## Returns (or creates) the DM channel ID for the given Slack user.
  ## Uses conversations.open; caches the result.
  if slackUserId in a.dmChannels[]:
    return ok(a.dmChannels[][slackUserId])
  let j = ? a.postJson("conversations.open", %* {"users": slackUserId})
  try:
    let chId = j["channel"]["id"].getStr("")
    if chId.len == 0:
      return err("Slack conversations.open: missing channel.id")
    a.dmChannels[][slackUserId] = chId
    ok(chId)
  except CatchableError as e:
    err(e.msg)

# ── ChannelPort procs ─────────────────────────────────────────────────────────

proc sendChunk(a: SlackAdapter; channelId, text: string): Result[void, string] =
  discard ? a.postJson("chat.postMessage",
                       %* {"channel": channelId, "text": text})
  ok()

proc sendKeyboard*(a: SlackAdapter; userId: UserId;
                   text: string;
                   buttons: seq[seq[(string, string)]]): Result[void, string] {.gcsafe.}

const
  SlackMaxUploadBytes* = 50 * 1024 * 1024
  SlackFileUnavailable = "(o arquivo não pôde ser enviado)"

proc uploadFile(a: SlackAdapter; channelId, text, path, mediaRoot: string): Result[void, string] =
  ## A paddock file (E9, send_file), read only inside the paddock, through
  ## Slack's external upload: ask for a URL, send the bytes, share the file in
  ## the channel with the text as its comment. Needs `files:write`.
  let safePath = ? resolveConfinedMediaPath(mediaRoot, path)
  var opened = ? openPathComponent(mediaRoot, safePath)
  let data = opened.readPathComponent(SlackMaxUploadBytes)
  opened.closeComponent()
  let bytes = ? data
  let asked = ? (a.http.post(a.base() & "/files.getUploadURLExternal",
                  uploadUrlForm(opened.name, bytes.len),
                  @[a.authHeader(), ("Content-Type", "application/x-www-form-urlencoded")]))
  if asked.status < 200 or asked.status >= 300:
    return err("Slack HTTP " & $asked.status)
  let target = ? parseUploadUrl(asked.body)
  let sent = ? a.http.post(target.uploadUrl, bytes, @[("Content-Type", "application/octet-stream")])
  if sent.status < 200 or sent.status >= 300:
    return err("Slack upload HTTP " & $sent.status)
  discard ? a.postJson("files.completeUploadExternal",
                       completeUploadBody(target.fileId, opened.name, channelId, text))
  ok()

proc send*(a: SlackAdapter; msg: OutboundMessage): Result[void, string] =
  ## Sends a message to the user's Slack DM channel.
  ## Opens the DM channel on first send (conversations.open); caches the id.
  ## Splits messages longer than SlackMaxChars into multiple sends; when a
  ## keyboard is present, the buttons are attached to the last chunk.
  let slackId = a.resolver.reverseChannel(msg.userId, ckSlack)
  if slackId.len == 0:
    return err("SlackAdapter.send: no Slack ID for user " & $msg.userId)
  let chId = ? a.dmChannelFor(slackId)
  if msg.keyboard.len > 0:
    let chunks = splitChunks(msg.text, SlackMaxChars)
    for i in 0 ..< chunks.len - 1:
      ? a.sendChunk(chId, chunks[i])
    return a.sendKeyboard(msg.userId, chunks[^1], msg.keyboard)
  var pieces = splitChunks(msg.text, SlackMaxChars)
  if msg.mediaUrl.len > 0:
    let first = if pieces.len > 0: pieces[0] else: ""
    if a.uploadFile(chId, first, msg.mediaUrl, msg.mediaRoot).isOk:
      if pieces.len > 0: pieces.delete(0)
    else:
      pieces.add SlackFileUnavailable   ## never the path
  for chunk in pieces:
    ? a.sendChunk(chId, chunk)
  ok()

proc sendToChannel*(a: SlackAdapter;
                    channelId, text: string): Result[void, string] =
  ## Sends a message directly to a Slack channel id.
  ## Used by the runtime for event-context replies (slash commands, block actions).
  for chunk in splitChunks(text, SlackMaxChars):
    ? a.sendChunk(channelId, chunk)
  ok()

proc respondToUrl*(a: SlackAdapter; responseUrl, text: string): Result[void, string] =
  ## Posts an ephemeral plain-text response to a slash command's response_url.
  ## The URL itself is the credential and is only accepted from an
  ## already-verified Slack webhook payload.
  if responseUrl.len == 0 or not responseUrl.startsWith("https://"):
    return err("invalid Slack response_url")
  let body = $(%* {"text": neutralizeBroadcastMentions(text),
                   "response_type": "ephemeral"})
  let res = a.respondHttp.post(responseUrl, body,
                               @[("Content-Type", "application/json")])
  if res.isErr:
    return err(res.error)
  if res.get().status < 200 or res.get().status >= 300:
    return err("Slack response_url HTTP " & $res.get().status)
  ok()

proc sendReturnId*(a: SlackAdapter; msg: OutboundMessage): Result[string, string] =
  ## Sends a single chunk and returns the Slack message ts (used as message id).
  ## Used by the streaming machinery for subsequent chat.update calls.
  let slackId = a.resolver.reverseChannel(msg.userId, ckSlack)
  if slackId.len == 0:
    return err("SlackAdapter.sendReturnId: no Slack ID for " & $msg.userId)
  let chId  = ? a.dmChannelFor(slackId)
  let chunk = splitChunks(msg.text, SlackMaxChars)[0]
  let j = ? a.postJson("chat.postMessage",
                       %* {"channel": chId, "text": chunk})
  try:
    ok(j["message"]["ts"].getStr(""))
  except CatchableError as e:
    err(e.msg)

proc editMessage*(a: SlackAdapter; userId: UserId;
                  msgId, text: string): Result[void, string] =
  ## Updates an existing message via chat.update (streaming partial update).
  let slackId = a.resolver.reverseChannel(userId, ckSlack)
  if slackId.len == 0:
    return err("SlackAdapter.editMessage: no Slack ID for " & $userId)
  let chId = ? a.dmChannelFor(slackId)
  let txt  = if text.len > SlackMaxChars: text[0 ..< SlackMaxChars] else: text
  discard ? a.postJson("chat.update",
                       %* {"channel": chId, "ts": msgId, "text": txt})
  ok()

proc buildSlackBlocks(text: string; buttons: seq[seq[(string, string)]]): JsonNode =
  ## Internal helper to build Slack Block Kit payload.
  result = newJArray()
  result.add(%* {
    "type": "section",
    "text": { "type": "mrkdwn", "text": text }
  })
  for row in buttons:
    var elements = newJArray()
    for (label, data) in row:
      elements.add(%* {
        "type":      "button",
        "text":      { "type": "plain_text", "text": label },
        "value":     data,
        "action_id": data,
      })
    if elements.len > 0:
      result.add(%* {
        "type": "actions",
        "elements": elements
      })

proc sendKeyboard*(a: SlackAdapter; userId: UserId;
                   text: string;
                   buttons: seq[seq[(string, string)]]): Result[void, string] {.gcsafe.} =
  ## Sends a message with Block Kit buttons to the user's Slack DM.
  let slackId = a.resolver.reverseChannel(userId, ckSlack)
  if slackId.len == 0:
    return err("SlackAdapter.sendKeyboard: no Slack ID for user " & $userId)
  let chId = ? a.dmChannelFor(slackId)
  let blocks = buildSlackBlocks(text, buttons)
  discard ? a.postJson("chat.postMessage",
                       %* {"channel": chId, "text": text, "blocks": blocks})
  ok()

proc editKeyboard*(a: SlackAdapter; userId: UserId;
                   msgId, text: string;
                   buttons: seq[seq[(string, string)]]): Result[void, string] =
  ## Replaces the content and blocks of an existing message.
  let slackId = a.resolver.reverseChannel(userId, ckSlack)
  if slackId.len == 0:
    return err("SlackAdapter.editKeyboard: no Slack ID for user " & $userId)
  let chId = ? a.dmChannelFor(slackId)
  let blocks = buildSlackBlocks(text, buttons)
  discard ? a.postJson("chat.update",
                       %* {"channel": chId, "ts": msgId, "text": text, "blocks": blocks})
  ok()

proc ack*(a: SlackAdapter; channelId: string) =
  ## No-op — Slack webhook ack is the HTTP 200 response, handled by the HTTP layer.
  discard

# ── Queue management ──────────────────────────────────────────────────────────

proc openQueue*(a: SlackAdapter) =
  ## Kept for the startup sequence: the queue already exists with the module.
  discard

proc tryRecvEvent*(a: SlackAdapter): (bool, SlackRawEvent) =
  ## Non-blocking poll for webhook events. Returns (false, default) when empty.
  gSlackEvents.tryTake()

const
  SlackDedupeTtlSec*   = 600.0   ## Slack retries are bounded; keep 10 minutes
  SlackDedupeMaxEvents* = 2048

proc eventDedupeKey(event: SlackRawEvent): string =
  ## A message is identified by its channel and ts: a mention in a channel
  ## can arrive both as `message` and as `app_mention`, with different event
  ## ids (hermes 708f84c477). Interactive payloads keep their own ids, since
  ## two clicks on one message share its ts.
  if event.kind == srMessage and event.channelId.len > 0 and
      event.eventTs.len > 0:
    "msg:" & event.channelId & ":" & event.eventTs
  elif event.eventId.len > 0: event.eventId
  elif event.triggerId.len > 0: event.triggerId
  else: ""

proc isDuplicate*(a: SlackAdapter; event: SlackRawEvent;
                  now = epochTime()): bool =
  ## Returns true when this event was already processed. Slack may redeliver
  ## an authenticated event when the HTTP ack is lost; commands and session
  ## turns must not run twice. The cache is bounded and expires by TTL.
  a.seenEvents[].seenBefore(eventDedupeKey(event), now)

# ── Constructor ───────────────────────────────────────────────────────────────

proc newSlackAdapter*(botToken:     string;
                      identityPath: string;
                      apiBase       = ""): SlackAdapter =
  var t = new(Table[string, string])
  t[] = initTable[string, string]()
  var seen = new(RecentIds)
  seen[] = initRecentIds(SlackDedupeTtlSec, SlackDedupeMaxEvents)
  SlackAdapter(
    botToken:   botToken,
    apiBase:    apiBase,
    resolver:   newIdentityResolver(identityPath),
    dmChannels: t,
    seenEvents: seen,
    http:       newStdHttpAdapter(),
    respondHttp: newStdHttpAdapter(timeout = 5, maxRetries = 1),
  )

proc downloadFile*(a: SlackAdapter; url: string): Result[FileDownload, string] =
  ## Baixa um arquivo que a pessoa postou (E17.4): a URL é o
  ## url_private_download do evento, e só files.slack.com é aceito — o
  ## token do bot autentica o download, como a API exige.
  if not url.startsWith("https://files.slack.com/"):
    return err("Slack downloadFile: not a files.slack.com URL")
  let resp = ? a.http.get(url, @[("Authorization", "Bearer " & a.botToken)])
  if resp.status != 200:
    return err("Slack downloadFile error " & $resp.status & ": " & resp.body)
  var data = newSeq[byte](resp.body.len)
  for i in 0 ..< resp.body.len:
    data[i] = cast[byte](resp.body[i])
  ok(FileDownload(fileName: url.split('/')[^1], fileSize: data.len.int64,
                  mimeType: "", localPath: "", data: data))
