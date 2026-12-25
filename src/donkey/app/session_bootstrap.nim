## Session bootstrap helpers.
##
## Concentrates provider selection, fallback composition, per-user skill merge
## and native tool exposure so the daemon entrypoint only coordinates lifecycle.

import std/[algorithm, json, options, os, strutils]
import chronos
import ../config/skills_registry
import ../config/clawhub_registry
import ../core/pipeops
import ../core/providers/smart_routing
import ./channel_prefs_parse
import ./proactive_runtime
import ../domain/proactive_pure
import ../core/providers/credential_pool
import ../domain/providers/descriptors
import ../domain/a2a/a2a_client_pure
import ./credential_runtime
export credential_runtime.detectProviderAvailability
import ../domain/agent_message
import ../domain/memory/capture_pure
import ../domain/message
import ../domain/media/inbound_pure
import ../domain/reply_context_pure
import ../domain/channels/telegram_pure
import ../domain/builtin_tools
import ../domain/more_tools
import ../domain/tools/github_pure
import ../domain/tools/git_inspect_pure
import ../domain/skills/learned_skill_pure
import ./insights_tool
import ../domain/providers/media_pure
import ../domain/reminder
import ../ports/attachment_store
import ../ports/memory
import ../ports/fs
import ../ports/provider
import ../ports/subagent_workspace
import ../ports/tool
import ./metrics
import ./provider_executor
export provider

const
  RecentContextMessageLimit* = 5

type
  CredentialResultHook* = proc(providerName, key: string; ok: bool;
                               error: string) {.gcsafe, raises: [].}
  CredentialNextHook* = proc(providerName, currentKey: string): string {.gcsafe, raises: [].}
    ## Empty when there is no other key.

type
  ProviderDefaults* = object
    providerName*: string
    modelName*: string

  SessionToolBundle* = object
    clients*: seq[ToolRuntimePort]
    tools*:   seq[ToolDescription]

  SessionBootstrap* = object
    completeFn*:    CompleteFn
    asyncCompleteFn*: AsyncCompleteFn
    readerCompleteFn*: AsyncCompleteFn  ## leitor multimodal configurado (E18.4), nil = desligado
    streamRouting*:   StreamRouting
    errorExplainFn*: CompleteFn
    paddockDir*:    string
    clients*:       seq[ToolRuntimePort]
    tools*:         seq[ToolDescription]
    providerLabel*: string
    skillPrompt*:   string
    subagentWorkspace*: SubagentWorkspacePort

  SessionBootstrapPlan* = object
    preferencesMd*: string
    paddockDir*:    string
    completeFn*:    CompleteFn
    asyncCompleteFn*: AsyncCompleteFn
    readerCompleteFn*: AsyncCompleteFn  ## leitor multimodal configurado (E18.4), nil = desligado
    streamRouting*:   StreamRouting
    errorExplainFn*: CompleteFn
    clients*:       seq[ToolRuntimePort]
    tools*:         seq[ToolDescription]
    providerLabel*: string
    skillPrompt*:   string

  SessionContext* = object
    preferencesMd*: string
    paddockDir*:    string
    providerLabel*: string
    skillPrompt*:   string

proc defaultProviderPrefs*(): ProviderPrefs =
  ProviderPrefs(providerName: "zai-coding", modelName: "")

func normalizeProviderDefaults*(providerName, modelName: string): ProviderDefaults =
  ProviderDefaults(
    providerName: providerName.strip(),
    modelName: modelName.strip(),
  )

func applyProviderDefaults*(preferencesMd: string;
                            defaults: ProviderDefaults): string =
  let prefs = parseSmartRoutingPrefs(preferencesMd)
  result = preferencesMd
  if defaults.providerName.len == 0 or prefs.providerExplicit:
    return
  if result.strip.len > 0 and not result.endsWith("\n"):
    result &= "\n"
  result &= "provider = \"" & defaults.providerName & "\"\n"
  if defaults.modelName.len > 0:
    result &= "model = \"" & defaults.modelName & "\"\n"

proc parseProviderPrefs*(preferencesMd: string): ProviderPrefs {.gcsafe, raises: [].} =
  let prefs = parseSmartRoutingPrefs(preferencesMd)
  ProviderPrefs(providerName: prefs.providerName, modelName: prefs.modelName)

proc parseProviderPrefs*(preferencesMd: string;
                         defaults: ProviderDefaults): ProviderPrefs {.gcsafe, raises: [].} =
  parseProviderPrefs(applyProviderDefaults(preferencesMd, defaults))

proc buildProviderSpec*(prefs: ProviderPrefs; conversationId = ""): ProviderSpec {.gcsafe, raises: [].} =
  ## Identity and credential come from the descriptor table; routing names and
  ## aliases are normalized there. Unknown providers keep the zai-coding
  ## fallback.
  let descriptor = descriptorOr(prefs.providerName)
  ProviderSpec(
    providerName: descriptor.id,
    modelName: if prefs.modelName.len > 0: prefs.modelName
               else: descriptor.defaultModel,
    apiKey: descriptorApiKey(descriptor),
    baseUrl: descriptorBaseUrl(descriptor),
    awsAccessKeyId:
      if descriptor.id == "bedrock": awsCredentialValue("AWS_ACCESS_KEY_ID") else: "",
    awsSecretAccessKey:
      if descriptor.id == "bedrock": awsCredentialValue("AWS_SECRET_ACCESS_KEY") else: "",
    awsSessionToken:
      if descriptor.id == "bedrock": awsCredentialValue("AWS_SESSION_TOKEN") else: "",
    sessionId:
      if descriptor.id in ["opencode-go", "zen"]: opencodeGatewaySession(conversationId)
      else: "",
  )

proc buildProviderBundle*(preferencesMd: string;
                          providerRuntimeBuilder: ProviderRuntimeBuilder): ProviderBundle {.gcsafe.} =
  preferencesMd |> parseProviderPrefs |> buildProviderSpec |> providerRuntimeBuilder

