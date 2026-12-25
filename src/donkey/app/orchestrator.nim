## OrchestratorAgent — per-session actor: debounce → memory → LLM → reply.
##
## Lifecycle:
##   Daemon spawns runOrchestrator as an asyncSpawn task (fire-and-forget).
##   The orchestrator loops forever, one collectWithDebounce cycle per turn.
##
## Onboarding state machine (new users):
##   opWakeUp → send wakeup + mode keyboard → opModeChoice
##   opModeChoice → Guided: sample the constellation (opGuidedTraits),
##                            keep or reborn, write the nucleus → opNameChoice
##               → Free: conversational LLM with IDENTITY_READY: core → opNameChoice
##   opNameChoice → save identity → opUserName → opUserTimezone → opUserLanguage → opDone
##   opDone → normal LLM conversation with personality-aware system prompt.
##
## Debounce:
##   collectWithDebounce awaits the first task message, then keeps collecting
##   additional messages arriving within `DebounceWindowMs` using Chronos
##   withTimeout. Merged text is dispatched to the LLM as a single turn.
##
## Streaming:
##   When a StreamFactory is provided, the LLM call runs in a dedicated OS
##   thread that builds its own provider closure, so SSE reading does not
##   block the Chronos event loop and no closure is shared between threads.
##   Tokens flow via a `threading` channel polled with sleepAsync(30ms).
##   Every StreamFlushMs the
##   orchestrator flushes accumulated tokens to the global outbox as an
##   OutboundMessage with isPartial=true. The final flush has isPartial=false.

import std/[monotimes, os, strutils]
import chronos
import chronos/asyncsync
import ../core/pipeops
import ../core/debounce
import ../core/log
import ../core/onboarding/onboarding
import ../core/agent_events
import ../core/memory/blackboard
import ../core/tooling/tool_loop
import ../domain/agent_message
import ../domain/gateway/identity_pure
import ../domain/memory/capture_pure
import ../domain/subagent_pure
import ../domain/turn_trace_pure
import ./turn_traces
import ./proactive_runtime
import ./dispatch_runtime
import ./otlp_export
import ./learned_skills
import ./background_review
import ./curator
import ../domain/skills/curator_pure
import ../domain/skills/review_pure
import ./offloop_io
import ../domain/memory/provenance_pure
import ../domain/message
import ../domain/personality
import ../domain/agents/named_agent_pure
import ./named_agents
import ../domain/providers/media_pure
import ../config/types as cfgTypes
import ../config/environment
import ./memory_consolidation
import ./session_manager
import ./metrics
import ./sandbox
import ../ports/provider
import ../ports/subagent_workspace
import ../ports/memory
import ../ports/reminders
import ../ports/schedules
import ../ports/backtrail
import ./presearch
import ../ports/process
import ../ports/attachment_store
import ../ports/http
import ../ports/fs
import ../ports/tool
import ./memory_agent
import ./tool_agent
import ./session_state
import ./channel_prefs_parse
import ./native_tools
import ./inbound_media
import ../domain/media/pdf_pure
import ./tools/audio_tools
import ../domain/media/inbound_pure
import ./approval_runtime
import ./editor_files
import ./credential_runtime
import ./onboarding_runtime
import ./tool_loop_runtime
import ./subagent_runtime
import ./compaction
import ../domain/compaction_pure
import ./prompt_building
import ./provider_executor
import ./review_runtime
import ../core/security/dm_policy
import ../infra/queue/nonblocking
import ../ports/turn_journal

# Re-export public API from extracted modules
export onboarding
export onboarding_runtime
export tool_loop_runtime
export prompt_building

const DebounceWindowMs* = MinWindowMs
  ## Base window kept for callers that do not pass a `DebounceConfig`.

proc nowMonoMs*(): int64 =
  ## Monotonic milliseconds, immune to wall-clock adjustments. Kept in the app
  ## layer so `core/debounce` stays effect-free.
  getMonoTime().ticks div 1_000_000

proc debounceConfigFromEnv*(env: Environment): DebounceConfig =
  ## Reads DONKEY_DEBOUNCE_* overrides. Invalid or non-positive values fall
  ## back to the compiled policy, so a bad env cannot disable debouncing.
  proc posInt(name: string; fallback: int64): int64 =
    let raw = env.stripped(name)
    if raw.len == 0:
      return fallback
    let parsed = try:
      raw.parseInt
    except ValueError:
      return fallback
    if parsed <= 0: fallback else: parsed

  result = defaultDebounceConfig()
  result.minWindowMs = posInt("DONKEY_DEBOUNCE_MIN_MS", result.minWindowMs)
  result.maxWindowMs = posInt("DONKEY_DEBOUNCE_MAX_MS", result.maxWindowMs)
  result.perPartExtMs = posInt("DONKEY_DEBOUNCE_PER_PART_MS", result.perPartExtMs)
  result.shortMsgThreshold = posInt(
    "DONKEY_DEBOUNCE_SHORT_MSG_CHARS", result.shortMsgThreshold.int64).int
  result.shortExtMs = posInt("DONKEY_DEBOUNCE_SHORT_EXT_MS", result.shortExtMs)
  if result.maxWindowMs < result.minWindowMs:
    result.maxWindowMs = result.minWindowMs

func suppressToolProgressFromEnv*(env: Environment): bool =
  ## Hides the `🔧 tool [n]` progress messages for deployments that only want
  ## the final answer and approval prompts. Set DONKEY_SUPPRESS_TOOL_PROGRESS=1.
  env.stripped("DONKEY_SUPPRESS_TOOL_PROGRESS").toLowerAscii() in
    ["1", "true", "yes", "on"]

func turnKindLabel(kind: TaskKind): string =
  ## The `kind` label of a turn metric: user, schedule, heartbeat, or the
  ## task kind's own name for the rest.
  case kind
  of tkUserMsg: "user"
  of tkSchedule: "schedule"
  of tkHeartbeat: "heartbeat"
  of tkSubagentResult: "subagent"
  else: ($kind)[2 .. ^1].toLowerAscii

# ── Orchestrator state and pipe ops ────────────────────────────────────────────

type OrchestratorState = object
  env*:           Environment  ## the snapshot settings are read from
  reminders*:     ReminderPort ## where the reminder tool schedules
  schedules*:     SchedulePort ## where manage_schedules keeps recurring jobs
  backtrail*:    BacktrailPort ## pre-search for messages about the past
  streamRouting*: StreamRouting ## stream through the turn's route
  process*:       ProcessRuntimePort ## where the bash and archive tools run
  attachments*:   AttachmentStorePort ## where generated files are kept
  history*:       ConversationHistory
  debugMode*:     bool
  showReasoning*: bool
  lastUserId*:    UserId
  onboarding*:    OnboardingRuntime
  identity*:      IdentityRuntime
  completedBootstrapTargets*: seq[string]
  turnSeq*:       int
  blackboard*:    Blackboard
  lastConsolidatedFingerprint*: string
  subagents*:     SubagentManager
  stopGeneration*: uint64
  sessionId*:     string
  affinityReset*: bool           ## accepted new/reset control, consumed by actor loop
  sandboxGate*:   SandboxGate ## shared session sandbox mount gate
  journal*:       TurnJournalPort ## turns in flight, for resuming after a crash
  botPersonas*:   BotPersonas     ## the operator's personas for `[[bots]]` (E3)
  turnId*:        string          ## the journal id of the turn running now
  lastTurnEndedMs*: int64         ## when the last turn ended: is the prompt cache still warm

func newOrchestratorState*(): OrchestratorState =
  OrchestratorState(
    history: newHistory(),
    debugMode: false,
    showReasoning: true,
    onboarding: OnboardingRuntime(phase: opWakeUp),
    identity: IdentityRuntime(),
    completedBootstrapTargets: @[],
    blackboard: newBlackboard(12),
  )

func nextTurn*(state: OrchestratorState): OrchestratorState =
  result = state
  inc result.turnSeq

func streamIdFor*(state: OrchestratorState; userId: string): string =
  userId & "-" & $state.turnSeq

func withLastUser*(uid: UserId; state: OrchestratorState): OrchestratorState =
  result = state
  result.lastUserId = uid

func withControlResult*(controlResult: onboarding_runtime.ControlTaskResult;
                        state: OrchestratorState): OrchestratorState =
  result = state
  result.history = controlResult.history
  result.onboarding = controlResult.onboarding
  result.identity = controlResult.identity
  result.debugMode = controlResult.debugMode
  result.showReasoning = controlResult.showReasoning

