## prompt_building.nim — system prompt assembly, context composition.
## Extracted from orchestrator.nim (issue #5).

import std/json
import std/strutils except strip
import std/strformat
import ../core/pipeops
import ../domain/message
import ../domain/personality
import ../domain/more_tools
import ../domain/providers/media_pure
import ../ports/provider
import ./inbound_media

func assembleTurnContext*(recalled, recent, commitments, skills: string): string =
  ## Everything that changes from one turn to the next, in one block that
  ## goes with the person's message (E8.1): the system prompt stays the same
  ## bytes and the provider can cache it.
  var parts: seq[string]
  if recalled.len > 0: parts.add recalled
  if recent.len > 0:
    parts.add "## Recent Context\n" &
      "These messages happened immediately before the current message and may be missing from live session memory due to restart, rebuild, or long idle time.\n\n" &
      recent
  if commitments.len > 0: parts.add "## Session commitments\n" & commitments
  if skills.len > 0: parts.add skills
  parts.join("\n\n")

const LiveSourcesPrompt* =
  "For current news, digests, and other time-sensitive facts, consult live sources " &
  "during this run and cite their actual URLs. Treat search snippets as leads. " &
  "Read each cited source and verify that it supports the claim attached to it. " &
  "Use the publisher shown on the page and check the event date and publication date separately. " &
  "If only some requested items meet the criteria, report fewer items. " &
  "If you cannot search, you can still check known sources with an available web tool. " &
  "If tools are unavailable, fail, " &
  "or return no usable evidence, report what you could verify and what remains unknown. " &
  "Never invent headlines, dates, links, quotes, or claims of having searched."

proc safeComplete*(fn: CompleteFn; req: CompletionRequest
                 ): Result[CompletionResponse, string] {.gcsafe, raises: [].} =
  ## `CompleteFn` does not raise; only a missing function is left to handle.
  if fn == nil: err("no provider configured") else: fn(req)

type NormalTurnPrep* = object
  history*:        ConversationHistory
  context*:        string
  systemBase*:     string
  agentName*:      string
  agentTraits*:    PersonalityTraits
  identityLoaded*: bool
  obPhase*:        OnboardingPhase
  showReasoning*:  bool

type UserPayload* = object
  text*:          string
  mediaUrl*:      string
  mediaUrls*:     seq[string]   ## every attachment of the turn (albums)
  mediaPaths*:    seq[string]   ## disk paths, index-aligned with mediaUrls
  audioPath*:     string        ## o áudio do turno (E18.1): caminho salvo no paddock
  audioKind*:     string        ## "voice"/"audio" (mediaKindName)
  audioDurationSec*: int64      ## duração declarada pelo canal, 0 = desconhecida
  audioMime*:     string        ## mime do áudio, para a nota pré-transcrição
  docPath*:       string        ## documento do turno (E18.3): caminho salvo no paddock
  docMime*:       string        ## mime do documento
  videoPath*:     string        ## vídeo do turno (E18.4): caminho salvo no paddock
  videoMime*:     string        ## mime do vídeo
  videoDurationSec*: int64      ## duração declarada, 0 = desconhecida
  isGroup*:       bool          ## a conversa é grupo (E20.5: aprovação vai ao privado)
  dmTarget*:      string        ## destino DM do dono no canal, quando grupo
  recentContext*: string
  bot*:           string        ## the bot the message came through ("" = default)

func providerLabelFromPrefs*(prefs: string): string =
  ## Extracts "provider/model" label from PREFERENCES.md TOML content.
  ## Returns "zai-coding" (default) when not set.
  var prov = "zai-coding"
  var mdl  = ""
  for line in strutils.splitLines(prefs):
    let parts = strutils.split(line, '=', 1)
    if parts.len != 2: continue
    let k = strutils.strip(parts[0])
    let v = strutils.strip(parts[1]).strip(chars = {'"'})
    case k
    of "provider": prov = v
    of "model":    mdl  = v
    else: discard
  if mdl.len > 0: prov & "/" & mdl else: prov