proc buildProviderBundle*(preferencesMd: string;
                          defaults: ProviderDefaults;
                          providerRuntimeBuilder: ProviderRuntimeBuilder): ProviderBundle {.gcsafe.} =
  applyProviderDefaults(preferencesMd, defaults) |>
    parseProviderPrefs |>
    buildProviderSpec |>
    providerRuntimeBuilder

func availableProviderNames*(av: ProviderAvailability): seq[string] =
  ## Names of providers that currently have credentials/endpoints configured.
  ## Kept pure so the daemon can report status without leaking secrets. The
  ## descriptor table decides the order and the identity; no per-provider
  ## lines here.
  for descriptor in ProviderDescriptors:
    if isProviderAvailable(av, descriptor.id):
      result.add descriptor.id

proc toProviderSpec*(selection: ProviderSelection; conversationId = ""): ProviderSpec =
  buildProviderSpec(ProviderPrefs(
    providerName: selection.providerName,
    modelName: selection.modelName,
  ), conversationId)

proc buildCompleteFn*(preferencesMd: string;
                      providerRuntimeBuilder: ProviderRuntimeBuilder;
                      routingHook: RoutingTelemetryHook = nil;
                      routingResultHook: RoutingResultHook = nil;
                      routingFeedbackHook: RoutingFeedbackHook = nil;
                      routingCostHook: RoutingCostHook = nil;
                      routingProviderCooldownHook: RoutingProviderCooldownHook = nil): CompleteFn {.gcsafe.} =
  let prefs = parseSmartRoutingPrefs(preferencesMd)
  let availability = detectProviderAvailability()
  proc routeAndComplete(req: CompletionRequest): Result[CompletionResponse, string]
                       {.gcsafe.} =
    let baseSelections = smartRouteSelections(prefs, req, availability)
    let rankedSelections =
      if routingFeedbackHook != nil:
        reorderSelectionsWithFeedback(baseSelections, routingFeedbackHook())
      else:
        baseSelections
    let selections =
      if routingFeedbackHook != nil:
        applyCircuitBreaker(rankedSelections, routingFeedbackHook())
      else:
        rankedSelections
    let providerHealthySelections =
      if routingFeedbackHook != nil:
        applyProviderCircuitBreaker(selections, routingFeedbackHook())
      else:
        selections
    let cooldownFilteredSelections =
      if routingProviderCooldownHook != nil:
        applyProviderCooldowns(providerHealthySelections, routingProviderCooldownHook(),
                               nowMs() div 1000)
      else:
        providerHealthySelections
    let costAwareSelections =
      if routingCostHook != nil:
        reorderSelectionsWithCost(cooldownFilteredSelections, routingCostHook(),
                                  prefs.budgetPolicy)
      else:
        cooldownFilteredSelections
    var attemptReq = req
    # The single image retry lives in runToolLoop; do not enable it again here.
    var retriedWithoutImages = true
    while true:
      var lastErr = "no provider available"
      var attempted = false
      var allImageRejections = true
      for selection in costAwareSelections:
        if routingHook != nil:
          routingHook(selection, prefs, attemptReq)
        let startedAt = nowMs()
        let spec = selection.toProviderSpec(attemptReq.gatewayConversationId)
        let bundle = providerRuntimeBuilder(spec)
        if bundle.completeFn == nil:
          continue
        attempted = true
        let response = bundle.completeFn(requestForVision(
          attemptReq, visionSupport(spec.providerName, spec.modelName)))
        let elapsedMs = nowMs() - startedAt
        recordLatency(selection.providerName, float(elapsedMs))
        if response.isErr:
          recordError(selection.providerName)
        if routingResultHook != nil:
          routingResultHook(selection, elapsedMs, response.isOk)
        if response.isOk:
          recordTokens(selection.providerName, response.get.inputTokens,
                       response.get.outputTokens, response.get.cacheReadTokens,
                       response.get.cacheWriteTokens)
          return response
        lastErr = response.error
        if not isImageRejection(response.error):
          allImageRejections = false
      ## A provider without vision refuses the inline image: retry the same
      ## selections once as text instead of failing the turn.
      if not retriedWithoutImages and attempted and allImageRejections and
         hasInlineImages(attemptReq):
        retriedWithoutImages = true
        attemptReq = withoutInlineImages(attemptReq)
        continue
      return err(lastErr)

  result = proc(req: CompletionRequest): Result[CompletionResponse, string]
               {.gcsafe, raises: [].} =
    ## Routing reads tables that may raise, and the provider builder has no
    ## `raises`; a failure is the turn's error, so no caller needs a handler.
    try: routeAndComplete(req)
    except Exception as e: err("routing failed: " & e.msg)  ## effect boundary: callee raises are unannotated

func asyncCompleteErr(msg: string): Result[CompletionResponse, string] {.gcsafe.} =
  err(msg)

proc orderedRouteSelections(prefs: SmartRoutingPrefs;
                            availability: ProviderAvailability;
                            req: CompletionRequest;
                            routingFeedbackHook: RoutingFeedbackHook;
                            routingCostHook: RoutingCostHook;
                            routingProviderCooldownHook: RoutingProviderCooldownHook
                           ): seq[ProviderSelection] {.gcsafe.} =
  ## The routes a request tries, in order: the user's routing (a named
  ## agent's provider first), reordered by feedback, with tripped breakers
  ## and cooling providers left out, then by cost. The routed completion
  ## tries them in turn; a turn streams through the first.
  let baseSelections = smartRouteSelections(prefs, req, availability)
  var feedback: seq[RouteFeedback] = @[]
  if routingFeedbackHook != nil:
    feedback = routingFeedbackHook()
  let rankedSelections =
    if routingFeedbackHook != nil:
      reorderSelectionsWithFeedback(baseSelections, feedback)
    else:
      baseSelections
  let selections =
    if routingFeedbackHook != nil:
      applyCircuitBreaker(rankedSelections, feedback)
    else:
      rankedSelections
  let providerHealthySelections =
    if routingFeedbackHook != nil:
      applyProviderCircuitBreaker(selections, feedback)
    else:
      selections
  var cooldowns: seq[ProviderCooldown] = @[]
  if routingProviderCooldownHook != nil:
    cooldowns = routingProviderCooldownHook()
  let cooldownFilteredSelections =
    if routingProviderCooldownHook != nil:
      applyProviderCooldowns(providerHealthySelections, cooldowns, nowMs() div 1000)
    else:
      providerHealthySelections
  var costs: seq[RouteCostHint] = @[]
  if routingCostHook != nil:
    costs = routingCostHook()
  if routingCostHook != nil:
    reorderSelectionsWithCost(cooldownFilteredSelections, costs, prefs.budgetPolicy)
  else:
    cooldownFilteredSelections