func withOnboardingResult*(onboardingResult: onboarding_runtime.OnboardingTurnResult;
                           state: OrchestratorState): OrchestratorState =
  result = state
  result.history = onboardingResult.history
  result.onboarding = onboardingResult.onboarding
  result.identity = onboardingResult.identity

func bootstrapTargetKey(channel: ChannelKind; replyTo: string): string =
  $channel & ":" & (if replyTo.len > 0: replyTo else: "_default")

func withCompletedBootstrapTarget*(channel: ChannelKind;
                                   replyTo: string;
                                   state: OrchestratorState): OrchestratorState =
  result = state
  let key = bootstrapTargetKey(channel, replyTo)
  if key notin result.completedBootstrapTargets:
    result.completedBootstrapTargets.add(key)

func withoutCompletedBootstrapTarget*(channel: ChannelKind;
                                      replyTo: string;
                                      state: OrchestratorState): OrchestratorState =
  result = state
  let key = bootstrapTargetKey(channel, replyTo)
  result.completedBootstrapTargets = result.completedBootstrapTargets.filterIt(it != key)

func hasCompletedBootstrapTarget*(state: OrchestratorState;
                                  channel: ChannelKind;
                                  replyTo: string): bool =
  bootstrapTargetKey(channel, replyTo) in state.completedBootstrapTargets

func withTurnPrep*(turnPrep: prompt_building.NormalTurnPrep;
                   state: OrchestratorState): OrchestratorState =
  result = state
  result.history = turnPrep.history
  result.identity.name = turnPrep.agentName
  result.identity.traits = turnPrep.agentTraits
  result.identity.identityLoaded = turnPrep.identityLoaded
  result.onboarding.phase = turnPrep.obPhase
  result.showReasoning = turnPrep.showReasoning

func withLoopResult*(loopResult: ToolLoopRunResult;
                     state: OrchestratorState): OrchestratorState =
  result = state
  result.history = loopResult.history

# ── Native context builder ─────────────────────────────────────────────────────

proc buildNativeCtx*(uid: UserId;
                     channel: ChannelKind;
                     globalOutbox: AsyncQueue[OutboundMessage];
                     session: ptr SessionEntry;
                     memory: MemoryRuntimePort;
                     completeFn: CompleteFn;
                     http: HttpRuntimePort;
                     fs: FsRuntimePort;
                     cfg: cfgTypes.DonkeyConfig;
                     tools: seq[ToolDescription];
                     log: Logger;
                     paddockDir: string;
                     sandboxMode: SandboxMode;
                     sandboxRuntimeCmd: string;
                     sandboxImage: string): NativeCtx =
  result = NativeCtx(
    uid:          uid,
    channel:      channel,
    outbox:       globalOutbox,
    session:      session,
    memory:       memory,
    completeFn:   completeFn,
    http:         http,
    fs:           fs,
    searchApiKey: webSearchKey(),
    env:          cfg.env,
    webAllowlist: cfg.webAllowlist,
    toolWebPolicy: cfg.toolWebPolicy,
    tools:        tools,
    approval:     currentApprovalService(),
    dispatch:     currentDispatchPort(),
    computers:    currentComputers(),
    editorFiles:  currentEditorFiles(),
    githubPolicy: cfg.githubPolicy,
    log:          log,
    paddockDir:   paddockDir,
    sandboxMode:  sandboxMode,
    sandboxRuntimeCmd: sandboxRuntimeCmd,
    sandboxImage: sandboxImage,
    sandboxAllowHostFallback: cfg.sandboxAllowHostFallback,
    sandboxAllowNetwork: cfg.sandboxAllowNetwork,
    sandboxReadOnlyRootfs: cfg.sandboxReadOnlyRootfs,
  )

proc exportTraceAndLog(env: Environment; trace: TurnTrace; log: Logger) {.async: (raises: []).} =
  let sent = await exportTurnTrace(env, trace, offLoopIo())
  if sent.isErr:
    log.warn("turn trace export: " & sent.error)

proc reviewAndLog(callModel: AsyncCompleteFn; fs: FsRuntimePort; paddockDir: string;
                  history: seq[ChatMessage]; settings: ReviewSettings; env: Environment;
                  uid: string; log: Logger) {.async: (raises: []).} =
  ## The background review (E7.4): what it kept goes to the log.
  try:
    let kept = await runReview(callModel, fs, paddockDir, history, settings, epochMs())
    if kept.isErr:
      log.warn("review " & uid & ": " & kept.error)
    elif kept.get.len > 0 and kept.get.toLowerAscii != "nothing":
      log.info("review " & uid & ": " & kept.get)
    ## The curator (E7.6) rides on the review: at most every few days, on the
    ## same auxiliary route, still off the turn.
    let curator = curatorSettings(env)
    if curatorDueFor(fs, paddockDir, curator, epochMs()):
      let tended = await runCuratorPass(callModel, fs, paddockDir, curator, epochMs(),
                                        provider = settings.provider, model = settings.model,
                                        strictRoute = settings.strictRoute)
      if tended.isErr: log.warn("curator " & uid & ": " & tended.error)
      elif tended.get != "nothing": log.info("curator " & uid & ": " & tended.get)
  except CatchableError as e:
    log.warn("review " & uid & ": " & e.msg)

# ── User turn setup ───────────────────────────────────────────────────────────

type UserTurnSetup = object
  uid:         UserId
  streamId:    string
  userText:    string
  isNewUser:   bool
  nativeCtx:   NativeCtx
  typingLoop:  TypingFlag

proc prepareUserTurnSetup(globalOutbox: AsyncQueue[OutboundMessage];
                          session: ptr SessionEntry;
                          memory: MemoryRuntimePort;
                          completeFn: CompleteFn;
                          http: HttpRuntimePort;
                          fs: FsRuntimePort;
                          tools: seq[ToolDescription];
                          webAllowlist: seq[string];
                          toolWebPolicy: seq[cfgTypes.ToolWebPolicy];
                          paddockDir: string;
                          typingFn: TypingFn;
                          log: Logger;
                          sandboxMode: SandboxMode;
                          sandboxRuntimeCmd: string;
                          sandboxImage: string;
                          msg: AgentMessage;
                          stateRuntime: OrchestratorState): UserTurnSetup =
  result.uid = UserId(msg.userId)
  result.streamId = stateRuntime.streamIdFor(msg.userId)
  let payload = msg.payload |> decodeUserPayload
  result.userText = payload.text
  result.isNewUser =
    not isApiUserId(result.uid) and
    not onboarding_runtime.safeHasProfile(memory, result.uid) and
    not stateRuntime.hasCompletedBootstrapTarget(msg.channel, msg.replyTo)
  result.nativeCtx = buildNativeCtx(
    result.uid, msg.channel, globalOutbox, session, memory, completeFn, http, fs,
    cfgTypes.DonkeyConfig(
      home: "", paddocks: "", logLevel: log.minLevel, logFile: "",
      defaultProvider: "", defaultModel: "",
      webAllowlist: webAllowlist, toolWebPolicy: toolWebPolicy,
      skillNetPolicy: @[], sandboxMode: sandboxMode,
      sandboxRuntimeCmd: sandboxRuntimeCmd, sandboxImage: sandboxImage,
      sandboxAllowHostFallback: false, sandboxAllowNetwork: false,
      sandboxReadOnlyRootfs: true, wasmShellPath: "",
      dmPolicy: DmPolicyOpen, wiring: false, env: stateRuntime.env),
    tools, log,
    paddockDir, sandboxMode, sandboxRuntimeCmd, sandboxImage)
  result.nativeCtx.replyTo = msg.replyTo
  result.nativeCtx.sandboxGate = stateRuntime.sandboxGate
  result.nativeCtx.reminders = stateRuntime.reminders
  result.nativeCtx.schedules = stateRuntime.schedules
  result.nativeCtx.process = stateRuntime.process
  result.nativeCtx.attachments = stateRuntime.attachments
  result.nativeCtx.stopGeneration = stateRuntime.stopGeneration
  ## Recorded per turn: a `/stop` that arrives after this point aborts the
  ## turn; one that arrived before it belongs to an earlier turn.
  result.nativeCtx.userInterrupt = currentUserInterrupt($result.uid)
  result.nativeCtx.scopeSessionId = stateRuntime.sessionId
  result.nativeCtx.isGroup = payload.isGroup
  result.nativeCtx.dmTarget = payload.dmTarget
  fs.createDir(paddockDir).isOkOr:
    log.warn("paddock " & paddockDir & " not created: " & error)
  result.typingLoop = startTypingLoop(typingFn, result.uid, msg.channel)

# ── Control task dispatcher ───────────────────────────────────────────────────