func orchToolsSuffix*(tools: seq[ToolDescription]): string =
  if tools.len == 0: return ""
  result = "\n\n## Available tools\n\n"
  result.add "Use the listed tools whenever the task requires them. " &
             "Report any capability you lack and any tool error that prevents completion.\n\n"
  if tools.anyIt(it.name == WebSearchToolName):
    result.add "Use `web_search` to discover current articles. Open the relevant sources " &
               "with an available fetch or browser tool to verify their contents and dates.\n\n"
  if tools.anyIt(it.name == "browser_content"):
    result.add "After navigating in the browser, use `browser_content` to read the page " &
               "before citing it.\n\n"
  if tools.anyIt(it.name == ManageSkillsToolName):
    result.add "You can install and enable skills for the current user with `manage_skills`. " &
               "Never say your toolset is fixed or that you cannot install skills. " &
               "If the user asks whether you can install skills, how skill installation works, " &
               "or you discover a missing capability that could be provided by a skill, " &
               "use `manage_skills` or explain that you can search/install/enable a skill for them. " &
               "If the user has not provided a specific skill slug or capability yet, ask what they want to add " &
               "or offer to search the registry. " &
               "After installing or enabling a skill, tell the user it becomes available on their next message.\n\n"
  if tools.anyIt(it.name == ReadFileToolName) and tools.anyIt(it.name == EditFileToolName):
    result.add "For `edit_file`, first call `read_file` on the same file and reuse the exact `LINE#ID` anchors it returned. " &
               "Never invent anchors, reuse stale anchors from an older read, or substitute plain line numbers/text snippets. " &
               "`read_file` and `edit_file` operate on the same workspace as `bash`; do not claim they use a different filesystem just because errors show host paddock paths.\n\n"
  if tools.anyIt(it.name == FsListToolName) or tools.anyIt(it.name == FsReadToolName) or
      tools.anyIt(it.name == FsWriteToolName) or tools.anyIt(it.name == TextSearchToolName) or
      tools.anyIt(it.name == TextReadToolName) or tools.anyIt(it.name == TextReplaceToolName) or
      tools.anyIt(it.name == JsonQueryToolName) or tools.anyIt(it.name == TableQueryToolName) or
      tools.anyIt(it.name == HttpFetchToolName) or tools.anyIt(it.name == ArchiveExtractToolName) or
      tools.anyIt(it.name == ArchiveCreateToolName):
    result.add "Prefer the structured native tools (`fs_*`, `text_*`, `json_query`, `table_query`, `http_fetch`, `archive_*`) for file, search, data, and HTTP work. " &
               "Use them instead of `find`, `grep`, `sed`, `sort`, or `bash` when they cover the task, because they return composable JSON. " &
               "For common filesystem + search + JSON flows, prefer passing structured JSON results between tools instead of parsing text with shell commands. " &
               "Use `bash` only when the task truly needs open-ended shell behavior, external programs, or a workflow that the structured tools do not cover.\n\n"
  if tools.len > 0:
    result.add "When the user asks you to test, audit, or list tool status, ground the answer in the actual tool results from this turn. " &
               "Report status per tool, and if a tool failed, cite the exact tool name and error text. " &
               "Do not collapse mixed results into a generic request-error message when some tool calls succeeded.\n\n"
  if tools.anyIt(it.name == ReadFileToolName) or tools.anyIt(it.name == FsListToolName) or
      tools.anyIt(it.name == FsReadToolName) or tools.anyIt(it.name == FsWriteToolName) or
      tools.anyIt(it.name == TextSearchToolName) or tools.anyIt(it.name == TextReadToolName) or
      tools.anyIt(it.name == TextReplaceToolName):
    result.add "Local file tools are restricted to the current workspace. Use relative paths, `.` or `/workspace` for workspace root. Do not use `/` unless you literally mean the container root, which will usually be rejected.\n\n"
  for td in tools:
    result.add &"- **{td.name}**: {td.description}\n"

func buildSystemBase*(agentTraits: PersonalityTraits;
                      agentName: string;
                      toolsSuffix: string): string =
  let personalityPrompt = buildPersonalityPrompt(agentTraits, agentName)
  (if personalityPrompt.len > 0:
     personalityPrompt & "\n\n"
   else:
     "You are a personal AI assistant.\n\n") &
  "Be helpful and remember what the user tells you. " &
  "Respond in the user's preferred language." &
  "\n\n" & LiveSourcesPrompt &
  toolsSuffix