proc buildStreamRouteFn*(preferencesMd: string;
                         routingFeedbackHook: RoutingFeedbackHook = nil;
                         routingCostHook: RoutingCostHook = nil;
                         routingProviderCooldownHook: RoutingProviderCooldownHook = nil
                        ): StreamRouteFn {.gcsafe.} =
  ## The route a turn streams through: the first one the routed completion
  ## would try, with its key. None when no provider is configured.
  let prefs = parseSmartRoutingPrefs(preferencesMd)
  let availability = detectProviderAvailability()
  result = proc(req: CompletionRequest): Option[ProviderSpec] {.gcsafe, raises: [].} =
    try:
      let selections = orderedRouteSelections(
        prefs, availability, req, routingFeedbackHook, routingCostHook,
        routingProviderCooldownHook)
      if selections.len == 0:
        return none(ProviderSpec)
      some(selections[0].toProviderSpec(req.gatewayConversationId))
    except Exception:  ## effect boundary: callee raises are unannotated
      none(ProviderSpec)

proc buildAsyncCompleteFn*(preferencesMd: string;
                             providerRuntimeBuilder: ProviderRuntimeBuilder;
                             routingHook: RoutingTelemetryHook = nil;
                             routingResultHook: RoutingResultHook = nil;
                             routingFeedbackHook: RoutingFeedbackHook = nil;
                             routingCostHook: RoutingCostHook = nil;
                             routingProviderCooldownHook: RoutingProviderCooldownHook = nil;
                             credentialResultHook: CredentialResultHook = nil;
                             credentialNextHook: CredentialNextHook = nil;
                             fallbackCompleteFn: CompleteFn = nil
                            ): AsyncCompleteFn {.gcsafe.} =
  ## Async twin of buildCompleteFn: selection/hooks run on the event loop,
  ## while only the provider call itself runs on a worker.
  let prefs = parseSmartRoutingPrefs(preferencesMd)
  let availability = detectProviderAvailability()
  result = proc(req: CompletionRequest): Future[Result[CompletionResponse, string]] {.async.} =
    let costAwareSelections = orderedRouteSelections(
      prefs, availability, req, routingFeedbackHook, routingCostHook,
      routingProviderCooldownHook)
    var attemptReq = req
    # The single image retry lives in runToolLoop; do not enable it again here.
    var retriedWithoutImages = true
    while true:
      var lastErr = "no provider available"
      var attempted = false
      var allImageRejections = true
      for selection in costAwareSelections:
        var spec = selection.toProviderSpec(attemptReq.gatewayConversationId)
        var tried: seq[string] = @[]
        while true:
          tried.add(spec.apiKey)
          if routingHook != nil:
            routingHook(selection, prefs, attemptReq)
          let startedAt = nowMs()
          var response: Result[CompletionResponse, string]
          try:
            response = await asyncProviderComplete(
              providerRuntimeBuilder, spec, requestForVision(
                attemptReq, visionSupport(spec.providerName, spec.modelName)))
          except CancelledError:
            raise
          except CatchableError as e:
            response = asyncCompleteErr(e.msg)
          attempted = true
          let elapsedMs = nowMs() - startedAt
          recordLatency(selection.providerName, float(elapsedMs))
          if response.isErr:
            recordError(selection.providerName)
          if routingResultHook != nil:
            routingResultHook(selection, elapsedMs, response.isOk)
          if credentialResultHook != nil and spec.apiKey.len > 0:
            credentialResultHook(selection.providerName, spec.apiKey,
                                 response.isOk,
                                 (if response.isErr: response.error else: ""))
          if response.isOk:
            recordTokens(selection.providerName, response.get.inputTokens,
                         response.get.outputTokens, response.get.cacheReadTokens,
                         response.get.cacheWriteTokens)
            return response
          lastErr = response.error
          if not isImageRejection(response.error):
            allImageRejections = false
          ## Another key can fix auth/rate/quota failures; transport and payload
          ## errors must not burn through the pool.
          if credentialNextHook == nil or
             not isRetryableCredentialError(response.error):
            break
          let nextKey =
            credentialNextHook(selection.providerName, spec.apiKey)
          if nextKey.len == 0 or nextKey in tried:
            break
          spec = spec.withApiKey(nextKey)
      ## Same one-shot text retry as the sync path: the channel, the API and
      ## subagents all reach the provider through here.
      if not retriedWithoutImages and attempted and allImageRejections and
         hasInlineImages(attemptReq):
        retriedWithoutImages = true
        attemptReq = withoutInlineImages(attemptReq)
        continue
      if fallbackCompleteFn != nil:
        ## If every selection refused the inline image, do not hand that same
        ## image to the fallback: its error (a 503, say) would not look like an
        ## image rejection, and the turn-level retry would never run. Surface
        ## the rejection so the turn retries once in text — and only then may
        ## the fallback be used.
        if allImageRejections and hasInlineImages(attemptReq):
          return err(lastErr)
        try:
          return fallbackCompleteFn(attemptReq)
        except Exception as e:  ## effect boundary: callee raises are unannotated
          return asyncCompleteErr(e.msg)
      return err(lastErr)

proc buildFallbackFn*(primary: CompleteFn; fallbacks: seq[CompleteFn]): CompleteFn =
  result = proc(req: CompletionRequest): Result[CompletionResponse, string]
               {.gcsafe, raises: [].} =
    let r = primary(req)
    if r.isOk: return r
    for fb in fallbacks:
      let r2 = fb(req)
      if r2.isOk: return r2
    r

func providerLabelFromPrefs*(prefs: string): string =
  parseSmartRoutingPrefs(prefs).routingLabel