proc handleControlTask(globalOutbox: AsyncQueue[OutboundMessage];
                       memory: MemoryRuntimePort;
                       completeFn: CompleteFn;
                        uid: UserId;
                       channel: ChannelKind;
                       replyTo: string;
                        msg: AgentMessage;
                       history: ConversationHistory;
                       onboarding: OnboardingRuntime;
                       identity: IdentityRuntime;
                       debugMode: bool;
                       showReasoning: bool;
                       log: Logger;
                       sessionId: string): Future[onboarding_runtime.ControlTaskResult] {.async.} =
  var currentOnboarding = onboarding
  var currentIdentity = identity
  if msg.taskKind in {tkPersonalityChoice, tkNameChoice} and
     currentOnboarding.phase == opWakeUp and
     not onboarding_runtime.safeHasCompletedBootstrap(memory, uid):
    (currentOnboarding, currentIdentity) =
      onboarding_runtime.safeRestoreOnboardingState(memory, uid)
  result.history = history
  result.onboarding = currentOnboarding
  result.identity = currentIdentity
  result.debugMode = debugMode
  result.showReasoning = showReasoning

  case msg.taskKind
  of tkReset:
    let (nextHistory, nextOnboarding, resetApplied) = await onboarding_runtime.handleResetControlTask(
      globalOutbox, memory, uid, channel, replyTo, log, sessionId, result.history)
    result.history = nextHistory
    if resetApplied:
      result.onboarding = nextOnboarding
      result.identity = IdentityRuntime()
    result.resetApplied = resetApplied
    result.handled = true

  of tkDebugToggle:
    result.debugMode = await onboarding_runtime.handleDebugToggleControlTask(
      globalOutbox, uid, channel, replyTo, result.debugMode)
    result.handled = true

  of tkNew:
    result.history = await onboarding_runtime.handleNewSessionTask(
      globalOutbox, memory, uid, channel, replyTo, sessionId, result.history)
    result.handled = true

  of tkStop:
    await onboarding_runtime.sendReplyText(globalOutbox, uid, channel, replyTo, "🛑 Parado.")
    result.handled = true

  of tkRestart:
    result.history = await onboarding_runtime.handleNewSessionTask(
      globalOutbox, memory, uid, channel, replyTo, sessionId, result.history)
    result.handled = true

  of tkBind:
    await onboarding_runtime.sendReplyText(globalOutbox, uid, channel, replyTo, "🔗 Bind: funcionalidade em implementação.")
    result.handled = true

  of tkPersonalityChoice, tkNameChoice:
    (result.onboarding, result.identity, result.handled) = await onboarding_runtime.handleOnboardingControlTask(
      globalOutbox, memory, completeFn, uid, channel, replyTo,
      msg, result.onboarding, result.identity)

  else:
    discard

# ── User turn handler ─────────────────────────────────────────────────────────

proc effectHook(journal: TurnJournalPort; turnId: string;
                log: Logger): BeforeEffectFn =
  ## The turn journal's write-ahead for one turn's tools.
  if not journal.hasTurnJournal or turnId.len == 0:
    return nil
  result = proc(toolName: string) {.gcsafe, raises: [].} =
    journal.markEffect(turnId, toolName).isOkOr:
      log.warn("turn journal: " & error)

proc beginJournalledTurn(journal: TurnJournalPort; msg: AgentMessage;
                         log: Logger): string =
  ## Records a person's turn before it runs and returns its journal id; ""
  ## when nothing is journalled. Background turns fire again on their own,
  ## and an API turn's caller is gone after a crash.
  if not journal.hasTurnJournal or msg.taskKind != tkUserMsg or
      isApiUserId(UserId(msg.userId)):
    return ""
  let startedMs = epochMs()
  let record = TurnRecord(
    id: (if msg.resumeOf.len > 0: msg.resumeOf
         else: newTurnId(startedMs, msg.userId, msg.id)),
    userId: msg.userId, channel: msg.channel, replyTo: msg.replyTo,
    payload: msg.payload,
    preview: turnPreview(decodeUserPayload(msg.payload).text),
    startedMs: startedMs,
    resumes: (if msg.resumeOf.len > 0: 1 else: 0))
  journal.begin(record).isOkOr:
    log.warn("turn journal: " & error)
    return ""
  record.id