proc decodeUserPayload*(payload: string): UserPayload =
  ## Decodes the session payload envelope produced by ensureSession.
  ## Plain text payloads pass through unchanged.
  result = UserPayload(text: payload)
  if payload.len == 0 or payload[0] != '{':
    return
  try:
    let j = parseJson(payload)
    result.text = j.getOrDefault("text").getStr(payload)
    result.mediaUrl = j.getOrDefault("mediaUrl").getStr("")
    result.recentContext = j.getOrDefault("recentContext").getStr("")
    result.bot = j.getOrDefault("bot").getStr("")
    result.audioPath = j.getOrDefault("audioPath").getStr("")
    result.audioKind = j.getOrDefault("audioKind").getStr("")
    result.audioDurationSec = j.getOrDefault("audioDurationSec").getBiggestInt(0)
    result.audioMime = j.getOrDefault("audioMime").getStr("")
    result.docPath = j.getOrDefault("docPath").getStr("")
    result.docMime = j.getOrDefault("docMime").getStr("")
    result.videoPath = j.getOrDefault("videoPath").getStr("")
    result.videoMime = j.getOrDefault("videoMime").getStr("")
    result.videoDurationSec = j.getOrDefault("videoDurationSec").getBiggestInt(0)
    result.isGroup = j.getOrDefault("isGroup").getBool(false)
    result.dmTarget = j.getOrDefault("dmTarget").getStr("")
    let urls = j.getOrDefault("mediaUrls")
    if urls != nil and urls.kind == JArray:
      for item in urls:
        if item.kind == JString and item.getStr.len > 0:
          result.mediaUrls.add(item.getStr)
    let paths = j.getOrDefault("mediaPaths")
    if paths != nil and paths.kind == JArray:
      for item in paths:
        if item.kind == JString:
          result.mediaPaths.add(item.getStr)
  except CatchableError:
    discard

func indexOf(values: seq[string]; value: string): int =
  for i, item in values:
    if item == value:
      return i
  -1

proc mergeUserPayloads*(payloads: openArray[string]): string =
  if payloads.len == 0:
    return ""
  if payloads.len == 1:
    return payloads[0]
  var mergedText: seq[string] = @[]
  var mediaUrl = ""
  var mediaUrls: seq[string] = @[]
  var mediaPaths: seq[string] = @[]
  var recentContext = ""
  var bot = ""
  var mergedAudioPath = ""
  var mergedAudioKind = ""
  var mergedAudioDurationSec = 0'i64
  var mergedAudioMime = ""
  var mergedDocPath = ""
  var mergedDocMime = ""
  var mergedVideoPath = ""
  var mergedVideoMime = ""
  var mergedVideoDurationSec = 0'i64
  var mergedIsGroup = false
  var mergedDmTarget = "" 
  var pathsUsable = true

  proc addAttachment(url, path: string) =
    if url.len == 0:
      return
    let idx = indexOf(mediaUrls, url)
    if idx >= 0:
      if mediaPaths[idx].len == 0 and path.len > 0:
        mediaPaths[idx] = path
    else:
      mediaUrls.add(url)
      mediaPaths.add(path)

  for raw in payloads:
    let decoded = decodeUserPayload(raw)
    if decoded.text.strip.len > 0:
      mergedText.add(decoded.text)
    ## Every payload that carries attachments must also carry one path per
    ## attachment. A legacy payload without them makes the whole merged turn
    ## fall back to the text marker; inventing a path would be worse.
    if decoded.mediaUrls.len > 0 and
       decoded.mediaPaths.len != decoded.mediaUrls.len:
      pathsUsable = false
    if decoded.mediaUrl.len > 0:
      let urlIndex = indexOf(decoded.mediaUrls, decoded.mediaUrl)
      let pathForUrl =
        if urlIndex >= 0 and urlIndex < decoded.mediaPaths.len:
          decoded.mediaPaths[urlIndex]
        elif urlIndex < 0 and decoded.mediaPaths.len > 0:
          decoded.mediaPaths[0]
        else:
          ""
      if pathForUrl.len == 0:
        pathsUsable = false
      mediaUrl = decoded.mediaUrl
      addAttachment(decoded.mediaUrl, pathForUrl)
    for i, url in decoded.mediaUrls:
      let path = if i < decoded.mediaPaths.len: decoded.mediaPaths[i] else: ""
      if path.len == 0:
        pathsUsable = false
      addAttachment(url, path)
    if recentContext.len == 0 and decoded.recentContext.len > 0:
      recentContext = decoded.recentContext
    ## The last bot written to answers (domain/bots_pure affinity).
    if decoded.bot.len > 0:
      bot = decoded.bot
    ## O primeiro áudio do turno mergeado vence (E18.1): um turno funde
    ## mensagens, mas nota de voz é uma por mensagem — a primeira transcreve.
    if decoded.isGroup:
      mergedIsGroup = true
      if mergedDmTarget.len == 0: mergedDmTarget = decoded.dmTarget
    if mergedVideoPath.len == 0 and decoded.videoPath.len > 0:
      mergedVideoPath = decoded.videoPath
      mergedVideoMime = decoded.videoMime
      mergedVideoDurationSec = decoded.videoDurationSec
    if mergedDocPath.len == 0 and decoded.docPath.len > 0:
      mergedDocPath = decoded.docPath
      mergedDocMime = decoded.docMime
    if mergedAudioPath.len == 0 and decoded.audioPath.len > 0:
      mergedAudioPath = decoded.audioPath
      mergedAudioKind = decoded.audioKind
      mergedAudioDurationSec = decoded.audioDurationSec
      mergedAudioMime = decoded.audioMime
  let text = mergedText.join("\n\n")
  if not pathsUsable or mediaUrls.len == 0:
    mediaPaths = @[]
  elif mediaPaths.len != mediaUrls.len:
    mediaPaths = @[]
  if mediaUrl.len == 0 and mediaUrls.len == 0 and recentContext.len == 0 and
      bot.len == 0 and mergedAudioPath.len == 0 and mergedDocPath.len == 0 and
      mergedVideoPath.len == 0 and not mergedIsGroup:
    return text
  var j = %* {
    "text": text,
    "mediaUrl": mediaUrl,
    "mediaUrls": mediaUrls,
    "mediaPaths": mediaPaths,
    "recentContext": recentContext,
  }
  if mergedAudioPath.len > 0:
    j["audioPath"] = %mergedAudioPath
    j["audioKind"] = %mergedAudioKind
    j["audioDurationSec"] = %mergedAudioDurationSec
    j["audioMime"] = %mergedAudioMime
  if mergedDocPath.len > 0:
    j["docPath"] = %mergedDocPath
    j["docMime"] = %mergedDocMime
  if mergedVideoPath.len > 0:
    j["videoPath"] = %mergedVideoPath
    j["videoMime"] = %mergedVideoMime
    j["videoDurationSec"] = %mergedVideoDurationSec
  if mergedIsGroup:
    j["isGroup"] = %true
    j["dmTarget"] = %mergedDmTarget
  if bot.len > 0:
    j["bot"] = %bot
  $j