func providerLabelFromPrefs*(prefs: string;
                             defaults: ProviderDefaults): string =
  parseSmartRoutingPrefs(applyProviderDefaults(prefs, defaults)).routingLabel

func encodeSessionPayload*(msg: InboundMessage;
                           recentContext = ""): string =
  ## `mediaPaths` stays index-aligned with `mediaUrl`/`mediaUrls`: the turn
  ## builder needs the disk path of every inline image so it can present the
  ## ones beyond the inline cap as path-only attachments instead of dropping
  ## them. Payloads without `mediaPaths` are legacy and keep their text marker.
  var mediaPaths: seq[string] = @[]
  if msg.mediaUrl.len > 0 and msg.mediaFileName.startsWith(AttachmentDirName & "/"):
    mediaPaths.add(msg.mediaFileName)
  ## E18.1: o áudio salvo viaja com caminho/tipo/duração para o turno
  ## transcrever antes de responder (a nota já está no texto).
  let videoPath =
    if msg.mediaKind == imkVideo and
       msg.mediaFileName.startsWith(AttachmentDirName & "/"):
      msg.mediaFileName
    else: ""
  let docPath =
    if msg.mediaKind == imkDocument and
       msg.mediaFileName.startsWith(AttachmentDirName & "/"):
      msg.mediaFileName
    else: ""
  let audioPath =
    if msg.mediaKind in {imkVoice, imkAudio} and
       msg.mediaFileName.startsWith(AttachmentDirName & "/"):
      msg.mediaFileName
    else: ""
  ## A reply carries what it replies to (domain/reply_context_pure).
  let text = withReplyContext(msg.text, msg.quotedText)
  if msg.mediaUrl.len == 0 and recentContext.len == 0 and msg.bot.len == 0 and
     audioPath.len == 0 and docPath.len == 0 and videoPath.len == 0 and
     not msg.isGroup:
    return text
  var j = %* {"text": text, "mediaUrl": msg.mediaUrl,
              "mediaPaths": mediaPaths,
              "mediaGroupId": msg.mediaGroupId, "recentContext": recentContext}
  ## E20.5: pedido nascido em grupo vai ao privado — o payload carrega o
  ## grupo e o destino DM (canais em que o id cru do remetente É o destino:
  ## Telegram, onde o chat privado tem o id numérico da pessoa).
  let dmTarget =
    if msg.isGroup and msg.channel == ckTelegram: msg.rawChannelId else: ""
  if msg.isGroup:
    j["isGroup"] = %true
    j["dmTarget"] = %dmTarget
  if audioPath.len > 0:
    j["audioPath"] = %audioPath
    j["audioKind"] = %mediaKindName(msg.mediaKind)
    j["audioDurationSec"] = %msg.mediaDurationSec
    j["audioMime"] = %msg.mediaMimeType
  if docPath.len > 0:
    j["docPath"] = %docPath
    j["docMime"] = %msg.mediaMimeType
  if videoPath.len > 0:
    j["videoPath"] = %videoPath
    j["videoMime"] = %msg.mediaMimeType
    j["videoDurationSec"] = %msg.mediaDurationSec
  if msg.bot.len > 0:
    j["bot"] = %msg.bot   ## whose persona answers (domain/bots_pure)
  $j

func sessionReplyTo*(msg: InboundMessage): string =
  case msg.channel
  of ckTelegram:
    telegramReplyTarget(msg.chatId, msg.channelId, msg.threadId)
  of ckDiscord:
    if msg.channelId.len > 0: "channel:" & msg.channelId else: ""
  of ckLine:
    msg.chatId
  of ckTeams:
    msg.channelId   ## service, conversation and message (teams_pure.replyTarget)
  of ckMattermost:
    msg.channelId   ## channel, and the thread's root in a channel (mattermost_pure.replyTarget)
  of ckSms:
    msg.channelId   ## the sender's number
  of ckIrc:
    msg.channelId   ## the channel, or the sender's nick
  of ckGoogleChat:
    msg.channelId   ## the space, and the thread in a room (google_chat_pure.replyTarget)
  of ckNtfy:
    msg.channelId   ## the topic
  of ckSimplex:
    msg.channelId   ## the contact id
  of ckBlueBubbles:
    msg.channelId   ## the chat guid
  else:
    ""

proc buildSessionTaskMsg*(msg: InboundMessage;
                          msgId: string;
                          recentContext = ""): AgentMessage =
  newTaskMsg(msgId, tkUserMsg, $msg.userId, encodeSessionPayload(msg, recentContext),
             msg.channel, sessionReplyTo(msg))

## A cauda do transcript basta para as últimas mensagens: o custo de
## `loadRecentContext` acompanha o tamanho da cauda, não o do histórico.
## Medido com o transcript de 5,8 MB desta instalação: 24 ms lendo o arquivo
## inteiro, <1 ms lendo 64 KB da cauda.
const
  RecentContextTailBytes* = 64 * 1024
  RecentContextMaxTailBytes* = 8 * 1024 * 1024

proc appendRecentMessages(content: string; limit: int;
                          skipFirstPartial: bool; lines: var seq[string]) =
  ## Até `limit` mensagens de `content`, da mais nova para a mais antiga.
  ## `skipFirstPartial` descarta a primeira linha quando a leitura começou no
  ## meio dela — a cauda de um arquivo maior que o orçamento.
  if limit <= 0:
    return
  let rawLines = content.splitLines()
  let first = if skipFirstPartial and rawLines.len > 0: 1 else: 0
  for i in countdown(rawLines.high, first):
    let raw = rawLines[i].strip()
    if raw.len == 0:
      continue
    try:
      let j = parseJson(raw)
      let role = j.getOrDefault("role").getStr("").toLowerAscii()
      if role notin ["user", "assistant", "tool"]:
        continue
      let text = j.getOrDefault("text").getStr("").strip()
      let imageUrl = j.getOrDefault("imageUrl").getStr("").strip()
      if role == "tool":
        ## A delivered file/voice is an assistant-side event the person saw,
        ## even though the tool message itself has no assistant text.
        let note = mediaToolNote(text)
        if note.len == 0:
          continue
        lines.add("Assistant: [" & note & "]")
        if lines.len >= limit:
          break
        continue
      if text.len == 0 and imageUrl.len == 0:
        continue
      let label = if role == "user": "User" else: "Assistant"
      let body =
        if text.len > 0 and imageUrl.len > 0:
          text & "\n[image attachment]"
        elif text.len > 0:
          text
        else:
          "[image attachment]"
      lines.add(label & ": " & body)
      if lines.len >= limit:
        break
    except CatchableError:
      discard