proc handleUserTurn(globalOutbox: AsyncQueue[OutboundMessage];
                    memInbox: AsyncQueue[AgentMessage];
                    toolInbox: AsyncQueue[AgentMessage];
                    memOut: AsyncQueue[AgentMessage];
                    toolOut: AsyncQueue[AgentMessage];
                    session: ptr SessionEntry;
                    memory: MemoryRuntimePort;
                    completeFn: CompleteFn;
                    errorExplainFn: CompleteFn;
                    http: HttpRuntimePort;
                    fs: FsRuntimePort;
                    streamFactory: StreamFactory;
                    tools: seq[ToolDescription];
                    webAllowlist: seq[string];
                    toolWebPolicy: seq[cfgTypes.ToolWebPolicy];
                    paddockDir: string;
                    typingFn: TypingFn;
                    log: Logger;
                    providerLabel: string;
                    sandboxMode: SandboxMode;
                    sandboxRuntimeCmd: string;
                    sandboxImage: string;
                    toolsSuffix: string;
                    state: SessionState;
                    msg: AgentMessage;
                    stateRuntime: OrchestratorState;
                    asyncCompleteFn: AsyncCompleteFn = nil;
                    readerCompleteFn: AsyncCompleteFn = nil;
                    reviewRt: ReviewRuntime = nil): Future[OrchestratorState] {.async.} =
  result = stateRuntime |> nextTurn
  ## E24.2: a pessoa falou — a fluida pendente (se havia) foi respondida.
  discard noteUserSpoke(fs, paddockDir, epochMs())
  var turnSetup = prepareUserTurnSetup(
    globalOutbox, session, memory, completeFn, http, fs, tools, webAllowlist, toolWebPolicy,
    paddockDir, typingFn, log,
    sandboxMode, sandboxRuntimeCmd, sandboxImage, msg, result)
  turnSetup.nativeCtx.asyncCompleteFn = asyncCompleteFn
  turnSetup.nativeCtx.readerComplete = readerCompleteFn
  ## Before the subagent runtime copies the context: a child's tools are
  ## this turn's effects too.
  turnSetup.nativeCtx.beforeEffect = effectHook(result.journal, result.turnId, log)
  attachSubagentRuntime(turnSetup.nativeCtx, result.subagents)

  if turnSetup.isNewUser and not isApiUserId(turnSetup.uid):
    if result.onboarding.phase == opWakeUp and not result.identity.identityLoaded:
      (result.onboarding, result.identity) =
        onboarding_runtime.safeRestoreOnboardingState(memory, turnSetup.uid)
    let onboardingResult = await onboarding_runtime.handleOnboardingTurn(
      globalOutbox, memory, completeFn, turnSetup.uid, msg.channel, msg.replyTo, turnSetup.userText,
      result.history, result.onboarding, result.identity)
    result =
      result |>->
      withOnboardingResult(onboardingResult)
    if onboardingResult.handled:
      return

  let preferencesMd = memory.loadContext(turnSetup.uid).preferencesMd
  let prefs = parseChannelPrefs(preferencesMd)
  let showReasoning = prefs.reasoning == "on"

  var identityLoaded = result.identity.identityLoaded
  var agentName = result.identity.name
  var agentTraits = result.identity.traits
  var obPhase = result.onboarding.phase

  if not identityLoaded:
    (agentName, agentTraits) = onboarding_runtime.safeLoadIdentity(memory, turnSetup.uid)
    identityLoaded = true
    obPhase = opDone

  var systemBase = buildSystemBase(agentTraits, agentName, toolsSuffix)
  ## E19.3: acessibilidade fixa para todos + tamanho pedido pela pessoa.
  systemBase &= "\n\n## Acessibilidade\n" & responseAccessInstructions(prefs.length)

  var userPayload = decodeUserPayload(msg.payload)
  ## `/learn [source]` and `/refine` (E7.5) are turns with a prompt of their
  ## own: the agent learns with the tools it has, in the conversation.
  if msg.taskKind == tkUserMsg:
    let learning = learningCommandPrompt(userPayload.text)
    if learning.isSome:
      userPayload.text = learning.get
      turnSetup.userText = learning.get   ## the text the turn sends
  ## `@name` at the start makes this turn one of the user's named agents: its
  ## persona and notes, its model when it has one; the memory and the
  ## conversation stay shared (the message keeps its `@name` in the history).
  var routeProvider = ""
  var routeModel = ""
  var routeStrict = false   ## the agent's provider is the only route (finding 2)
  var turnStreamFactory = streamFactory
  ## A message that came through one of the `[[bots]]` is answered with that
  ## bot's persona (an agent in {home}/agents), unless it names an agent.
  let mention = agentMention(userPayload.text)
  let persona =
    if mention.isSome:
      loadNamedAgent(fs, paddockDir, mention.get.name).map(
        proc(a: LoadedAgent): Option[LoadedAgent] = some(a))
    else:
      loadBotPersona(fs, result.botPersonas, userPayload.bot)
  if persona.isErr:
    if mention.isSome:
      log.warn("named agent " & mention.get.name & " not loaded: " & persona.error)
    else:
      log.warn("bot " & userPayload.bot & ": persona not loaded: " & persona.error)
  if persona.isOk and persona.get.isSome:
    let loaded = persona.get.get
    block:
      let agent = loaded.agent
      systemBase = namedAgentSystem(agent, loaded.notes, toolsSuffix)
      routeProvider = agent.provider
      routeModel = agent.model
      routeStrict = agent.providerIsStrict
      if agent.provider.len > 0 and result.streamRouting.route == nil:
        ## Without a stream route the session's stream is the user's default
        ## provider: the agent's own model is reached through routing,
        ## without streaming. With one, the stream follows the agent's route.
        turnStreamFactory = StreamFactory()
      log.info($turnSetup.uid & " -> named agent " & agent.name &
               (if agent.provider.len > 0: " (" & agent.provider & ")" else: ""))
  if msg.taskKind in {tkHeartbeat, tkSchedule} and routeProvider.len == 0 and
     hasExplicitModelSelection(preferencesMd):
    let chosen = parseSmartRoutingPrefs(preferencesMd)
    if chosen.providerName != "auto":
      # In an unattended task do not silently charge a different provider
      # when the person chose a concrete model.
      routeProvider = chosen.providerName
      routeModel = chosen.modelName
      routeStrict = true
      if result.streamRouting.route == nil:
        turnStreamFactory = StreamFactory()

  ## Backtrail classifies the person's message once: its route sets recall's
  ## policy now and decides the pre-search below. A schedule or a heartbeat
  ## is not asking about the conversation.
  ## The skills this person's agent learned (E7.2): what each is for, so the
  ## model loads the right one with skill_view. Read each turn: one written
  ## during the conversation is in the next turn's prompt.
  ## The shared skills the operator promoted come in too; theirs win on a name.
  ## It goes with the turn's context, not the system prompt (E8.1).
  let docs = availableSkills(fs, paddockDir)
  let skillsBlock = if docs.len > 0: skillsIndex(docs) else: ""

  let route =
    if msg.taskKind == tkUserMsg:
      await classifyMessage(result.backtrail, userPayload.text, log)
    else:
      none(RouteDecision)
  var recallTask = newTaskMsg(msg.id, tkLoadCtx, msg.userId, userPayload.text)
  if route.isSome:
    recallTask.route = $route.get.route
  await memInbox.put(recallTask)
  let ctxReply = await awaitExpectedReply(memOut, msg.id, "MemoryAgent")
  discard rememberCommitments(
    result.blackboard, userPayload.text, "", epochMs())
  let context = assembleTurnContext(
    recalled = (if ctxReply.kind == amkResult: ctxReply.text else: ""),
    recent = userPayload.recentContext,
    commitments = result.blackboard.renderForUser(),
    skills = skillsBlock)

  var attachmentUrls = userPayload.mediaUrls
  if attachmentUrls.len == 0 and userPayload.mediaUrl.len > 0:
    attachmentUrls = @[userPayload.mediaUrl]
  let attachmentPaths =
    if userPayload.mediaPaths.len == attachmentUrls.len:
      userPayload.mediaPaths
    else:
      @[]
  if attachmentUrls.len > MaxAttachmentsPerTurn:
    log.warn("turn with " & $attachmentUrls.len & " attachments; keeping " &
             $MaxAttachmentsPerTurn)
  ## E8.5: past a share of the model's context, the old part of the
  ## conversation becomes a summary by the session's own model. A step, not a
  ## window: the prompt cache keeps working between steps.
  if asyncCompleteFn != nil:
    let window = contextWindowOf(if routeModel.len > 0: routeModel else: providerLabel)
    let idleMs =
      if result.lastTurnEndedMs > 0: epochMs() - result.lastTurnEndedMs else: int64.high
    if shouldCompact(estimateTokens(result.history), window, idleMs):
      let compacted = await compactHistory(asyncCompleteFn, result.history,
                                           compactionThreshold(window) div 4)
      if compacted.isOk:
        log.info($turnSetup.uid & ": compacted " & $result.history.len & " messages to " &
                 $compacted.get.len)
        result.history = compacted.get
      else:
        log.warn($turnSetup.uid & ": " & compacted.error)
  ## E18.1: voz/áudio vira texto antes do turno entrar no histórico
  ## (M-I2: a transcrição fica no transcript e na memória do turno), fora
  ## do laço pelo runner de fala; limite/falha viram nota (M-I4/M7).
  var audioTranscript = ""
  if userPayload.audioPath.len > 0:
    let speech = speechSettings(turnSetup.nativeCtx.env)
    var transcribe: TranscribeFn = nil
    if speech.sttApiKey.len > 0:
      let ctx = turnSetup.nativeCtx
      transcribe = proc(path: string): Future[Result[string, string]] {.async.} =
        let heard = await runSpeech(SpeechJob(kind: sjTranscribe,
            path: ctx.paddockDir / path, settings: speech), ctx)
        if heard.ok: ok(heard.text) else: err(heard.error)
    ## E20.3: a transcrição passa pelo mesmo reconhecimento de resposta
    ## antes do modelo — um "sim" falado decide como texto (A3), e o turno
    ## nem começa. Transcreve-se uma vez; o resultado é reusado abaixo.
    let overLimit = speech.sttMaxMinutes > 0 and
      userPayload.audioDurationSec > int64(speech.sttMaxMinutes) * 60
    var heard: Result[string, string]
    var haveHeard = false
    if transcribe != nil and not overLimit:
      heard = await transcribe(userPayload.audioPath)
      haveHeard = true
      if heard.isOk:
        let reply = try:
          tryHandleApprovalInput(turnSetup.uid, heard.get)
        except Exception as e:  ## effect boundary: callee raises are unannotated
          log.warn("voice approval check failed: " & e.msg)
          none(string)
        if reply.isSome:
          result.history = addUserTurn(result.history, heard.get.strip, "")
          await globalOutbox.put(OutboundMessage(userId: turnSetup.uid,
              channel: msg.channel, text: reply.get, replyTo: msg.replyTo,
              replyKind: rkFinalAnswer, bridgeToken: msg.bridgeToken))
          return
    let cachedTranscribe: TranscribeFn =
      if haveHeard:
        let cached = heard
        proc(path: string): Future[Result[string, string]] {.async.} = cached
      else: transcribe
    ## E19.3: com /transcricao, a transcrição volta direto (sem modelo),
    ## como o encaminhado do E18.2; limite/falha seguem o caminho da nota.
    if prefs.transcript and haveHeard and heard.isOk and heard.get.strip.len > 0:
      audioTranscript = heard.get.strip
      let stripped = stripAttachmentNotes(userPayload.text, userPayload.audioPath)
      userPayload.text =
        if stripped.strip.len > 0: stripped & "\n\n" & audioTranscript
        else: audioTranscript
    else:
      userPayload.text = await withTranscript(userPayload.text, userPayload.audioPath,
          mediaKindFromName(userPayload.audioKind), userPayload.audioDurationSec,
          userPayload.audioMime, speech.sttMaxMinutes, cachedTranscribe)
  if audioTranscript.len > 0:
    result.history = addUserTurn(result.history, audioTranscript, "")
    await globalOutbox.put(OutboundMessage(userId: turnSetup.uid,
        channel: msg.channel, text: audioTranscript, replyTo: msg.replyTo,
        replyKind: rkFinalAnswer, bridgeToken: msg.bridgeToken))
    return
  ## E18.3 (M4): documento vira essencial primeiro, depois o texto — a
  ## extração é local (PDF/texto) e o essencial é pedido ao modelo da agente
  ## num prompt fixo; sem camada de texto ou sem modelo, o turno segue com
  ## a nota de antes.
  var docExtracted = false
  if userPayload.docPath.len > 0:
    let absDocPath = turnSetup.nativeCtx.paddockDir / userPayload.docPath
    let rawDoc = turnSetup.nativeCtx.fs.readCapped(absDocPath, 25 * 1024 * 1024)
      .valueOr("")
    let extracted =
      if rawDoc.len > 0:
        if userPayload.docMime == "application/pdf" or
           userPayload.docPath.endsWith(".pdf"):
          extractPdfText(rawDoc).valueOr("")
        else:
          rawDoc
      else: ""
    docExtracted = extracted.strip.len > 0
    if extracted.strip.len > 0:
      var essential = ""
      if asyncCompleteFn != nil:
        var excerptHistory: ConversationHistory = @[]
        excerptHistory.addUser(extracted[0 ..< min(extracted.len, DocumentExcerptChars)])
        let req = buildPrompt(EssentialSystemPrompt, excerptHistory, "")
        try:
          let resp = await asyncCompleteFn(req)
          if resp.isOk: essential = resp.get.text.strip
        except Exception as e:  ## effect boundary: callee raises are unannotated
          log.warn("document essential failed: " & e.msg)
      userPayload.text = withDocumentEssential(userPayload.text,
                                               userPayload.docPath,
                                               extracted, essential)
  ## E18.4: leitor multimodal — imagem inline, página escaneada e quadros de
  ## vídeo ganham descrição do modelo leitor configurado (`[media] reader`),
  ## que entra no texto do turno (e na memória); o custo soma ao do turno.
  var readerInputTokens = 0
  var readerOutputTokens = 0
  var readerCacheReadTokens = 0
  var readerCacheWriteTokens = 0
  if turnSetup.nativeCtx.readerComplete != nil:
    let reader = turnSetup.nativeCtx.readerComplete
    var descriptions: seq[(string, string)] = @[]
    for i, url in attachmentUrls:
      if url.startsWith("data:image/"):
        let label = if i < attachmentPaths.len and attachmentPaths[i].len > 0:
                      attachmentPaths[i]
                    else: "imagem"
        let resp = await describeImageWithReader(reader, label, url)
        if resp.isOk and resp.get.text.strip.len > 0:
          descriptions.add (label, resp.get.text.strip)
          readerInputTokens += resp.get.inputTokens
          readerOutputTokens += resp.get.outputTokens
          readerCacheReadTokens += resp.get.cacheReadTokens
          readerCacheWriteTokens += resp.get.cacheWriteTokens
    let io = offLoopIo()
    if io.processRun != nil and userPayload.docPath.len > 0 and not docExtracted:
      let pdftoppm = findExe("pdftoppm")
      if pdftoppm.len > 0:
        let prefix = turnSetup.nativeCtx.paddockDir / AttachmentDirName / "scanpage"
        let absDoc = turnSetup.nativeCtx.paddockDir / userPayload.docPath
        let ran = await io.processRun(argvSpec(
          @[pdftoppm, "-png", "-r", "110", "-f", "1", "-l", "3", absDoc, prefix],
          timeoutMs = 60_000))
        if ran.isOk and ran.get.exitCode == 0:
          for page in 1 .. 3:
            let pngOut = prefix & "-" & $page & ".png"
            let bytes = turnSetup.nativeCtx.fs.readCapped(pngOut, 8 * 1024 * 1024)
              .valueOr("")
            if bytes.len == 0: continue
            let du = imageDataUrl("image/png", bytes.toOpenArrayByte(0, bytes.high))
            if du.isErr: continue
            let label = userPayload.docPath & " p." & $page
            let resp = await describeImageWithReader(reader, label, du.get)
            if resp.isOk and resp.get.text.strip.len > 0:
              descriptions.add (label, resp.get.text.strip)
              readerInputTokens += resp.get.inputTokens
              readerOutputTokens += resp.get.outputTokens
              readerCacheReadTokens += resp.get.cacheReadTokens
              readerCacheWriteTokens += resp.get.cacheWriteTokens
    if io.processRun != nil and userPayload.videoPath.len > 0:
      let ffmpeg = findExe("ffmpeg")
      if ffmpeg.len > 0:
        let absVideo = turnSetup.nativeCtx.paddockDir / userPayload.videoPath
        let dur = userPayload.videoDurationSec
        let times = if dur > 0: @[dur div 10, dur div 2, dur * 9 div 10]
                    else: @[1'i64, 5, 15]
        var frame = 0
        for t in times:
          inc frame
          let outPng = turnSetup.nativeCtx.paddockDir / AttachmentDirName /
                       "videoframe" & $frame & ".png"
          let ran = await io.processRun(argvSpec(
            @[ffmpeg, "-y", "-v", "error", "-ss", $t, "-i", absVideo,
              "-frames:v", "1", "-vf", "scale=720:-1", outPng],
            timeoutMs = 60_000))
          if not (ran.isOk and ran.get.exitCode == 0): continue
          let bytes = turnSetup.nativeCtx.fs.readCapped(outPng, 8 * 1024 * 1024)
            .valueOr("")
          if bytes.len == 0: continue
          let du = imageDataUrl("image/png", bytes.toOpenArrayByte(0, bytes.high))
          if du.isErr: continue
          let label = userPayload.videoPath & " quadro " & $frame
          let resp = await describeImageWithReader(reader, label, du.get)
          if resp.isOk and resp.get.text.strip.len > 0:
            descriptions.add (label, resp.get.text.strip)
            readerInputTokens += resp.get.inputTokens
            readerOutputTokens += resp.get.outputTokens
            readerCacheReadTokens += resp.get.cacheReadTokens
            readerCacheWriteTokens += resp.get.cacheWriteTokens
    if descriptions.len > 0:
      userPayload.text = withReaderDescriptions(userPayload.text, descriptions)
  var history =
    if attachmentUrls.len > 0:
      addUserTurnWithImages(result.history, userPayload.text, attachmentUrls,
                            attachmentPaths)
    else:
      addUserTurn(result.history, userPayload.text, "")
  ## E8.1, append-only: the turn's context stays with the person's message in
  ## the history, never edited (the prompt cache reads the whole history).
  ## The prompt sends it only while that message is the current turn
  ## (domain/message TurnContextLifetimeTurns): a later turn never inherits
  ## an earlier recall.
  if context.len > 0 and history.len > 0:
    history[^1].turnContext = context
  ## A message about the past starts with the search already made
  ## (app/presearch). Only the person's own messages: a schedule or a
  ## heartbeat is not asking about the conversation.
  if msg.taskKind == tkUserMsg:
    history = await preSearch(route, turnSetup.nativeCtx, state,
                              history, turnSetup.userText,
                              preSearchCallId(msg.id), log)

  result =
    result |>->
    withTurnPrep(prompt_building.NormalTurnPrep(
      history: history,
      context: context,
      systemBase: systemBase,
      agentName: agentName,
      agentTraits: agentTraits,
      identityLoaded: identityLoaded,
      obPhase: obPhase,
      showReasoning: showReasoning,
    ))

  log.info($turnSetup.uid & " (" & $msg.channel & ") -> [" & providerLabel & "] |" &
           $turnSetup.userText.len & "|")
  let suppressHeartbeatProgress = msg.taskKind in {tkHeartbeat, tkSchedule}
  let suppressQuietHeartbeatFinal = msg.taskKind in {tkHeartbeat, tkSchedule}
  let suppressProgress = suppressHeartbeatProgress or
    suppressToolProgressFromEnv(turnSetup.nativeCtx.env)
  let turnStartedMs = epochMs()
  let loopResult = await runToolLoop(
    globalOutbox, toolInbox, toolOut, memory, completeFn, errorExplainFn, turnStreamFactory, turnSetup.nativeCtx,
    state, history, turnSetup.uid, msg.channel, msg.replyTo, msg.id, turnSetup.streamId,
    systemBase, "", tools, providerLabel,
    suppressProgress, result.debugMode, result.showReasoning, log,
    asyncCompleteFn, bridgeToken = msg.bridgeToken,
    providerOverride = routeProvider, modelOverride = routeModel,
    providerStrict = routeStrict,
    streamRoute = result.streamRouting.route,
    providerRuntime = result.streamRouting.runtime)
  let turnEndedMs = epochMs()
  result.lastTurnEndedMs = turnEndedMs
  recordTurn(channelLabel(msg.channel), turnKindLabel(msg.taskKind),
             float(turnEndedMs - turnStartedMs), ok = not loopResult.providerFailed)
  ## The turn's own account, when traces are on (app/turn_traces): what
  ## happened, never what was said.
  let exportOtlp = otlpEnabled(result.env)
  if tracesEnabled(result.env) or exportOtlp:
    let added =
      if loopResult.history.len > history.len: loopResult.history[history.len .. ^1]
      else: @[]
    let trace = TurnTrace(
      startedMs: turnStartedMs, durationMs: turnEndedMs - turnStartedMs,
      userId: $turnSetup.uid, channel: channelLabel(msg.channel),
      kind: turnKindLabel(msg.taskKind), sessionId: result.sessionId,
      provider: providerLabel, agentProvider: routeProvider,
      streamed: loopResult.wasStreamed, tools: toolCallsOfTurn(added),
      inputTokens: loopResult.usage.inputTokens + readerInputTokens,
      outputTokens: loopResult.usage.outputTokens + readerOutputTokens,
      cacheReadTokens: loopResult.usage.cacheReadTokens + readerCacheReadTokens,
      cacheWriteTokens: loopResult.usage.cacheWriteTokens + readerCacheWriteTokens,
      outcome:
        if loopResult.providerFailed: "provider_error"
        elif sessionStopRequested(turnSetup.nativeCtx): "stopped"
        else: "ok")
    ## paddockDir is this user's paddock; its parent is the paddocks dir.
    if tracesEnabled(result.env):
      appendTurnTrace(fs, tracesDir(parentDir(paddockDir)), trace, turnEndedMs,
                      traceRetentionDays(result.env)).isOkOr:
        log.warn("turn trace: " & error)
    ## Sent in the background: a slow collector never delays the answer.
    if exportOtlp:
      asyncSpawn exportTraceAndLog(result.env, trace, log)
  ## The background review (E7.4): after enough of this person's turns or
  ## tool calls, a copy of the agent keeps what deserves a skill; spawned, so
  ## the answer never waits for it, and it sees a copy of the history.
  if msg.taskKind == tkUserMsg and asyncCompleteFn != nil:
    let reviewSettings = effectiveReviewSettings(reviewSettings(result.env), preferencesMd)
    if reviewSettings.enabled:
      let turnAdded =
        if loopResult.history.len > history.len: loopResult.history[history.len .. ^1]
        else: @[]
      if reviewDueAfterTurn($turnSetup.uid, toolCallsOfTurn(turnAdded).len, reviewSettings):
        asyncSpawn reviewAndLog(asyncCompleteFn, fs, paddockDir, loopResult.history,
                                reviewSettings, result.env, $turnSetup.uid, log)
  result =
    result |>->
    withLoopResult(loopResult)

  ## The inline photo belonged to this turn only. Demote it before
  ## `finalizeNormalTurn` and `saveNumberedSession` so the next request — and
  ## the transcript — carry the text marker instead of the base64 payload.
  result.history = demoteInlineImages(result.history)

  stopTypingLoop(turnSetup.typingLoop)
  ## E19.2: com `/voz`, a resposta final vai como nota de voz (canal com
  ## cfSendVoice e TTS configurado); o resto segue em texto, com aviso uma
  ## vez por sessão quando a voz não sai.
  var voiceReply: VoiceReplyFn = nil
  if prefs.voice:
    let speech = speechSettings(turnSetup.nativeCtx.env)
    if speech.ttsApiKey.len > 0:
      let ctx = turnSetup.nativeCtx
      voiceReply = proc(text: string): Future[Result[OutboundMessage, string]] {.async.} =
        let prepared = await runSpeech(SpeechJob(kind: sjVoiceReply, text: text,
            paddockDir: ctx.paddockDir, channel: msg.channel,
            uid: ctx.uid, replyTo: msg.replyTo, settings: speech), ctx)
        if prepared.ok: ok(prepared.outbound)
        else: err(prepared.error)
  await finalizeNormalTurn(
    globalOutbox, turnSetup.uid, msg.channel, msg.replyTo, turnSetup.streamId, streamFactory,
    suppressProgress, suppressQuietHeartbeatFinal, result.showReasoning, loopResult,
    bridgeToken = msg.bridgeToken, voiceReply = voiceReply, warned = state.voiceWarned)

  # Capture the turn into long-term memory. The policy (what counts as
  # substantive, how each side is clipped) lives in domain/memory/capture_pure.
  ## Media sent through a tool is not assistant text, but it is part of the
  ## answer: add a text note so a media-only turn is still remembered.
  let turnAdded =
    if loopResult.history.len > history.len: loopResult.history[history.len .. ^1]
    else: @[]
  var toolTexts: seq[string]
  for added in turnAdded:
    if added.role == roleTool:
      toolTexts.add added.text
  let capturedResponse = responseForCapture(loopResult.finalText, toolTexts)
  ## A failed turn is decided first: whatever text it carries is not an
  ## answer, so it is kept as an unanswered message, never as a normal turn.
  let turnSource =
    if msg.taskKind in {tkHeartbeat, tkSchedule}: tsScheduled else: tsPerson
  if loopResult.providerFailed:
    if shouldCaptureUnanswered(turnSetup.userText, replyFailed = true,
                               source = turnSource):
      onboarding_runtime.safeAppendMemory(
        memory, turnSetup.uid,
        formatUnansweredMemoryEntry(turnSetup.userText, result.sessionId),
        turnOrigin(result.sessionId)).isOkOr:
          log.warn("auto memory capture: " & error)
  elif not shouldSkipAutoMemoryCapture(turnSetup.userText, capturedResponse,
                                       source = turnSource):
    onboarding_runtime.safeAppendMemory(
      memory, turnSetup.uid,
      formatAutoMemoryEntry(turnSetup.userText, capturedResponse, result.sessionId),
      turnOrigin(result.sessionId)).isOkOr:
        log.warn("auto memory capture: " & error)

  if loopResult.finalText.len > 0:
    discard rememberCommitments(
      result.blackboard, "", loopResult.finalText, epochMs())

  # Post-turn self-improvement review. It is curation, not capture: the turn
  # itself is already in MEMORY.md above. Skip heartbeat and control turns, a
  # turn with no final answer, and a turn the user interrupted — there is
  # nothing to learn from an answer that was cut off.
  if reviewRt != nil and msg.taskKind == tkUserMsg and
     loopResult.finalText.len > 0 and
     not isUserStoppedSince($turnSetup.uid, turnSetup.nativeCtx.userInterrupt):
    discard reviewRt.afterTurn(turnSetup.uid, result.sessionId, result.history,
                               loopResult.toolCallCount)

# ── Actor message handling ────────────────────────────────────────────────────

type ActorMessageResult = object
  stateRuntime: OrchestratorState
  shouldStop:   bool

proc saveNumberedSession(memory: MemoryRuntimePort; uid: UserId;
                         sessionId: string; state: SessionState;
                         history: var ConversationHistory) {.gcsafe, raises: [].} =
  ## Numbers the messages that have no number yet and saves the transcript.
  ## The numbers stay in `history`, so later saves recognise what is stored.
  numberMessages(history, state.messageSeq)
  onboarding_runtime.safeSaveSession(memory, uid, sessionId, history)

proc handleActorCancel(memory:          MemoryRuntimePort;
                       memInbox:         AsyncQueue[AgentMessage];
                       toolInbox:        AsyncQueue[AgentMessage];
                       sessionId:        string;
                       state:            SessionState;
                       stateRuntime:     OrchestratorState): Future[void] {.async.} =
  ## Save history on cancel so mid-turn rebuilds don't lose context.
  var history = stateRuntime.history
  saveNumberedSession(memory, stateRuntime.lastUserId, sessionId, state, history)
  await memInbox.put(newCancelMsg())
  await toolInbox.put(newCancelMsg())

proc handleActorTask(globalOutbox: AsyncQueue[OutboundMessage];
                     session: ptr SessionEntry;
                     memInbox: AsyncQueue[AgentMessage];
                     toolInbox: AsyncQueue[AgentMessage];
                     memOut: AsyncQueue[AgentMessage];
                     toolOut: AsyncQueue[AgentMessage];
                     memory: MemoryRuntimePort;
                     completeFn: CompleteFn;
                     errorExplainFn: CompleteFn;
                     http: HttpRuntimePort;
                     fs: FsRuntimePort;
                     streamFactory: StreamFactory;
                     tools: seq[ToolDescription];
                     webAllowlist: seq[string];
                     toolWebPolicy: seq[cfgTypes.ToolWebPolicy];
                     paddockDir: string;
                     typingFn: TypingFn;
                     log: Logger;
                     providerLabel: string;
                     sandboxMode: SandboxMode;
                     sandboxRuntimeCmd: string;
                     sandboxImage: string;
                     sessionId: string;
                     toolsSuffix: string;
                     state: SessionState;
                     msg: AgentMessage;
                     stateRuntime: OrchestratorState;
                     asyncCompleteFn: AsyncCompleteFn = nil;
                     readerCompleteFn: AsyncCompleteFn = nil;
                     reviewRt: ReviewRuntime = nil): Future[OrchestratorState] {.async.} =
  result = stateRuntime
  let uid = UserId(msg.userId)
  result =
    result |>->
    withLastUser(uid)

  if msg.taskKind in {tkCompact, tkReset, tkNew, tkRestart}:
    let fingerprint = historyFingerprint(result.history)
    if fingerprint != result.lastConsolidatedFingerprint:
      let consolidation = await consolidateSessionAsync(
        memory, completeFn, asyncCompleteFn, uid, sessionId, result.history, log,
        enabled = consolidationEnabled(result.env))
      if consolidation.completed:
        result.lastConsolidatedFingerprint = fingerprint

  ## /compact (E8.5): the same step as the automatic one, on demand.
  if msg.taskKind == tkCompact:
    let window = contextWindowOf(providerLabel)
    let compacted = await compactHistory(asyncCompleteFn, result.history,
                                         compactionThreshold(window) div 4)
    let reply =
      if compacted.isOk:
        let before = result.history.len
        result.history = compacted.get
        "Conversa compactada: " & $(before - compacted.get.len + 1) &
          " mensagens antigas viraram um resumo."
      else:
        "Nada compactado (" & compacted.error & ")."
    await onboarding_runtime.sendReplyText(globalOutbox, uid, msg.channel, msg.replyTo, reply)
    saveNumberedSession(memory, uid, sessionId, state, result.history)
    return

  ## /reset and /new save the transcript inside the control task.
  numberMessages(result.history, state.messageSeq)
  let controlResult = await handleControlTask(
    globalOutbox, memory, completeFn, uid, msg.channel, msg.replyTo, msg,
    result.history, result.onboarding, result.identity,
    result.debugMode, result.showReasoning, log, sessionId)
  result =
    result |>->
    withControlResult(controlResult)
  if controlResult.handled and
     (msg.taskKind in {tkNew, tkRestart} or
      (msg.taskKind == tkReset and controlResult.resetApplied)):
    result.blackboard.clear()
    result.lastConsolidatedFingerprint = ""
    result.affinityReset = true
  if controlResult.handled and msg.taskKind == tkReset:
    result =
      result |>->
      withoutCompletedBootstrapTarget(msg.channel, msg.replyTo)
  if controlResult.handled and msg.taskKind == tkUserMsg:
    saveNumberedSession(memory, uid, sessionId, state, result.history)
  if controlResult.handled or
      msg.taskKind notin {tkUserMsg, tkHeartbeat, tkSchedule, tkSubagentResult}:
    return
  ## Background tasks (heartbeat, scheduled, subagent result) only run for a
  ## user that finished onboarding: there is nobody to answer an onboarding
  ## question in that path.
  if msg.taskKind in {tkHeartbeat, tkSchedule, tkSubagentResult} and
      not onboarding_runtime.safeHasCompletedBootstrap(memory, uid):
    ## A background subagent completion is not an onboarding question: with no
    ## turn to run it in, surface it to the user instead of dropping it.
    if msg.taskKind == tkSubagentResult:
      await onboarding_runtime.sendReplyText(
        globalOutbox, uid, msg.channel, msg.replyTo, msg.payload)
    return

  ## The journal record is removed when the turn returns, answered, failed
  ## or stopped. A crash (or an exception) leaves it for the next start.
  result.turnId = beginJournalledTurn(result.journal, msg, log)
  let turnId = result.turnId
  result = await handleUserTurn(
    globalOutbox, memInbox, toolInbox, memOut, toolOut, session, memory,
    completeFn, errorExplainFn, http, fs, streamFactory, tools, webAllowlist, toolWebPolicy, paddockDir, typingFn, log,
    providerLabel, sandboxMode, sandboxRuntimeCmd, sandboxImage, toolsSuffix,
    state, msg, result, asyncCompleteFn, readerCompleteFn = readerCompleteFn,
    reviewRt = reviewRt)
  if turnId.len > 0:
    result.journal.finish(turnId).isOkOr:
      log.warn("turn journal: " & error)
  result.turnId = ""
  if result.onboarding.phase == opDone:
    result =
      result |>->
      withCompletedBootstrapTarget(msg.channel, msg.replyTo)
  saveNumberedSession(memory, uid, sessionId, state, result.history)

proc handleActorMessage(inbox: AsyncQueue[AgentMessage];
                        session: ptr SessionEntry;
                        globalOutbox: AsyncQueue[OutboundMessage];
                        memInbox: AsyncQueue[AgentMessage];
                        toolInbox: AsyncQueue[AgentMessage];
                        memOut: AsyncQueue[AgentMessage];
                        toolOut: AsyncQueue[AgentMessage];
                        memory: MemoryRuntimePort;
                        completeFn: CompleteFn;
                        errorExplainFn: CompleteFn;
                        http: HttpRuntimePort;
                        fs: FsRuntimePort;
                        streamFactory: StreamFactory;
                        tools: seq[ToolDescription];
                        webAllowlist: seq[string];
                        toolWebPolicy: seq[cfgTypes.ToolWebPolicy];
                        paddockDir: string;
                        typingFn: TypingFn;
                        log: Logger;
                        providerLabel: string;
                        sandboxMode: SandboxMode;
                        sandboxRuntimeCmd: string;
                        sandboxImage: string;
                        sessionId: string;
                        toolsSuffix: string;
                        state: SessionState;
                        msg: AgentMessage;
                        stateRuntime: OrchestratorState;
                        asyncCompleteFn: AsyncCompleteFn = nil;
                        readerCompleteFn: AsyncCompleteFn = nil;
                        reviewRt: ReviewRuntime = nil): Future[ActorMessageResult] {.async.} =
  result.stateRuntime = stateRuntime
  case msg.kind
  of amkCancel:
    if stateRuntime.subagents != nil:
      await stateRuntime.subagents.cancelAll()
    await handleActorCancel(memory, memInbox, toolInbox, sessionId, state, stateRuntime)
    result.shouldStop = true

  of amkTask:
    result.stateRuntime = await handleActorTask(
      globalOutbox, session, memInbox, toolInbox, memOut, toolOut, memory,
      completeFn, errorExplainFn, http, fs, streamFactory, tools, webAllowlist, toolWebPolicy, paddockDir, typingFn, log,
      providerLabel, sandboxMode, sandboxRuntimeCmd, sandboxImage, sessionId,
      toolsSuffix, state, msg, stateRuntime, asyncCompleteFn,
      readerCompleteFn = readerCompleteFn, reviewRt = reviewRt)

  else:
    discard

# ── Debounce collector ─────────────────────────────────────────────────────────

proc collectWithDebounce(inbox: AsyncQueue[AgentMessage]; first: AgentMessage;
                         cfg: DebounceConfig): Future[AgentMessage] {.async.} =
  ## Accumulates fragments that arrive inside the adaptive window. More
  ## parts or a short last part extend the window up to `maxWindowMs`.
  ## `amkCancel` always wins.
  if first.kind != amkTask or first.taskKind != tkUserMsg:
    return first   ## cancel / control task / stray — pass through untouched

  var latest = first
  var state = initDebounce(first.payload, nowMonoMs())

  while state.parts.len < MaxUserTurns:
    ## Recompute the remaining wait after every part: the adaptive window can
    ## grow mid-burst, so a fixed timeout would close too early.
    let lastTextLen = decodeUserPayload(state.parts[^1]).text.len
    let win = windowMs(state.parts.len, lastTextLen, cfg)
    let elapsed = nowMonoMs() - state.lastMs
    let waitMs = max(1'i64, win - elapsed)
    let nextFut = inbox.get()
    if not (await withTimeout(nextFut, milliseconds(waitMs.int))):
      break   ## adaptive window closed
    let next = nextFut.read()
    case next.kind
    of amkCancel: return next
    of amkTask:
      if next.taskKind != tkUserMsg:
        ## A control task must stay its own turn. Put it back at the front and
        ## close the burst; the actor loop picks it up on the next iteration.
        discard tryAddFirstNoWait(inbox, next)
        break
      if next.bridgeToken != first.bridgeToken:
        ## Different turns (an API request and a channel message, or two
        ## generations) must never be merged: the merged turn would carry one
        ## token and the other turn's text.
        discard tryAddFirstNoWait(inbox, next)
        break
      state = appendFragment(next.payload, nowMonoMs(), state)
      latest = next
    else: discard

  ## A cancel already sitting in the queue must win over the burst: starting
  ## the user turn would run a request the user aborted. Drain, look for it,
  ## and put everything else back in the original order.
  var pending: seq[AgentMessage] = @[]
  var cancelMsg: AgentMessage
  var sawCancel = false
  while true:
    let item =
      try:
        inbox.popFirstNoWait()
      except AsyncQueueEmptyError:
        break
    if item.kind == amkCancel and not sawCancel:
      sawCancel = true
      cancelMsg = item
    else:
      pending.add(item)
  for item in pending:
    discard tryAddLastNoWait(inbox, item)
  if sawCancel:
    result = cancelMsg
  else:
    result = latest
    result.payload = mergeUserPayloads(state.parts)

proc collectWithDebounce*(inbox: AsyncQueue[AgentMessage];
                          cfg: DebounceConfig = defaultDebounceConfig()):
                          Future[AgentMessage] {.async.} =
  let first = await inbox.get()
  return await collectWithDebounce(inbox, first, cfg)

# ── Main orchestrator ──────────────────────────────────────────────────────────

proc runOrchestrator*(inbox:          AsyncQueue[AgentMessage];
                      session:        ptr SessionEntry;
                      globalOutbox:   AsyncQueue[OutboundMessage];
                      memory:         MemoryRuntimePort;
                      completeFn:     CompleteFn;
                      http:           HttpRuntimePort;
                      streamFactory:       StreamFactory;
                      clients:        seq[ToolRuntimePort];
                      tools:          seq[ToolDescription];
                      paddockDir:     string;
                      state:          SessionState;
                      typingFn:       TypingFn    = nil;
                      searchFn:       SearchFn    = nil;
                      log:            Logger      = newLogger("orch");
                      providerLabel:  string      = "?";
                      skillPrompt:    string      = "";
                      sandboxMode:    SandboxMode = smNone;
                      sandboxRuntimeCmd: string   = "docker";
                      sandboxImage:   string      = "alpine";
                      webAllowlist:   seq[string] = @[];
                      toolWebPolicy:  seq[cfgTypes.ToolWebPolicy] = @[];
                      errorExplainFn: CompleteFn = nil;
                      asyncCompleteFn: AsyncCompleteFn = nil;
                      readerCompleteFn: AsyncCompleteFn = nil;
                      subagentWorkspace: SubagentWorkspacePort = SubagentWorkspacePort();
                      fs:             FsRuntimePort = unavailableFs();
                      reviewRuntime:  ReviewRuntime = nil;
                      env:            Environment = Environment();
                      reminders:      ReminderPort = ReminderPort();
                      schedules:      SchedulePort = SchedulePort();
                      backtrail:     BacktrailPort = BacktrailPort();
                      streamRouting: StreamRouting = StreamRouting();
                      process:        ProcessRuntimePort = unavailableProcess();
                      attachments:    AttachmentStorePort = unavailableAttachments();
                      journal:        TurnJournalPort = TurnJournalPort();
                      botPersonas:    BotPersonas = BotPersonas();
                      activity:       SessionActivity = nil;
                      initialHistory: ConversationHistory = @[];
                      initialSessionId = "";
                      onNewConversation: proc() {.gcsafe, raises: [].} = nil): Future[void] {.async.} =
  ## Persistent actor. Loops: debounce → memory → LLM → reply → repeat.
  ## `env` is the snapshot tool and turn settings are read from.
  if daemonShuttingDown():
    return
  let memInbox  = newAsyncQueue[AgentMessage]()
  let toolInbox = newAsyncQueue[AgentMessage]()
  let memOut    = newAsyncQueue[AgentMessage]()
  let toolOut   = newAsyncQueue[AgentMessage]()

  ## Limiar de abstenção do recall (RFC 0003, E3). Zero desliga: o default
  ## não muda comportamento nenhum, e o valor sai da faixa de scores do log.
  let recallMinScore =
    block:
      var v = 0.0'f32
      try: v = parseFloat(env.get("DONKEY_RECALL_MIN_SCORE"))
      except ValueError: v = 0.0'f32
      v
  ## Tamanho do bloco de memória recuperada, em bytes. Fora de uma faixa
  ## sensata (ou ilegível), vale o padrão.
  let recallBudget =
    block:
      var v = RecallBudgetBytes
      try:
        let parsed = parseInt(env.get("DONKEY_RECALL_BUDGET_BYTES"))
        if parsed >= 512 and parsed <= 256 * 1024: v = parsed
      except ValueError: discard
      v
  let memAgentFut = runMemoryAgent(memInbox, memOut, memory, searchFn,
                                   minScore = recallMinScore,
                                   recallBudget = recallBudget)
  let toolAgentFut = runToolAgent(toolInbox, toolOut, clients)
  sandboxLogLevel(fs, sandboxMode, sandboxImage, sandboxRuntimeCmd, log)
  let sandboxGate = SandboxGate()
  if paddockDir.len > 0:
    let probe = probeSandboxPaddock(
      process, fs, sandboxMode, paddockDir, sandboxImage, sandboxRuntimeCmd,
      false, true, $epochMs())
    case probe.kind
    of spOk:
      log.info("bash sandbox workspace: writable")
    of spFailed:
      log.warn("bash sandbox workspace: write probe failed: " & probe.detail)
      if sandboxMode == smOci:
        sandboxGate.unverified = true
    of spMountMismatch:
      sandboxGate.fault = probe.detail
      log.error(probe.detail)

  var stateRuntime = newOrchestratorState()
  stateRuntime.sandboxGate = sandboxGate
  if initialHistory.len > 0:
    ## A rebuilt or restored runtime resumes from the transcript instead of
    ## starting blank. The numbers are kept, and the session counter starts
    ## after the stored ones so new messages are never mistaken for old ones.
    stateRuntime.history = initialHistory
    for message in initialHistory:
      state.messageSeq = max(state.messageSeq, message.seq)
  stateRuntime.env = env
  stateRuntime.reminders = reminders
  stateRuntime.schedules = schedules
  stateRuntime.backtrail = backtrail
  stateRuntime.streamRouting = streamRouting
  stateRuntime.process = process
  stateRuntime.attachments = attachments
  stateRuntime.journal = journal
  stateRuntime.botPersonas = botPersonas
  stateRuntime.subagents = newSubagentManager(subagentWorkspace)
  stateRuntime.subagents.onBackgroundComplete = proc(res: SubagentResult;
                                                      parent: NativeCtx): bool
      {.gcsafe, raises: [].} =
    enqueueSubagentCompletion(parent, res)
  stateRuntime.stopGeneration = currentSessionStopGeneration()
  ## A runtime rebuilt from a transcript continues that session: the same
  ## transcript (only new messages are appended, the stored ones keep their
  ## times) and the same origin for the memories of its turns.
  let sessionId =
    if initialHistory.len > 0 and initialSessionId.len > 0: initialSessionId
    else: $nowMs()
  stateRuntime.sessionId = sessionId
  registerActor()
  pushAgentEvent(AgentEvent(kind: aekSessionStart, summary: "session " & sessionId))
  let toolsSuffix =
    (tools |> orchToolsSuffix) &
    (if skillPrompt.len > 0: "\n\n" & skillPrompt else: "")

  # One review runtime per actor: the cadence counters must survive turns.
  # The paddock is {home}/paddocks/{user}, so its grandparent is the home that
  # holds the installed skills.
  let review =
    if reviewRuntime != nil:
      reviewRuntime
    else:
      newReviewRuntime(
        reviewConfigFromEnv(stateRuntime.env), asyncCompleteFn, memory,
        homeDir = (if paddockDir.len > 0: parentDir(parentDir(paddockDir)) else: ""),
        log = log.child("review"))

  try:
    while true:
      var msg = await inbox.get()
      if activity != nil:
        inc activity.activeTurns
      try:
        msg = await collectWithDebounce(inbox, msg, debounceConfigFromEnv(stateRuntime.env))
        let actorResult = await handleActorMessage(
          inbox, session, globalOutbox, memInbox, toolInbox, memOut, toolOut, memory,
          completeFn, errorExplainFn, http, fs, streamFactory, tools, webAllowlist, toolWebPolicy, paddockDir, typingFn, log,
          providerLabel, sandboxMode, sandboxRuntimeCmd, sandboxImage, sessionId,
          toolsSuffix, state, msg, stateRuntime, asyncCompleteFn,
          readerCompleteFn = readerCompleteFn, reviewRt = review)
        stateRuntime = actorResult.stateRuntime
        if stateRuntime.affinityReset:
          stateRuntime.affinityReset = false
          if onNewConversation != nil: onNewConversation()
        if actorResult.shouldStop:
          break
      finally:
        if activity != nil:
          dec activity.activeTurns
  finally:
    if stateRuntime.subagents != nil:
      await stateRuntime.subagents.cancelAll()
    ## The stop path may interrupt a turn before handleActorCancel runs, so the
    ## helper actors always receive their stop signal here.
    memInbox.addLastNoWait(newCancelMsg())
    toolInbox.addLastNoWait(newCancelMsg())
    await memAgentFut
    await toolAgentFut
    unregisterActor()