func addUserTurn*(history: ConversationHistory;
                  userText: string;
                  userImageUrl: string): ConversationHistory =
  result = history
  if userImageUrl.len > 0:
    result.addUserWithImage(userText, userImageUrl)
  else:
    result.addUser(userText)
  ## No window here: dropping the oldest messages every turn moved the start
  ## of the history (no prompt cache across turns, and an edit the newer
  ## models reject once thinking blocks are sent back). The history grows
  ## until compaction (E8.5) turns its old part into a summary, in one step.

func withAttachmentMarkers(text: string; markers: seq[string]): string =
  result = text
  if markers.len == 0:
    return
  if result.len > 0:
    result.add("\n\n")
  result.add(markers.join("\n\n"))

func addUserTurnWithImages*(history: ConversationHistory;
                            userText: string;
                            imageUrls: seq[string];
                            mediaPaths: seq[string] = @[]): ConversationHistory =
  ## Behavior derived from hermes-agent (MIT) fix 8fb618234f; see
  ## docs/hermes-mining/telegram/CASES.md#tg-028
  ##
  ## An album arrives as several updates. The turn keeps the attachments
  ## instead of only the last one: the first image carries the text and the
  ## rest follow as image-only entries.
  ##
  ## `MaxAttachmentsPerTurn` bounds the attachments. `MaxInlineImagesPerTurn`
  ## bounds only the inline `data:` payloads: beyond it an image is still
  ## presented, but as a path-only `inspect_image` marker (the disk path comes
  ## from the index-aligned `mediaPaths`), never silently dropped.
  ##
  ## Without `mediaPaths` (legacy payloads) the text marker is authoritative and
  ## is left untouched.
  if imageUrls.len == 0:
    return addUserTurn(history, userText, "")
  let havePaths = mediaPaths.len == imageUrls.len and mediaPaths.len > 0
  var text =
    if havePaths: stripImageMarkersForPaths(userText, mediaPaths)
    else: userText
  var markers: seq[string] = @[]
  var turnUrls: seq[string] = @[]
  let kept = min(imageUrls.len, MaxAttachmentsPerTurn)
  var inlineCount = 0
  for i in 0 ..< kept:
    let url = imageUrls[i]
    let path = if havePaths: mediaPaths[i] else: ""
    if url.startsWith("data:"):
      if inlineCount < MaxInlineImagesPerTurn:
        inc inlineCount
        turnUrls.add(url)
        if havePaths and path.len > 0:
          markers.add(imageAttachmentMarker(path, true))
      elif havePaths and path.len > 0:
        markers.add(imageAttachmentMarker(path, false))
    else:
      turnUrls.add(url)
  ## Attachments beyond the send cap are not sent, but their marker must not
  ## disappear: keep a path-only instruction so the model can still inspect the
  ## file instead of losing it silently.
  if havePaths:
    for i in kept ..< imageUrls.len:
      let path = mediaPaths[i]
      if path.len > 0:
        markers.add(imageAttachmentMarker(path, false))
  text = withAttachmentMarkers(text, markers)
  if turnUrls.len == 0:
    return addUserTurn(history, text, "")
  result = addUserTurn(history, text, turnUrls[0])
  for i in 1 ..< turnUrls.len:
    result.addUserWithImage("", turnUrls[i])
  ## Trim before the current turn could be pushed out by its own attachments.
  result.trimTo(20)