proc recentOfSession(fs: FsRuntimePort; path: string; limit: int): seq[string] =
  ## As últimas `limit` mensagens do transcript: pela cauda quando ela basta,
  ## pelo arquivo inteiro quando uma linha sozinha é maior que o orçamento (e
  ## a cauda não completa as mensagens pedidas). Mesmo resultado nos dois
  ## caminhos.
  if fs.readTail != nil:
    var budget = RecentContextTailBytes
    while true:
      let size = fs.fileSize(path).get(-1'i64)
      let tail = fs.readTail(path, budget)
      if tail.isOk:
        var got: seq[string] = @[]
        appendRecentMessages(tail.get(), limit,
                             skipFirstPartial = size < 0 or size > int64(budget),
                             lines = got)
        if got.len >= limit or (size >= 0 and size <= int64(budget)) or
           budget >= RecentContextMaxTailBytes:
          return got
      budget *= 4
      if budget > RecentContextMaxTailBytes:
        break
  var whole: seq[string] = @[]
  appendRecentMessages(fs.readFile(path).valueOr(""), limit, false, whole)
  whole

proc loadRecentContext*(memory: MemoryRuntimePort; fs: FsRuntimePort;
                        userId: UserId;
                        limit = RecentContextMessageLimit): string {.gcsafe.} =
  ## The last user and assistant messages of the latest transcripts. Nothing
  ## when there are none or they cannot be listed.
  if limit <= 0:
    return ""
  let sessionsDir = memory.paddockDir(userId) / "sessions"
  let entries = fs.listDir(sessionsDir).valueOr:
    return ""
  var sessionIds: seq[string] = @[]
  for entry in entries:
    if entry.kind == fekFile and entry.path.endsWith(".jsonl"):
      sessionIds.add(entry.path.extractFilename().changeFileExt(""))
  sessionIds.sort(proc(a, b: string): int = cmp(b, a))
  var lines: seq[string] = @[]
  for sid in sessionIds:
    if lines.len >= limit:
      break
    lines.add recentOfSession(fs, sessionsDir / (sid & ".jsonl"), limit - lines.len)
  lines.reverse()
  lines.join("\n\n")

proc userSkillsDir*(memory: MemoryRuntimePort; userId: UserId): string {.gcsafe.} =
  memory.paddockDir(userId) / "skills"

proc nativeSessionTools*(): seq[ToolDescription] {.gcsafe, raises: [].} =
  result = @[
    ToolDescription(name: ReminderToolName, description: ReminderToolDescription, schemaJson: ReminderToolSchema),
    ToolDescription(name: CurrentTimeToolName, description: CurrentTimeToolDescription, schemaJson: CurrentTimeToolSchema),
    ToolDescription(name: WebFetchToolName, description: WebFetchToolDescription, schemaJson: WebFetchToolSchema),
  ]
  for (n, d, s) in [
    (BashToolName,          BashToolDescription,          BashToolSchema),
    (ReadFileToolName,      ReadFileToolDescription,      ReadFileToolSchema),
    (EditFileToolName,      EditFileToolDescription,      EditFileToolSchema),
    (FsListToolName,        FsListToolDescription,        FsListToolSchema),
    (FsReadToolName,        FsReadToolDescription,        FsReadToolSchema),
    (FsWriteToolName,       FsWriteToolDescription,       FsWriteToolSchema),
    (FsMkdirToolName,       FsMkdirToolDescription,       FsMkdirToolSchema),
    (FsCopyToolName,        FsCopyToolDescription,        FsCopyToolSchema),
    (FsMoveToolName,        FsMoveToolDescription,        FsMoveToolSchema),
    (FsRemoveToolName,      FsRemoveToolDescription,      FsRemoveToolSchema),
    (TextSearchToolName,    TextSearchToolDescription,    TextSearchToolSchema),
    (TextReadToolName,      TextReadToolDescription,      TextReadToolSchema),
    (TextReplaceToolName,   TextReplaceToolDescription,   TextReplaceToolSchema),
    (JsonQueryToolName,     JsonQueryToolDescription,     JsonQueryToolSchema),
    (TableQueryToolName,    TableQueryToolDescription,    TableQueryToolSchema),
    (HttpFetchToolName,     HttpFetchToolDescription,     HttpFetchToolSchema),
    (ArchiveExtractToolName, ArchiveExtractToolDescription, ArchiveExtractToolSchema),
    (ArchiveCreateToolName, ArchiveCreateToolDescription, ArchiveCreateToolSchema),
    (GitInspectToolName,    GitInspectToolDescription,    GitInspectToolSchema),
    (ExecuteCodeToolName,   ExecuteCodeToolDescription,   ExecuteCodeToolSchema),
    (FetchToolName,         FetchToolDescription,         FetchToolSchema),
    (CalcToolName,          CalcToolDescription,          CalcToolSchema),
    (RenderMermaidToolName, RenderMermaidToolDescription, RenderMermaidToolSchema),
    (InspectImageToolName,  InspectImageToolDescription,  InspectImageToolSchema),
    (TranscribeAudioToolName, TranscribeAudioToolDescription, TranscribeAudioToolSchema),
    (TextToSpeechToolName,  TextToSpeechToolDescription,  TextToSpeechToolSchema),
    (SendFileToolName,      SendFileToolDescription,      SendFileToolSchema),
    (RevokePermissionToolName, RevokePermissionToolDescription, RevokePermissionToolSchema),
    (ManageProactiveToolName, ManageProactiveToolDescription, ManageProactiveToolSchema),
    (WatchForToolName, WatchForToolDescription, WatchForToolSchema),
    (EditorReadFileToolName, EditorReadFileToolDescription, EditorReadFileToolSchema),
    (AskToolName,           AskToolDescription,           AskToolSchema),
    (TodoWriteToolName,     TodoWriteToolDescription,     TodoWriteToolSchema),
    (CheckpointToolName,    CheckpointToolDescription,    CheckpointToolSchema),
    (RewindToolName,        RewindToolDescription,        RewindToolSchema),
    (ManageSkillsToolName,  ManageSkillsToolDescription,  ManageSkillsToolSchema),
    (ManageAgentsToolName,  ManageAgentsToolDescription,  ManageAgentsToolSchema),
    (ManageSchedulesToolName, ManageSchedulesToolDescription, ManageSchedulesToolSchema),
    (ManageTasksToolName,   ManageTasksToolDescription,   ManageTasksToolSchema),
    (SkillManageToolName,   SkillManageToolDescription,   SkillManageToolSchema),
    (SkillViewToolName,     SkillViewToolDescription,     SkillViewToolSchema),
    (InsightsToolName,      InsightsToolDescription,      InsightsToolSchema),
    (AskAgentToolName,      AskAgentToolDescription,      AskAgentToolSchema),
    (ConveneAgentsToolName, ConveneAgentsToolDescription, ConveneAgentsToolSchema),
    (SessionSearchToolName, SessionSearchToolDescription, SessionSearchToolSchema),
    (MemoryIngestToolName,  MemoryIngestToolDescription,  MemoryIngestToolSchema),
    (TaskToolName,          TaskToolDescription,          TaskToolSchema),
    (SubmitResultToolName,  SubmitResultToolDescription,  SubmitResultToolSchema),
    (ReportFindingToolName, ReportFindingToolDescription, ReportFindingToolSchema),
    (CancelJobToolName,     CancelJobToolDescription,     CancelJobToolSchema),
    (AwaitToolName,         AwaitToolDescription,         AwaitToolSchema),
    (SpawnSubagentToolName, SpawnSubagentToolDescription, SpawnSubagentToolSchema),
    (AwaitSubagentToolName, AwaitSubagentToolDescription, AwaitSubagentToolSchema),
    (ListSubagentsToolName, ListSubagentsToolDescription, ListSubagentsToolSchema),
    (CancelSubagentToolName, CancelSubagentToolDescription, CancelSubagentToolSchema),
  ]:
    result.add(ToolDescription(name: n, description: d, schemaJson: s))
  if githubToken().len > 0:
    result.add(ToolDescription(name: GithubToolName, description: GithubToolDescription,
                               schemaJson: GithubToolSchema))
  let agents = a2aAgents()
  if agents.len > 0:
    ## E13.4: only the agents the operator listed, each by name.
    result.add(ToolDescription(name: DelegateToolName,
                               description: delegateToolDescription(agents),
                               schemaJson: delegateToolSchema(agents)))
  if webSearchKey().len > 0:
    result.add(ToolDescription(
      name: WebSearchToolName,
      description: WebSearchToolDescription,
      schemaJson: WebSearchToolSchema,
    ))

proc addNativeSessionTools*(tools: seq[ToolDescription]): seq[ToolDescription] {.gcsafe, raises: [].} =
  result = tools
  result.add(nativeSessionTools())

proc mergeUserSkillsIntoSession*(skillsDir: string;
                                 skillRuntimeBuilder: SkillRuntimeBuilder;
                                 skillRuntimePolicyResolver: SkillRuntimePolicyResolver;
                                 sessionClients: var seq[ToolRuntimePort];
                                 sessionTools:   var seq[ToolDescription]) {.gcsafe.}

proc loadSessionContext*(memory: MemoryRuntimePort;
                         userId: UserId;
                         defaults = ProviderDefaults()): SessionContext {.gcsafe.} =
  let ctx = memory.loadContext(userId)
  let homeDir = parentDir(parentDir(memory.paddockDir(userId)))
  SessionContext(
    preferencesMd: ctx.preferencesMd,
    paddockDir: memory.paddockDir(userId),
    providerLabel: providerLabelFromPrefs(ctx.preferencesMd, defaults),
    skillPrompt: buildInstalledRemoteSkillPrompt(loadInstalledRemoteSkills(homeDir)),
  )

proc startSessionToolBundle*(toolClients: seq[ToolRuntimePort];
                             tools: seq[ToolDescription]): SessionToolBundle =
  SessionToolBundle(clients: toolClients, tools: tools)

proc withUserSkills*(input: (string, SkillRuntimeBuilder, SkillRuntimePolicyResolver, SessionToolBundle)): SessionToolBundle {.gcsafe.} =
  let (skillsDir, skillRuntimeBuilder, skillRuntimePolicyResolver, toolBundle) = input
  result = toolBundle
  mergeUserSkillsIntoSession(
    skillsDir, skillRuntimeBuilder, skillRuntimePolicyResolver, result.clients, result.tools)

proc withNativeTools*(toolBundle: SessionToolBundle): SessionToolBundle {.gcsafe, raises: [].} =
  result = toolBundle
  result.tools = result.tools |> addNativeSessionTools

proc mergeUserSkillsIntoSession*(skillsDir: string;
                                 skillRuntimeBuilder: SkillRuntimeBuilder;
                                 skillRuntimePolicyResolver: SkillRuntimePolicyResolver;
                                 sessionClients: var seq[ToolRuntimePort];
                                 sessionTools:   var seq[ToolDescription]) {.gcsafe.} =
  let userSkills = mergeSkills(@[], loadUserSkills(skillsDir))
  for m in userSkills:
    let res = skillRuntimeBuilder(m.script, m.permissions, skillRuntimePolicyResolver(m.name))
    if res.isOk:
      for s in res.value.schemas:
        sessionTools.add(ToolDescription(
          name:        s.name,
          description: s.description,
          schemaJson:  if s.inputSchema != nil: $s.inputSchema else: "",
        ))
      sessionClients.add(res.value.port)

proc buildSessionCompleteFn*(memory: MemoryRuntimePort;
                             userId: UserId;
                             fallbackCompleteFn: CompleteFn;
                             providerRuntimeBuilder: ProviderRuntimeBuilder;
                             providerDefaults = ProviderDefaults();
                             routingHook: RoutingTelemetryHook = nil;
                             routingResultHook: RoutingResultHook = nil;
                             routingFeedbackHook: RoutingFeedbackHook = nil;
                             routingCostHook: RoutingCostHook = nil;
                             routingProviderCooldownHook: RoutingProviderCooldownHook = nil): CompleteFn {.gcsafe.} =
  result = proc(req: CompletionRequest): Result[CompletionResponse, string] =
    let preferencesMd = memory.loadContext(userId).preferencesMd
    let primary = buildCompleteFn(
      applyProviderDefaults(preferencesMd, providerDefaults),
      providerRuntimeBuilder, routingHook, routingResultHook,
      routingFeedbackHook, routingCostHook, routingProviderCooldownHook)
    let fallbacks = if fallbackCompleteFn != nil: @[fallbackCompleteFn] else: @[]
    buildFallbackFn(primary, fallbacks)(req)

proc loadSessionBootstrapPlan*(input: SessionContext): SessionBootstrapPlan {.gcsafe.} =
  let ctx = input
  SessionBootstrapPlan(
    preferencesMd: ctx.preferencesMd,
    paddockDir: ctx.paddockDir,
    providerLabel: ctx.providerLabel,
    skillPrompt: ctx.skillPrompt,
  )

proc buildReaderCompleteFn*(mediaReader: string;
                              providerRuntimeBuilder: ProviderRuntimeBuilder): AsyncCompleteFn {.gcsafe.} =
  ## O leitor multimodal (E18.4): provider/modelo fixos de `[media] reader`,
  ## pela rota de providers existente (executor assíncrono, visão assumida).
  if mediaReader.len == 0 or providerRuntimeBuilder == nil:
    return nil
  let slash = mediaReader.find('/')
  if slash <= 0 or slash == mediaReader.len - 1:
    return nil
  let prefs = ProviderPrefs(providerName: mediaReader[0 ..< slash],
                            modelName: mediaReader[slash + 1 .. ^1])
  result = proc(req: CompletionRequest):
      Future[Result[CompletionResponse, string]] {.async.} =
    let spec = buildProviderSpec(prefs, req.gatewayConversationId)
    await asyncProviderComplete(providerRuntimeBuilder, spec,
                                requestForVision(req, vsYes))

const FluidDeciderSystemPrompt* =
  "Você é o decisor de proatividade de um assistente pessoal. A pessoa " &
  "pediu para ser avisada se algo acontecesse (o ITEM). Com base no " &
  "contexto dela, decida se JÁ dá para avisar. Se der, responda SOMENTE " &
  "com a mensagem curta e gentil para ela (no máximo 240 caracteres, sem " &
  "markdown, sem aspas). Se ainda não der, responda exatamente: NADA"

proc buildFluidDecider*(memory: MemoryRuntimePort;
                        providerRuntimeBuilder: ProviderRuntimeBuilder;
                        auxModel: string;
                        costPer1mUsd: float = 0.0): FluidDeciderFn {.gcsafe.} =
  ## E24.2: o decisor de produção — modelo auxiliar barato (auxModel =
  ## "provider/modelo" de DONKEY_PROACTIVE_MODEL; vazio = a rota da
  ## pessoa) avaliando UM item vigiado com o contexto dela. Síncrono
  ## (heartbeat); falha vira decisão vazia (nada sai, item fica).
  if providerRuntimeBuilder == nil or memory.loadContext == nil:
    return nil
  result = proc(userId: UserId; watchText: string): FluidDecision
      {.gcsafe, raises: [].} =
    let ctx = memory.loadContext(userId)
    var prefsMd = ctx.preferencesMd
    if auxModel.len > 0:
      let slash = auxModel.find('/')
      if slash > 0 and slash < auxModel.len - 1:
        var lines: seq[string]
        for line in prefsMd.splitLines:
          let trimmed = line.strip
          if trimmed.startsWith("provider") or trimmed.startsWith("model"):
            continue
          lines.add line
        lines.add "provider = \"" & auxModel[0 ..< slash] & "\""
        lines.add "model = \"" & auxModel[slash + 1 .. ^1] & "\""
        prefsMd = lines.join("\n")
    let bundle = try:
      buildProviderBundle(prefsMd, providerRuntimeBuilder)
    except Exception:  ## effect boundary: callee raises are unannotated
      return FluidDecision()
    if bundle.completeFn == nil:
      return FluidDecision()
    var context = ctx.memoryMd.strip
    if context.len > 2000:
      context = context[0 ..< 2000]
    let userText = "ITEM: " & watchText &
      (if context.len > 0: "\n\nCONTEXTO DA PESSOA:\n" & context else: "")
    let resp = try:
      bundle.completeFn(CompletionRequest(
        system: FluidDeciderSystemPrompt,
        messages: @[ChatMessage(role: "user", text: userText)],
        maxTokens: 200))
    except CatchableError:  ## effect boundary: callee raises are unannotated
      return FluidDecision()
    if resp.isErr:
      return FluidDecision()
    let text = resp.get().text.strip
    let cost = decisionCostUsd(resp.get().inputTokens + resp.get().outputTokens,
                               costPer1mUsd)
    FluidDecision(text: if text.toLowerAscii == "nada": "" else: text,
                  costUsd: cost)

proc withSessionCompleteFn*(fallbackCompleteFn: CompleteFn;
                            providerRuntimeBuilder: ProviderRuntimeBuilder;
                            memory: MemoryRuntimePort;
                            userId: UserId;
                            providerDefaults: ProviderDefaults;
                            routingHook: RoutingTelemetryHook;
                            routingResultHook: RoutingResultHook;
                            routingFeedbackHook: RoutingFeedbackHook;
                            routingCostHook: RoutingCostHook;
                            routingProviderCooldownHook: RoutingProviderCooldownHook;
                            mediaReader: string = "";
                            plan: SessionBootstrapPlan): SessionBootstrapPlan {.gcsafe.} =
  result = plan
  result.readerCompleteFn = buildReaderCompleteFn(mediaReader, providerRuntimeBuilder)
  result.completeFn = buildSessionCompleteFn(
    memory, userId, fallbackCompleteFn, providerRuntimeBuilder, providerDefaults,
    routingHook, routingResultHook, routingFeedbackHook, routingCostHook,
    routingProviderCooldownHook)
  if providerRuntimeBuilder != nil:
    result.asyncCompleteFn = buildAsyncCompleteFn(
      applyProviderDefaults(plan.preferencesMd, providerDefaults),
      providerRuntimeBuilder, routingHook, routingResultHook,
      routingFeedbackHook, routingCostHook, routingProviderCooldownHook,
      credentialResultHook = proc(providerName, key: string; ok: bool;
                                  error: string) {.gcsafe.} =
        noteCredentialResult(providerName, key, ok, error),
      credentialNextHook = proc(providerName, currentKey: string): string {.gcsafe.} =
        nextCredentialKey(providerName, currentKey),
      fallbackCompleteFn = fallbackCompleteFn)
    result.streamRouting = StreamRouting(
      route: buildStreamRouteFn(
        applyProviderDefaults(plan.preferencesMd, providerDefaults),
        routingFeedbackHook, routingCostHook, routingProviderCooldownHook),
      runtime: providerRuntimeBuilder)
  result.errorExplainFn = fallbackCompleteFn

func scopedRequest(req: CompletionRequest; conversationId: string): CompletionRequest =
  result = req
  if result.gatewayConversationId.len == 0:
    result.gatewayConversationId = conversationId

proc scopeComplete(complete: CompleteFn; affinity: ConversationAffinity): CompleteFn {.gcsafe.} =
  if complete == nil: return nil
  result = proc(req: CompletionRequest): Result[CompletionResponse, string]
      {.gcsafe, raises: [].} =
    complete(scopedRequest(req, affinity.id))

proc scopeAsyncComplete(complete: AsyncCompleteFn; affinity: ConversationAffinity): AsyncCompleteFn {.gcsafe.} =
  if complete == nil: return nil
  result = proc(req: CompletionRequest): Future[Result[CompletionResponse, string]]
      {.gcsafe.} =
    complete(scopedRequest(req, affinity.id))

proc withConversationAffinity*(bootstrap: SessionBootstrap;
                               affinity: ConversationAffinity): SessionBootstrap {.gcsafe.} =
  ## Applied only after the ingress decision has acquired the persisted
  ## SessionEntry. The loop-owned scope changes only when the actor starts a new conversation.
  result = bootstrap
  result.completeFn = scopeComplete(bootstrap.completeFn, affinity)
  result.asyncCompleteFn = scopeAsyncComplete(bootstrap.asyncCompleteFn, affinity)
  result.readerCompleteFn = scopeAsyncComplete(bootstrap.readerCompleteFn, affinity)
  result.errorExplainFn = scopeComplete(bootstrap.errorExplainFn, affinity)
  let route = bootstrap.streamRouting.route
  if route != nil:
    result.streamRouting.route = proc(req: CompletionRequest): Option[ProviderSpec]
        {.gcsafe, raises: [].} =
      route(scopedRequest(req, affinity.id))

func withSessionToolBundle*(toolBundle: SessionToolBundle;
                            plan: SessionBootstrapPlan): SessionBootstrapPlan =
  result = plan
  result.clients = toolBundle.clients
  result.tools = toolBundle.tools

func finalizeSessionBootstrap*(plan: SessionBootstrapPlan): SessionBootstrap =
  SessionBootstrap(
    completeFn: plan.completeFn,
    asyncCompleteFn: plan.asyncCompleteFn,
    readerCompleteFn: plan.readerCompleteFn,
    streamRouting: plan.streamRouting,
    errorExplainFn: plan.errorExplainFn,
    paddockDir: plan.paddockDir,
    clients: plan.clients,
    tools: plan.tools,
    providerLabel: plan.providerLabel,
    skillPrompt: plan.skillPrompt,
  )

proc buildSessionToolBundle*(memory:      MemoryRuntimePort;
                             userId:      UserId;
                             skillRuntimeBuilder: SkillRuntimeBuilder;
                             skillRuntimePolicyResolver: SkillRuntimePolicyResolver;
                             toolClients: seq[ToolRuntimePort];
                             tools:       seq[ToolDescription]): SessionToolBundle {.gcsafe.} =
  let skillsDir = userSkillsDir(memory, userId)
  ((skillsDir, skillRuntimeBuilder, skillRuntimePolicyResolver,
    startSessionToolBundle(toolClients, tools)) |>
    withUserSkills) |>
    withNativeTools

proc buildSessionBootstrap*(memory:      MemoryRuntimePort;
                            userId:      UserId;
                            completeFn:  CompleteFn;
                            providerRuntimeBuilder: ProviderRuntimeBuilder;
                            providerDefaults = ProviderDefaults();
                            skillRuntimeBuilder: SkillRuntimeBuilder;
                            skillRuntimePolicyResolver: SkillRuntimePolicyResolver;
                            toolClients: seq[ToolRuntimePort];
                            tools:       seq[ToolDescription];
                            routingHook: RoutingTelemetryHook = nil;
                            routingResultHook: RoutingResultHook = nil;
                            routingFeedbackHook: RoutingFeedbackHook = nil;
                            routingCostHook: RoutingCostHook = nil;
                            routingProviderCooldownHook: RoutingProviderCooldownHook = nil;
                            subagentWorkspace: SubagentWorkspacePort = SubagentWorkspacePort();
                            mediaReader: string = ""): SessionBootstrap {.gcsafe.} =
  let toolBundle = buildSessionToolBundle(
    memory, userId, skillRuntimeBuilder, skillRuntimePolicyResolver, toolClients, tools)
  result =
    (((loadSessionContext(memory, userId, providerDefaults) |>
       loadSessionBootstrapPlan) |>->
       withSessionCompleteFn(
         completeFn, providerRuntimeBuilder, memory, userId, providerDefaults,
         routingHook, routingResultHook, routingFeedbackHook, routingCostHook,
         routingProviderCooldownHook, mediaReader = mediaReader)) |>->
       withSessionToolBundle(toolBundle)) |>
       finalizeSessionBootstrap
  result.subagentWorkspace = subagentWorkspace