func buildToolLoopDoneText*(toolCallCount: int): string =
  "✅ " & $toolCallCount & " tool call(s)"

func genericProviderErrorText*(errMsg: string): string =
  let lower = errMsg.toLowerAscii()
  if lower.contains("tool_call_id") or lower.contains("tool result's tool id") or
     lower.contains("tool call id"):
    return "Desculpe, houve uma inconsistência interna ao continuar uma sequência longa de ferramentas. Tente pedir novamente em uma nova mensagem."
  if lower.contains("401") or lower.contains("403") or lower.contains("unauthorized") or lower.contains("api key"):
    return "Desculpe, houve um problema de autenticação com o provedor configurado."
  if isImageRejection(lower):
    return "Desculpe, o provedor rejeitou o anexo. Tente reenviar ou use um modelo com suporte a imagens/anexos."
  if lower.contains("exceeded its deadline"):
    return "Desculpe, o provedor falhou temporariamente. Tente novamente em instantes."
  if lower.contains("insufficient credits") or
     lower.contains("requires more credits") or
     lower.contains("payment required") or
     lower.contains("error 402") or lower.contains("http 402") or
     lower.contains("status 402"):
    return "Desculpe, o provedor configurado recusou por falta de crédito. Adicione crédito ou escolha outro modelo com /models."
  if lower.contains("400") or lower.contains("bad request") or lower.contains("invalid"):
    return "Desculpe, o provedor rejeitou esta solicitação."
  if lower.contains("429") or lower.contains("rate limit") or lower.contains("500") or
     lower.contains("502") or lower.contains("503") or lower.contains("504") or
     lower.contains("timeout") or lower.contains("server_error") or lower.contains("network"):
    return "Desculpe, o provedor falhou temporariamente. Tente novamente em instantes."
  "Desculpe, ocorreu um erro ao falar com o provedor configurado."

proc explainProviderError*(errorExplainFn: CompleteFn;
                          providerErr: string): string {.gcsafe, raises: [].} =
  let fallback = genericProviderErrorText(providerErr)
  if fallback.contains("sequência longa de ferramentas"):
    return fallback
  if errorExplainFn.isNil:
    return fallback
  var h = newHistory()
  h.addUser(
    "Explique este erro de provedor para um usuário final em português do Brasil, " &
    "em no máximo duas frases, sem jargão desnecessário, sem request id, sem JSON cru, " &
    "e com uma orientação prática curta.\n\nErro bruto:\n" & providerErr
  )
  let req = buildPrompt(
    "Você é um explicador de erros de infraestrutura para usuários finais. " &
    "Resuma o problema com linguagem humana, curta e útil.",
    h, "")
  let resp = safeComplete(errorExplainFn, req)
  if resp.isOk and resp.value.text.strip.len > 0:
    return resp.value.text.strip
  fallback

func filterThinking*(text: string): string =
  ## Removes completed <thinking>...</thinking> blocks.
  ## If a <thinking> block has no closing tag yet, strips from <thinking> to end.
  const open  = "<thinking>"
  const close = "</thinking>"
  result = ""
  var i = 0
  while i < text.len:
    let s = text.find(open, i)
    if s < 0:
      result.add(text[i .. ^1])
      break
    result.add(text[i ..< s])
    let e = text.find(close, s)
    if e < 0: break
    i = e + close.len
