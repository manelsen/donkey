## donkey — AI agent system entry point.

import std/[json, options, os, parseopt, strutils, sysrand, tables, terminal, times]
import donkey/core/backend_flags
when defined(posix):
  import std/posix
import chronos
import chronos/asyncsync
import chronos/timer as ctimer
import donkey/config/loader
import donkey/config/types
import donkey/config/dotenv
import donkey/config/tools_registry
import donkey/config/skills_registry
import donkey/adapters/tool/runtime_builder
import donkey/core/log
import donkey/infra/thread_handle
import donkey/infra/allocator
import donkey/app/route_health
import donkey/app/command_dispatch
import donkey/adapters/state/installation_id
import donkey/adapters/state/route_health_file
import donkey/app/daemon_endpoints
import donkey/adapters/filesystem/subagent_workspace
import donkey/app/turn_reaction
import donkey/app/cli_help
import donkey/core/pipeops
import donkey/adapters/http/circuit_breakers
import donkey/core/agent_events
import donkey/core/app_meta
import donkey/core/command_registry
import donkey/core/providers/smart_routing
import donkey/adapters/memory/md_file
import donkey/adapters/memory/reminder_store
import donkey/adapters/memory/dm_allowlist
import donkey/adapters/process/process_adapter
when HasGraphBackend:
  import donkey/adapters/memory/multigraph_runtime
import donkey/adapters/provider/openrouter
import donkey/adapters/provider/runtime_builder
import donkey/adapters/provider/model_catalog
import donkey/adapters/http/std_http
import donkey/adapters/channel/telegram
import donkey/adapters/channel/outbound_builder
import donkey/domain/channels/qq_pure
import donkey/app/inbound_gate
import donkey/core/security/dm_policy
import donkey/app/inbound_media
import donkey/adapters/filesystem/attachment_store
import donkey/adapters/filesystem/fs_adapter
import donkey/adapters/channel/common_runtime
import donkey/adapters/channel/telegram_runtime
import donkey/adapters/channel/telegram_bots
import donkey/adapters/channel/discord_bots
import donkey/adapters/channel/whatsapp_bots
import donkey/adapters/channel/teams_bots
import donkey/adapters/channel/discord
import donkey/adapters/channel/discord_runtime
import donkey/adapters/channel/wecom
import donkey/adapters/channel/wecom_runtime
import donkey/adapters/channel/wechat
import donkey/adapters/channel/wechat_runtime
import donkey/adapters/channel/qq_channel
import donkey/adapters/channel/qq_runtime
import donkey/adapters/channel/feishu
import donkey/adapters/channel/feishu_runtime
import donkey/adapters/channel/whatsapp
import donkey/adapters/channel/whatsapp_runtime
import donkey/adapters/channel/matrix
import donkey/adapters/channel/email
import donkey/adapters/channel/signal
import donkey/adapters/channel/slack
import donkey/adapters/channel/slack_runtime
import donkey/adapters/channel/slack_socket
import donkey/adapters/channel/dingtalk
import donkey/adapters/channel/line
import donkey/adapters/channel/line_runtime
import donkey/adapters/channel/teams
import donkey/adapters/channel/teams_runtime
import donkey/adapters/channel/mattermost
import donkey/adapters/channel/mattermost_runtime
import donkey/adapters/channel/mattermost_socket
import donkey/adapters/channel/sms
import donkey/adapters/channel/sms_runtime
import donkey/domain/channels/channel_wire
import donkey/domain/a2a/a2a_pure
import donkey/adapters/channel/irc
import donkey/adapters/channel/irc_runtime
import donkey/adapters/channel/ntfy
import donkey/adapters/channel/ntfy_runtime
import donkey/adapters/channel/simplex
import donkey/adapters/channel/simplex_runtime
import donkey/adapters/channel/bluebubbles
import donkey/adapters/channel/bluebubbles_runtime
import donkey/adapters/channel/google_chat
import donkey/adapters/channel/google_chat_runtime
import donkey/adapters/channel/cli_repl
import donkey/adapters/webhook/webhook_receiver
import donkey/domain/channels/line_policy
import donkey/adapters/tool/mcp_client
import donkey/app/mcp_sampling
import donkey/app/provider_executor
import donkey/adapters/state/standing_approvals
import donkey/domain/tools/mcp_sampling_pure
import donkey/adapters/tool/mcp_http_client
import donkey/adapters/tool/mcp_oauth
import donkey/adapters/tools/browser_executor
import donkey/adapters/tools/checked_proxy
import donkey/adapters/tools/dispatch_server
import donkey/adapters/tools/dispatch_client
import donkey/domain/tools/browser_pure
import donkey/adapters/state/runtime_store
import donkey/adapters/state/schedule_store
import donkey/ports/schedules
import donkey/ports/backtrail
import donkey/adapters/decision/perplexity_backtrail
import donkey/app/blocking_executor
import donkey/app/offloop_io
import donkey/app/dead_letters
import donkey/app/tools/web_tools
import donkey/app/tools/audio_tools
import donkey/web_tool_jobs
import donkey/core/cli_args
import donkey/adapters/tools/offloop_jobs
import donkey/domain/memory/query_policy_pure
import donkey/adapters/embedding/openrouter_embed
import donkey/adapters/state/pairing_store
import donkey/adapters/state/approval_store
import donkey/adapters/secrets/vault
import donkey/app/approval_runtime
import donkey/app/dispatch_runtime
import donkey/app/computer_runtime
import donkey/app/browser_gate
import donkey/app/browser_login
import donkey/domain/computer_pure
import donkey/app/proactive_runtime
import donkey/domain/message
import donkey/domain/proactive_pure
import donkey/domain/agent_message
import donkey/domain/providers/descriptors
import donkey/ports/provider
import donkey/ports/http
import donkey/ports/channel
import donkey/ports/tool
import donkey/ports/runtime_state
import donkey/app/orchestrator
import donkey/app/sandbox
import donkey/app/ipc_server
import donkey/adapters/http/gateway_server
import donkey/adapters/http/screen_server
import donkey/app/screen_service
import donkey/app/chat_bridge
import donkey/acp_cli
import donkey/app/editor_registry
import donkey/app/editor_files
from donkey/ports/command_services import CommandArgFn, GithubCommandFn
import donkey/app/github_token
import donkey/app/secret_command
import donkey/app/senha_command
import donkey/domain/gateway/dashboard_pure
import donkey/domain/gateway/identity_pure
import donkey/app/heartbeat
import donkey/app/reminders
import donkey/app/attachment_retention
import donkey/app/sessions_prune
import donkey/app/scheduler_wiring
import donkey/app/metrics_server
import donkey/app/outbound_runtime
import donkey/app/gateway_drainer
import donkey/app/session_manager
import donkey/adapters/state/daemon_lease
import donkey/app/session_bootstrap
from donkey/app/skill_runtime import skillRegistry
import donkey/app/credential_runtime
import donkey/app/session_ingress
import donkey/app/named_agents
import donkey/adapters/state/turn_journal_store
import donkey/app/doctor
import donkey/app/setup_wizard
import donkey/app/service_handler
import donkey/app/tui_handler
import donkey/app/daemon_start_handler
import donkey/ctl_handler
import donkey/ports/memory
import donkey/adapters/ipc/types    as ipcTypes
import donkey/bootstrap/daemon_types
import donkey/bootstrap/gateway_startup
import donkey/bootstrap/wiring
export daemon_types, gateway_startup, wiring


proc printVersion = echo versionText()

proc printHelp = echo cliHelpText()

# ── daemon ─────────────────────────────────────────────────────────────────────

  ## Telegram holds getUpdates open until a message or this many seconds: a
  ## message arrives at once, and an idle bot makes one request per 10 s. The
  ## wait occupies one blocking-executor worker.
##
## Architecture (post-refactor):
##
##   globalOutbox: AsyncQueue[OutboundMessage] — all orchestrators write here.
##   Daemon loop is async; Telegram's getUpdates long-polls on the blocking
##   executor (app/blocking_executor), so the loop never waits for it.
##   Each iteration: drain globalOutbox → drain Discord → poll Telegram → yield.
##   Orchestrators are asyncSpawn tasks; debounce lives in collectWithDebounce
##   (withTimeout, timer-exact). Streaming runs on its own thread, which builds
##   the provider closure from a StreamFactory (app/tool_loop_runtime).
##
## Stream routing:
##   OutboundMessage.streamId non-empty → streaming turn.
##   presentationState.streamMsgIds[channel|user|stream] = channelMsgId:
##     - first partial: send new message, store id
##     - subsequent partials: editMessage
##     - isPartial=false: editMessage + delete from presentationState













proc takeFinished[T](poll: var Future[Result[T, string]]): Option[Result[T, string]] =
  ## A channel poll's result once its job finished, clearing the slot for the
  ## next poll; none while it is still running.
  if poll == nil or not poll.finished:
    return none(Result[T, string])
  let value =
    try:
      poll.read()
    except CatchableError as e:
      err(Result[T, string], e.msg)
  poll = nil
  some(value)






proc offLoopHttpGet(url: string; headers: seq[HttpHeader]; allowHosts: seq[string]):
    Future[Result[HttpResponse, string]] {.async: (raises: []).} =
  ## A native tool's GET (github) on the blocking executor, from plain data.
  try:
    return await runOffLoop(httpGetJob, HttpGetJob(url: url, headers: headers,
      allowHosts: allowHosts, timeoutSec: OffLoopHttpTimeoutSec))
  except CancelledError:
    return err("cancelled")
  except CatchableError as e:
    return err(e.msg)

proc offLoopHttpPost(url, body: string; headers: seq[HttpHeader]; allowHosts: seq[string];
                      timeoutSec: int):
    Future[Result[HttpResponse, string]] {.async: (raises: []).} =
  ## An export (OTLP) — or an A2A call with the agent's own deadline
  ## (E15.3) — on the blocking executor, from plain data.
  try:
    return await runOffLoop(httpPostJob, HttpPostJob(url: url, body: body, headers: headers,
      allowHosts: allowHosts,
      timeoutSec: if timeoutSec > 0: timeoutSec else: OffLoopHttpTimeoutSec))
  except CancelledError:
    return err("cancelled")
  except CatchableError as e:
    return err(e.msg)

proc offLoopHttpPatch(url, body: string; headers: seq[HttpHeader]; allowHosts: seq[string];
                       timeoutSec: int):
    Future[Result[HttpResponse, string]] {.async: (raises: []).} =
  ## A GitHub write (closing an issue) on the blocking executor.
  try:
    return await runOffLoop(httpPostJob, HttpPostJob(patch: true, url: url, body: body,
      headers: headers, allowHosts: allowHosts,
      timeoutSec: if timeoutSec > 0: timeoutSec else: OffLoopHttpTimeoutSec))
  except CancelledError:
    return err("cancelled")
  except CatchableError as e:
    return err(e.msg)

proc offLoopWebTool(job: WebToolJob): Future[WebToolOutput] {.async: (raises: []).} =
  ## web_fetch, fetch, http_fetch, web_search on the blocking executor.
  try:
    let ran = await runOffLoop(webToolWorker, job)
    if ran.isErr:
      return WebToolOutput(text: "Error: " & ran.error)
    return ran.get
  except CancelledError:
    return WebToolOutput(text: "Error: cancelled")
  except CatchableError as e:
    return WebToolOutput(text: "Error: " & e.msg)

proc offLoopSpeechTool(job: SpeechJob): Future[SpeechOutput] {.async: (raises: []).} =
  ## transcribe_audio and text_to_speech on the blocking executor.
  try:
    let ran = await runOffLoop(speechToolWorker, job)
    if ran.isErr:
      return SpeechOutput(text: "Error: " & ran.error, error: ran.error)
    return ran.get
  except CancelledError:
    return SpeechOutput(text: "Error: cancelled", error: "cancelled")
  except CatchableError as e:
    return SpeechOutput(text: "Error: " & e.msg, error: e.msg)

proc offLoopProcessRun(spec: ProcessSpec): Future[Result[ProcessOutput, string]] {.async: (raises: []).} =
  ## A native tool's process (git_inspect) on the blocking executor.
  try:
    return await runOffLoop(processJob, ProcessJob(spec: spec))
  except CancelledError:
    return err("cancelled")
  except CatchableError as e:
    return err(e.msg)

func accessPortOf(memory: MdFileAdapter): AccessPort =
  ## Revocation from the profile, DM access from the instance allowlist.
  memory.toAccessPort(dmAllowlistOf(memory.paddocksDir))



proc envIntValue(env: Environment; name: string; default: int): int =
  let raw = env.stripped(name)
  if raw.len == 0:
    return default
  try:
    result = parseInt(raw)
  except ValueError:
    result = default









proc slackSocketHttp(): HttpRuntimePort {.nimcall, gcsafe.} =
  ## Built on the Socket Mode reader thread (see SlackHttpFactory).
  newStdHttpAdapter(timeout = 15, maxRetries = 2,
                    circuitBreaker = false).toRuntimePort()

proc apiChatNowMs(): int64 {.gcsafe, raises: [].} =
  int64(epochTime() * 1000)

proc editorRandom(n: int): Result[seq[byte], string] {.gcsafe, raises: [].} =
  var bytes = newSeq[byte](n)
  if not urandom(bytes): return err("no system randomness")
  ok(bytes)






proc editorApprovalInput(userId: UserId; text: string): Option[string] {.gcsafe, raises: [].} =
  ## An approval answered in the editor (E10.4): the channels' handler.
  try:
    tryHandleApprovalInput(userId, text)
  except Exception as e:  ## effect boundary: callee raises are unannotated
    some("Erro: " & e.msg)

proc apiChatNap(ms: int) {.gcsafe, raises: [].} =
  ## The gateway runs on the daemon loop and its turns wait with `sleepAsync`
  ## (`poll(stepMs = 0)`), so the bridge never naps here. A blocking poll on
  ## this loop would stall every connection: nested `waitFor` is not an
  ## option, so this only bounds such a misuse.
  os.sleep(ms)

# Forward declaration for handleGatewayFallback (defined later, used in setupIpcServer)
proc handleGatewayFallback(ctx: DaemonContext; cfg: DonkeyConfig;
                          memory: MdFileAdapter; msg: InboundMessage;
                          log: Logger) {.gcsafe.}

# Forward declaration for buildDaemonSessionServices (defined later, used in setupIpcServer)
func buildDaemonSessionServices(ctx: DaemonContext; cfg: DonkeyConfig;
                                memory: MdFileAdapter;
                                log: Logger): SessionIngressServices

proc userSchedulePort(cfg: DonkeyConfig): SchedulePort =
  ## The store `manage_schedules` writes to; none when the scheduler is off,
  ## so the tool does not accept jobs that would never run.
  let lookup: EnvLookup = proc(name: string): string {.
      gcsafe, raises: [], noSideEffect.} = cfg.env.get(name)
  if not parseSchedulerConfig(lookup).enabled:
    return SchedulePort()
  newScheduleStoreRef(cfg.home / "state").toSchedulePort()

proc activeChannelsOf(ctx: DaemonContext): ActiveChannels =
  ## The channels this daemon runs, for the status views.
  let e = ctx.env
  if e.telegramToken.len > 0: result.incl ckTelegram
  if e.discordToken.len > 0: result.incl ckDiscord
  if e.wecomCorpId.len > 0: result.incl ckWeCom
  if e.wechatAppId.len > 0: result.incl ckWeChat
  if ctx.adapters.qq.enabled(): result.incl ckQQ
  if e.feishuAppId.len > 0: result.incl ckFeishu
  if e.slackBotToken.len > 0: result.incl ckSlack
  if e.whatsappAccessToken.len > 0: result.incl ckWhatsApp
  if ctx.adapters.signal.account.len > 0: result.incl ckSignal
  if e.dingTalkAppKey.len > 0: result.incl ckDingTalk
  if e.matrixConfigured: result.incl ckMatrix
  if ctx.adapters.em.imapHost.len > 0 or ctx.adapters.em.smtpHost.len > 0: result.incl ckEmail
  if e.lineChannelAccessToken.len > 0: result.incl ckLine
  if e.teamsAppId.len > 0 and e.teamsAppPassword.len > 0: result.incl ckTeams
  if e.mattermostUrl.len > 0 and e.mattermostToken.len > 0: result.incl ckMattermost
  if e.twilioAuthToken.len > 0 and e.twilioWebhookUrl.len > 0: result.incl ckSms
  if e.irc.host.len > 0: result.incl ckIrc
  if e.ntfy.topic.len > 0: result.incl ckNtfy
  if e.simplexUrl.len > 0: result.incl ckSimplex
  if e.blueBubbles.url.len > 0: result.incl ckBlueBubbles
  if e.googleChatProjectNumber.len > 0: result.incl ckGoogleChat

proc setupIpcServer(cfg: DonkeyConfig;
                    runtime: DaemonRuntime;
                    toolsCount: int;
                    daemonStartMs: int64;
                    channels: ActiveChannels;
                    log: Logger;
                    gatewayInboundCtx: DaemonContext;
                    gatewayInboundMemory: MdFileAdapter;
                    gatewayInboundLog: Logger) =
  let sockPath = cfg.home / SockFileName
  let ipcStatusFn: StatusProvider = proc(): DaemonStatus {.gcsafe, raises: [].} =
    ## Reads the live session table (runtime.sm): the `sm` argument is a copy
    ## taken at startup, and showed the startup sessions forever.
    var memoryStats: MemoryStats
    var memoryBackend = "md"
    when HasGraphBackend:
      if gatewayInboundMemory.hasMagmaBackend:
        memoryBackend = "md+" & gatewayInboundMemory.magmaBackendName
        try:
          memoryStats = loadMagmaMemoryStats(gatewayInboundMemory)
        except CatchableError:
          discard
    daemonStatus(runtime.sm, DaemonStatusInputs(
      channels: channels, health: runtime.routeHealth, toolsCount: toolsCount,
      uptimeSec: (nowMs() - daemonStartMs) div 1000,
      providers: availableProviderNames(detectProviderAvailability()),
      memoryBackend: memoryBackend, memoryStats: memoryStats))
  let ipcLogFn: LogProvider = proc(n: int): seq[IpcLogEntry] {.gcsafe, raises: [].} =
    for e in ringSnapshot(n):
      result.add(IpcLogEntry(ts: e.ts, level: e.level, subsys: e.sub, msg: e.msg))
  let gwInboundFn: GatewayInboundFn =
    proc(msg: InboundMessage) {.gcsafe, raises: [CatchableError].} =
      try:
        handleGatewayFallback(gatewayInboundCtx, cfg, gatewayInboundMemory, msg,
                              gatewayInboundLog)
      except CatchableError as e:
        raise e
      except Exception as e:  ## effect boundary: callee raises are unannotated
        raise newException(CatchableError, "gateway inbound: " & e.msg, e)
  let gatewayAccess = accessPortOf(gatewayInboundMemory)
  let gwAuthorizeFn: AuthorizeFn =
    proc(userId: UserId): AuthVerdict {.gcsafe, raises: [].} =
      authorizeUser(userId, gatewayAccess, cfg.dmPolicy)
  let ipcResetFn: ResetProvider =
    proc(host: string): bool {.gcsafe, raises: [].} =
      resetCircuit(host)
  try:
    startIpcServer(newFsAdapter(), sockPath, ipcStatusFn, ipcLogFn, ipcResetFn)
    log.info("IPC socket: " & sockPath)
  except CatchableError as e:
    log.warn("IPC socket disabled: " & e.msg)
  ## E29.2/C7: o servidor da tela, no mesmo laço do gateway. Sem ele o
  ## link da ferramenta browser_screen não abre porta nenhuma — o
  ## serviço fica desabilitado e a ferramenta diz isso por nome.
  let screenSvc = gatewayInboundCtx.services.screenService
  if screenSvc != nil and screenSvc.enabled:
    let (screenBind, screenPort, screenValid) = screenListen(cfg, log)
    if screenValid:
      let screenHandler: ScreenHandlerFn =
        proc(httpMethod, path, cookie, body: string): Future[ScreenResponse]
            {.async, gcsafe.} =
          return await screenSvc.handle(httpMethod, path, cookie, body)
      let screenStart = startScreenServer(screenPort, screenHandler,
                                          bindAddr = screenBind,
                                          log = log.child("screen"))
      if screenStart.isErr:
        log.error("screen disabled: " & screenStart.error)
        screenSvc.enabled = false
      else:
        gatewayInboundCtx.services.screenServer = screenStart.get()
        log.info("screen: http://" & screenBind & ":" & $screenPort &
                 " (link 15 min, uma sessão)")
  let httpPort = resolveGatewayPort(cfg.env.get("DONKEY_HTTP_PORT"))
  let gwStatusFn: GatewayStatusFn = proc(): DaemonStatus {.gcsafe.} =
    ipcStatusFn()
  let gwLogFn: GatewayLogFn = proc(n: int): seq[IpcLogEntry] {.gcsafe.} =
    ipcLogFn(n)
  let gwEventFn: GatewayEventFn = proc(n: int): seq[AgentEvent] {.gcsafe.} =
    agentEventSnapshot(n)
  let gwSessionsFn: GatewaySessionsFn = proc(): seq[SessionDetail] {.gcsafe.} =
    ## The gateway runs on the daemon loop: the live table is read directly.
    runtime.sm.listSessionDetails()
  let gwProvidersFn: GatewayProvidersFn = proc(): string {.gcsafe.} =
    buildProvidersJson(
      detectProviderAvailability(),
      runtime.routeHealth.cooldowns(),
      aggregateProviderFeedback(runtime.routeHealth.feedback()))
  let enqueueSessionTask: SessionTaskEnqueue =
    proc(msg: InboundMessage; kind: TaskKind; payload: string)
        {.gcsafe, raises: [CatchableError].} =
      try:
        ensureSessionTask(
          runtime.sm, msg,
          buildDaemonSessionServices(gatewayInboundCtx, cfg, gatewayInboundMemory,
                                     gatewayInboundLog),
          runtime.msgSeq, kind, payload)
      except CatchableError as e:
        raise e
      except Exception as e:  ## effect boundary: callee raises are unannotated
        raise newException(CatchableError, "gateway session task: " & e.msg, e)
  let gwSessionActionFn: GatewaySessionActionFn =
    proc(rawUserId: string; taskKind: TaskKind;
         payload: string): GatewaySessionActionOutcome
        {.gcsafe, raises: [CatchableError].} =
      runSessionAction(runtime.sm, rawUserId, taskKind, payload,
                       gwAuthorizeFn, enqueueSessionTask)
  let httpBind = block:
    let raw = cfg.env.get("DONKEY_HTTP_BIND").strip()
    if raw.len > 0: raw else: "127.0.0.1"
  let httpToken = cfg.env.get("DONKEY_HTTP_TOKEN").strip()
  let httpAllowInsecure = cfg.env.get("DONKEY_HTTP_ALLOW_INSECURE").strip() == "1"
  if httpPort > 0:
    if not gatewayBindIsAllowed(httpBind, httpToken, httpAllowInsecure):
      log.error("HTTP gateway disabled: non-loopback bind (" & httpBind &
                ") requires DONKEY_HTTP_TOKEN and DONKEY_HTTP_ALLOW_INSECURE=1")
    else:
      let gwChatBridge = runtime.apiChatBridge
      ## E13.4: A2A on when its public URL is set (and valid).
      var a2aUrl = ""
      let a2aRaw = cfg.env.get("A2A_PUBLIC_URL").strip()
      if a2aRaw.len > 0:
        let checked = publicA2aUrl(a2aRaw)
        if checked.isErr: log.error(checked.error & " — A2A off")
        else: a2aUrl = checked.get
      let gatewayStart = startHttpGateway(httpPort, gwStatusFn, gwLogFn, gwEventFn, gwInboundFn,
                                          bindAddr = httpBind, authToken = httpToken,
                                          agentDispatchFn = gwInboundFn,
                                          sessionsFn = gwSessionsFn,
                                          providersFn = gwProvidersFn,
                                          sessionActionFn = gwSessionActionFn,
                                          authorizeFn = gwAuthorizeFn,
                                          chatBridge = gwChatBridge,
                                          editors = runtime.editors,
                                          approvalInput = editorApprovalInput,
                                          editorFiles = currentEditorFiles(),
                                          a2aUrl = a2aUrl,
                                          modelName = cfg.defaultModel,
                                          agentTimeoutMs = resolveAgentTimeoutMs(
                                            cfg.env.get("DONKEY_HTTP_AGENT_TIMEOUT_SEC")))
      if gatewayStart.isErr:
        log.error("HTTP gateway disabled: " & gatewayStart.error)
      else:
        log.info("HTTP gateway: http://" & httpBind & ":" & $httpPort &
                 (if httpToken.len > 0: " (bearer auth enabled)" else: ""))
        if httpToken.len > 0 and httpBind notin ["127.0.0.1", "localhost", "::1", "[::1]"]:
          log.warn("HTTP gateway is not loopback and has no TLS; put it behind a " &
                   "TLS-terminating reverse proxy — the Bearer token travels in cleartext")
  else:
    log.info("HTTP gateway: disabled")

func buildDaemonSessionServices(ctx: DaemonContext;
                                cfg: DonkeyConfig;
                                memory: MdFileAdapter;
                                log: Logger): SessionIngressServices =
  result = buildSessionIngressServices(
    memory.toRuntimePort(),
    cfg,
    ctx.services.toolClients,
    ctx.services.tools,
    ctx.runtime.globalOutbox,
    log,
    cfg.sandboxMode,
    cfg.sandboxRuntimeCmd,
    cfg.sandboxImage,
    nil,
    ctx.services.globalSearchFn,
    accessPortOf(memory),
    cfg.dmPolicy,
    newStdHttpAdapter(allowlist = cfg.webAllowlist,
                      proxy = cfg.env.get("DONKEY_WEB_PROXY").strip()).toRuntimePort(),
    buildProviderBundle,
    ctx.services.skills.builder(),
    buildSkillRuntimePolicyResolver(cfg),
    routeRecordHook = proc(selection: ProviderSelection) {.gcsafe, raises: [].} =
      ctx.runtime.routeHealth.recordChoice(selection),
    routeResultHook = proc(selection: ProviderSelection; elapsedMs: int64; ok: bool) {.gcsafe, raises: [].} =
      ctx.runtime.routeHealth.recordResult(selection, elapsedMs, ok),
    routeFeedbackHook = proc(): seq[RouteFeedback] {.gcsafe, raises: [].} =
      ctx.runtime.routeHealth.feedback(),
    routeCostHook = proc(): seq[RouteCostHint] {.gcsafe, raises: [].} =
      loadRouteCostHints(routeCostProviderIds()),
    routeProviderCooldownHook = proc(): seq[ProviderCooldown] {.gcsafe, raises: [].} =
      ctx.runtime.routeHealth.cooldowns(),
    subagentWorkspace = subagentWorkspacePort(),
    fs = newFsAdapter(),
    reminders = newReminderStore(memory.paddocksDir).toReminderPort(),
    schedules = userSchedulePort(cfg),
    backtrail = daemonBacktrail(cfg),
    process = newProcessAdapter(),
    attachments = newAttachmentStore(),
  )
  ## Turns in flight, so a crash is followed by a replay or a notice (E1).
  result.journal = turnJournalPort(newTurnJournalStore(cfg.home / "state" / "turns"))
  ## The `[[bots]]` personas: agent files in {home}/agents (E3).
  result.botPersonas = BotPersonas(home: cfg.home)
  for bot in cfg.bots:
    if bot.agent.len > 0:
      result.botPersonas.agentOf[bot.name] = bot.agent

proc handleDaemonSessionFallback(runtime:  var DaemonRuntime;
                                  msg:      InboundMessage;
                                  services: SessionIngressServices) =
  handleSessionFallback(runtime.sm, runtime.msgSeq, msg, services)

proc handleTelegramFallback(runtime:      var DaemonRuntime;
                            msg:          InboundMessage;
                            services:     SessionIngressServices) =
  handleDaemonSessionFallback(runtime, msg, services)

proc processInboundMediaDownload(msg: var InboundMessage;
                                 channelPort: OutboundChannelPort;
                                 paddockDir: string;
                                 speech: SpeechSettings;
                                 log: Logger) =
  ## Downloads an inbound attachment and stores it inside the paddock.
  ## The channel file_id is never forwarded to the provider.
  if msg.mediaUrl.len == 0:
    return

  let fileId = msg.mediaUrl
  let downloadResult = channelPort.downloadFile(fileId)
  if downloadResult.isOk:
    let download = downloadResult.get()
    defer:
      if download.localPath.len > 0:
        discard tryRemoveFile(download.localPath)
    let saveResult = applyInboundAttachment(
      msg, download, paddockDir, newAttachmentStore(),
      msg.mediaFileName, msg.mediaMimeType)
    if saveResult.isOk:
      log.info($msg.channel & ": attached " & saveResult.value.relPath &
               " (" & $saveResult.value.size & " bytes)")
      ## E18.2: áudio encaminhado volta como transcrição, sem turno.
      discard transcribeForwardedAudio(msg, saveResult.value, newFsAdapter(),
                                       speech, newStdHttpAdapter().toRuntimePort())
    else:
      log.warn($msg.channel & ": failed to save attachment: " & saveResult.error)
      if msg.text.len > 0:
        msg.text.add("\n\n")
      msg.text.add("[Falha ao salvar o anexo: " & saveResult.error & "]")
      msg.mediaUrl = ""
  else:
    log.debug($msg.channel & ": downloadFile not available for " & fileId)
    ## Some channels already provide a public URL; leave it for the provider
    ## instead of replacing a potentially valid image with an error marker.
    let looksLikeUrl = msg.mediaUrl.startsWith("http://") or
                       msg.mediaUrl.startsWith("https://")
    if not looksLikeUrl:
      if msg.text.len > 0:
        msg.text.add("\n\n")
      msg.text.add("[Falha ao baixar o anexo: " & downloadResult.error & "]")
      msg.mediaUrl = ""

func outboundPortForChannel(ports: OutboundChannelPorts;
                            channel: ChannelKind): OutboundChannelPort =
  case channel
  of ckTelegram: ports.telegram
  of ckDiscord: ports.discord
  of ckWeCom: ports.wecom
  of ckWeChat: ports.wechat
  of ckQQ: ports.qq
  of ckFeishu: ports.feishu
  of ckSlack: ports.slack
  of ckWhatsApp: ports.whatsapp
  of ckSignal: ports.signal
  of ckDingTalk: ports.dingtalk
  of ckMatrix: ports.matrix
  of ckEmail: ports.email
  of ckCli: ports.cli
  of ckLine: ports.line
  of ckTeams: ports.teams
  of ckMattermost: ports.mattermost
  of ckSms: ports.sms
  of ckIrc: ports.irc
  of ckNtfy: ports.ntfy
  of ckSimplex: ports.simplex
  of ckBlueBubbles: ports.bluebubbles
  of ckGoogleChat: ports.googleChat

proc makeCompleteBuilder(): proc(preferencesMd: string): CompleteFn {.gcsafe.} =
  result = proc(preferencesMd: string): CompleteFn {.gcsafe.} =
    buildCompleteFn(preferencesMd, buildProviderBundle)

proc envPositiveInt(env: Environment; name: string; default: int): int =
  try:
    let v = parseInt(env.stripped(name))
    if v > 0: v else: default
  except ValueError:
    default

func mcpServerName(command: string; args: seq[string]): string =
  ## What the person reads on the approval card: the command and its first
  ## argument that is not a flag (`npx -y @org/server` → "npx @org/server").
  result = command.extractFilename
  for a in args:
    if not a.startsWith("-"):
      result.add " " & a
      break

proc telegramTypingFn(ctx: DaemonContext; log: Logger): TypingFn =
  ## Typing through the bot the person last wrote to (E3.3); `ctx` is alive
  ## for the whole process.
  result = proc(userId: UserId; channel: ChannelKind) {.gcsafe, raises: [].} =
    if channel == ckTelegram:
      try:
        let tg = adapterFor(addr ctx.adapters.tgBots, addr ctx.adapters.tg, userId)
        tg[].sendTyping(userId).isOkOr:
          log.warn("tg sendTyping failed for user=" & $userId & " reason=" & error)
      except CatchableError: discard

proc drainTelegramEvents(runtime:      var DaemonRuntime;
                         tgAdapter:    var TelegramAdapter;
                         poll:         var Future[Result[HttpResponse, string]];
                         noteInbound:  proc(msg: var InboundMessage) {.gcsafe.};
                         outboundPorts: OutboundChannelPorts;
                         services:     SessionIngressServices;
                         memory:       MdFileAdapter;
                         modelCatalogLoader: ModelCatalogLoader;
                         log:          Logger): bool =
  ## One bot's updates. getUpdates runs on the blocking executor; this drain
  ## starts it and, on a later tick, takes its result. The offset stays in
  ## the bot's adapter, the identities are shared by all bots. `noteInbound`
  ## tags each authorized message with its bot and makes that bot the one
  ## that answers the person (telegram_bots), before anything is sent.
  if poll == nil:
    poll = runOffLoop(fetchTelegramUpdates, tgAdapter.pollRequest())
    return false
  let finished = poll.takeFinished()
  if finished.isNone:
    return false
  let fetched = finished.get
  var tgMsgs = tgAdapter.acceptTelegramUpdates(fetched).valueOr:
    log.error("telegram receive: " & error)
    return false
  ## The offset moved: the next long poll can start now.
  poll = runOffLoop(fetchTelegramUpdates, tgAdapter.pollRequest())
  ## A file id belongs to the bot whose update carried it.
  let mediaPort = telegramOutboundPort(addr tgAdapter)
  let completeBuilder = makeCompleteBuilder()
  let runtimePtr = addr runtime

  for msg in tgMsgs.mitems:
    let auth = authorizeResolvedInbound(
      runtime.sm, tgAdapter.resolver.identityGate(), ckTelegram,
      msg.userId, msg.text)
    if not auth.allowed:
      log.warn("telegram: unauthorized message from " & $msg.userId)
      continue
    noteInbound(msg)

    let stagedReaction = shouldStageReaction(msg)
    if stagedReaction:
      tgAdapter.sendTyping(msg.userId).isOkOr:
        log.warn("tg sendTyping (staged) failed for user=" & $msg.userId & " reason=" & error)
      stageReaction(runtime.presentationState, outboundPorts, msg)
    
    # Download media if present
    if msg.mediaUrl.len > 0 and runtime.sm.canAdmitSessionTask(msg.userId, tkUserMsg):
      processInboundMediaDownload(msg, mediaPort, memory.paddockDir(msg.userId),
                                  speechSettings(services.cfg.env), log)
    if msg.directReply.len > 0:
      tgAdapter.send(OutboundMessage(userId: msg.userId, channel: ckTelegram,
                                     text: msg.directReply,
                                     replyTo: msg.threadId)).isOkOr:
        log.warn("telegram: forwarded transcript reply failed: " & error)
      continue
    
    if telegram_runtime.handleTelegramMessage(
      msg, runtime.sm, tgAdapter, runtime.presentationState, memory, completeBuilder,
      modelCatalogLoader,
      services.toolClients.len, services.tools.len + nativeSessionTools().len, runtime.msgSeq, runtime.daemonStartMs, log,
      proc(msg: InboundMessage; taskKind: TaskKind; payload: string) {.gcsafe.} =
        ensureSessionTask(runtimePtr[].sm, msg, services, runtimePtr[].msgSeq, taskKind, payload),
      skillRegistry(services.cfg.env), editorCommandFn(runtime.editors),
      githubCommandFn(services.cfg.home), secretCommandFn(services.cfg.home),
      senhaCommandFn(services.cfg.home)):
      if stagedReaction:
        completeReaction(runtime.presentationState, outboundPorts, msg.channel,
                         msg.userId, msg.channelId, statusMessageId(msg), false)
    else:
      handleTelegramFallback(runtime, msg, services)
  true

proc publishDueReminders(runtime: var DaemonRuntime;
                         memory:  MdFileAdapter;
                         log:     Logger) =
  ## The one place reminders are delivered: every 30 s on the daemon tick.
  if nowMs() - runtime.lastReminderCheckMs < 30_000:
    return
  runtime.lastReminderCheckMs = nowMs()
  let outbox = runtime.globalOutbox
  let reminderLog = log
  let fired = deliverDueReminders(
    newReminderStore(memory.paddocksDir).toReminderPort(), getTime().toUnix(),
    proc(reminder: Reminder): Result[void, string] {.gcsafe, raises: [].} =
      try:
        outbox.putNoWait(reminderMessage(reminder))
        reminderLog.info("reminder fired " & $reminder.userId)
        ok()
      except CatchableError as e:
        err(e.msg),
    log)
  discard fired

proc drainGlobalOutbox(runtime:  var DaemonRuntime;
                       adapters: var DaemonAdapters;
                       log:      Logger) =
  let outboundPorts = buildRuntimeOutboundPorts(adapters)
  while runtime.globalOutbox.len > 0:
    var outMsg = runtime.globalOutbox.getNoWait()
    outMsg.channel = channelForReply(outMsg, runtime.sm.latestChannel(outMsg.userId))
    if answersApiTurn(outMsg):
      ## API replies belong to a waiting HTTP turn, never to a channel port;
      ## so does a person's reply to a turn an editor started (E10.2).
      ## A reply without a turn token (a scheduled firing for an `api:` user,
      ## for example) must not close an unrelated HTTP request.
      if outMsg.bridgeToken == 0:
        log.warn("dropping an API reply without a turn token for " &
                 $outMsg.userId)
        continue
      if runtime.apiChatBridge != nil:
        discard runtime.apiChatBridge.deliver(outMsg, outMsg.bridgeToken)
      continue
    completeReactionFor(runtime.presentationState, outboundPorts, outMsg)
    routeOutbound(outMsg, outboundPorts, log, runtime.presentationState, runtime.ledger,
                  runtime.deadLetters)
    settleDiscordCursorOnReply(adapters.dc, runtime.sm, outMsg)
  ## Replies a channel refused earlier, when their retry is due.
  if runtime.deadLetters != nil and runtime.deadLetters.letters.len > 0:
    let tried = runtime.deadLetters.retryDue(epochMs(),
      proc(m: OutboundMessage): Result[void, string] {.gcsafe.} =
        sendThroughPorts(m, outboundPorts))
    if tried > 0:
      log.info("dead letters: retried " & $tried & ", " &
               $runtime.deadLetters.letters.len & " kept")

proc startDaemonIngress(ctx: DaemonContext;
                        log: Logger) =
  ## E12.3: every bot's gateway in one child, when Discord runs as a process.
  var discordChild = ckDiscord in ctx.env.processChannels and
    (ctx.env.discordToken.len > 0 or ctx.adapters.dcBots.slots.len > 0)
  if discordChild:
    startDiscordProcess(getAppFilename(), log).isOkOr:
      ## No child: the gateways run here, rather than Discord going dark.
      log.error("discord: " & error & "; running the gateways in the daemon")
      discordChild = false
  startOptionalDiscordGateway(ctx.adapters.dc, ctx.env.discordToken, ctx.env.discordGuildId, log,
                              gatewayHere = not discordChild)
  for slot in ctx.adapters.dcBots.slots.mitems:
    startOptionalDiscordGateway(slot.adapter, slot.adapter.token, ctx.env.discordGuildId,
                                log, bot = slot.name, gatewayHere = not discordChild)
  startOptionalWeComGateway(ctx.env.wecomCorpId, log)
  startOptionalWeChatGateway(ctx.env.wechatAppId, log)
  startOptionalFeishuGateway(ctx.adapters.fs, ctx.env.feishuAppId, log)
  startOptionalSlackGateway(ctx.adapters.sl, ctx.env.slackBotToken,
                            ctx.env.slackAppToken, ctx.env.slackSigningSecret,
                            slackSocketHttp, log)
  startOptionalDingTalkGateway(ctx.adapters.dt, ctx.env.dingTalkAppKey, log)
  startOptionalMattermostGateway(ctx.env.mattermostUrl, ctx.env.mattermostToken,
                                 ckMattermost in ctx.env.processChannels, log)
  if ctx.env.processProblem.len > 0:
    log.error(ctx.env.processProblem)
  if ctx.env.ircProblem.len > 0:
    log.error("irc: " & ctx.env.ircProblem)
  elif ctx.env.irc.host.len == 0:
    log.info("IRC_SERVER not set — IRC disabled")
  elif ckIrc in ctx.env.processChannels:
    ## E12.3: the connection in a child, so a Defect there spares the daemon.
    startIrcProcess(getAppFilename(), ctx.env.irc, log).isOkOr:
      ## No child: the connection runs here, rather than IRC going dark.
      log.error("irc: " & error & "; running the connection in the daemon")
      startIrc(ctx.env.irc, log).isOkOr:
        log.error("irc: " & error)
  else:
    startIrc(ctx.env.irc, log).isOkOr:
      log.error("irc: " & error)
  if ctx.env.ntfy.topic.len == 0:
    log.info("NTFY_TOPIC not set — ntfy disabled")
  elif ctx.adapters.ntfy.configError.len > 0:
    log.error("ntfy: " & ctx.adapters.ntfy.configError)
  else:
    startNtfy(ctx.adapters.ntfy.settings, log).isOkOr:
      log.error("ntfy: " & error)
  if ctx.env.blueBubbles.url.len == 0:
    log.info("BLUEBUBBLES_URL not set — BlueBubbles disabled")
  elif ctx.adapters.blueBubbles.configError.len > 0:
    log.error("bluebubbles: " & ctx.adapters.blueBubbles.configError)
  else:
    startBlueBubbles(ctx.adapters.blueBubbles.settings, log).isOkOr:
      log.error("bluebubbles: " & error)
  if ctx.env.simplexUrl.len == 0:
    log.info("SIMPLEX_URL not set — SimpleX disabled")
  elif ctx.adapters.simplex.configError.len > 0:
    log.error("simplex: " & ctx.adapters.simplex.configError)
  else:
    startSimplex(ctx.adapters.simplex.settings, log).isOkOr:
      log.error("simplex: " & error)
  startOptionalMatrixGateway(ctx.adapters.mx, ctx.env.matrixConfigured, log)
  startOptionalWhatsAppGateway(ctx.adapters.wa, ctx.env.whatsappAccessToken,
                               ctx.env.whatsappPhoneNumberId, log)
  ## The LINE route can enqueue as soon as the receiver binds; the queue must
  ## be open first (an unopened Channel cannot be sent to from a worker).
  if ctx.env.lineChannelAccessToken.len > 0:
    ctx.adapters.ln.openQueue()
    log.info("LINE webhook queue started")
  startOptionalWebhookReceiver(ctx.env,
    ctx.adapters.qq.enabled() and ctx.adapters.qq.kind == qbkOneBot, log,
    teamsApps = ctx.adapters.teamsBots.routeApps())
  startOptionalQQGateway(ctx.adapters.qq, ctx.env, log)
  if ctx.env.telegramToken.len > 0:
    log.info("Telegram bot starting (token len=" & $ctx.env.telegramToken.len & ")")
    ctx.adapters.tg.registerBotCommands().isOkOr:
      log.warn("Telegram registerBotCommands failed: " & error)
    log.info("Telegram bot started, polling active")
  for slot in ctx.adapters.tgBots.slots:
    slot.adapter.registerBotCommands().isOkOr:
      log.warn("Telegram bot " & slot.name & " registerBotCommands failed: " & error)
    log.info("Telegram bot " & slot.name & " started, polling active")

proc setupDaemonRuntime(ctx: DaemonContext;
                        cfg: DonkeyConfig;
                        memory: MdFileAdapter;
                        log: Logger) =
  ## The Discord DM cursor is saved by the adapter after delivery; the memory
  ## that stores it lives here.
  ctx.adapters.dc.cursor.save = proc(userId: UserId; msgId: string) {.gcsafe.} =
    discard memory.saveChannelPreference(userId, "discord_last_msg_id", msgId)
  setupIpcServer(cfg, ctx.runtime, ctx.services.tools.len + nativeSessionTools().len, ctx.runtime.daemonStartMs,
                 activeChannelsOf(ctx), log,
                 ctx, memory, log)

proc activateDaemonBootstrap(ctx: DaemonContext;
                             cfg: DonkeyConfig;
                             memory: MdFileAdapter;
                             log: Logger) =
  startDaemonIngress(ctx, log)
  setupDaemonRuntime(ctx, cfg, memory, log)

proc handleGatewayFallback(ctx: DaemonContext;
                           cfg: DonkeyConfig;
                           memory: MdFileAdapter;
                           msg: InboundMessage;
                           log: Logger) {.gcsafe.} =
  let outboundPorts = buildRuntimeOutboundPorts(ctx.adapters)
  let approvalReply = tryHandleApprovalInput(msg.userId, msg.text)
  if approvalReply.isSome:
    let port = outboundPortForChannel(outboundPorts, msg.channel)
    if port.send != nil:
      discard port.send(OutboundMessage(
        userId: msg.userId, channel: msg.channel, text: approvalReply.get))
    return
  var resolvedMsg = msg
  if resolvedMsg.mediaUrl.len > 0 and ctx.runtime.sm.canAdmitSessionTask(msg.userId, tkUserMsg):
    processInboundMediaDownload(
      resolvedMsg,
      outboundPortForChannel(outboundPorts, resolvedMsg.channel),
      memory.paddockDir(resolvedMsg.userId),
      speechSettings(cfg.env),
      log,
    )
  if resolvedMsg.directReply.len > 0:
    ## E18.2: encaminhado transcrito volta direto, sem turno.
    let port = outboundPortForChannel(outboundPorts, resolvedMsg.channel)
    if port.send != nil:
      discard port.send(OutboundMessage(
        userId: resolvedMsg.userId, channel: resolvedMsg.channel,
        text: resolvedMsg.directReply, replyTo: resolvedMsg.channelId))
    return
  handleDaemonSessionFallback(
    ctx.runtime,
    resolvedMsg,
    buildDaemonSessionServices(ctx, cfg, memory, log),
  )

const
  EmailPollIntervalMs*  = 15_000
  SignalPollIntervalMs* = 2_000

proc buildDaemonGatewayDrainer(ctx: DaemonContext;
                               cfg: DonkeyConfig;
                               memory: MdFileAdapter;
                               log: Logger): GatewayDrainer =
  let completeBuilder = makeCompleteBuilder()
  let modelCatalogLoader = ctx.services.modelCatalogLoader
  let toolsCount = ctx.services.tools.len + nativeSessionTools().len
  let toolClientsCount = ctx.services.toolClients.len
  let outboundPorts = buildRuntimeOutboundPorts(ctx.adapters)
  let fallback = proc(msg: InboundMessage) {.gcsafe.} =
    handleGatewayFallback(ctx, cfg, memory, msg, log)
  let cmdEnv = newChannelRuntimeEnv(
    memory, completeBuilder, modelCatalogLoader, toolsCount,
    toolClientsCount, ctx.runtime.daemonStartMs, skillRegistry(cfg.env),
    editorCommandFn(ctx.runtime.editors), githubCommandFn(cfg.home),
    secretCommandFn(cfg.home), senhaCommandFn(cfg.home))

  initGatewayDrainer(
    drainDiscord = proc(): bool =
      drainDiscordGateway(ctx.env.discordToken.len > 0 or ctx.adapters.dcBots.slots.len > 0, proc(): bool =
        discord_runtime.drainDiscordEvents(
          ctx.runtime.sm, ctx.adapters.dc, ctx.env.discordToken, ctx.runtime.presentationState, cmdEnv,
          ctx.runtime.msgSeq, log,
          proc(msg: InboundMessage) =
            stageReaction(ctx.runtime.presentationState, outboundPorts, msg),
          proc(msg: InboundMessage) =
            completeReaction(ctx.runtime.presentationState, outboundPorts, msg.channel, msg.userId,
              msg.channelId, statusMessageId(msg), false),
          fallback,
          pickBot = proc(bot: string): ptr DiscordAdapter {.gcsafe.} =
            slotAdapter(addr ctx.adapters.dcBots, addr ctx.adapters.dc, bot),
          noteInbound = proc(userId: UserId; bot: string) {.gcsafe.} =
            noteInbound(ctx.adapters.dcBots, userId, bot))
        true
      ),
    drainWeCom = proc(): bool =
      drainWeComGateway(ctx.env.wecomCorpId.len > 0, proc(): bool =
        wecom_runtime.drainWeComEvents(
          ctx.adapters.wc, ctx.env.wecomCorpId, ctx.runtime.sm, cmdEnv,
          ctx.runtime.msgSeq, fallback, log)
        true
      ),
    drainWeChat = proc(): bool =
      drainWeChatGateway(ctx.env.wechatAppId.len > 0, proc(): bool =
        wechat_runtime.drainWeChatEvents(
          ctx.adapters.wch, ctx.env.wechatAppId, ctx.runtime.sm, cmdEnv,
          ctx.runtime.msgSeq, fallback, log)
        true
      ),
    drainQQ = proc(): bool =
      drainQQGateway(ctx.adapters.qq.enabled(), proc(): bool =
        qq_runtime.drainQQEvents(
          ctx.adapters.qq, ctx.runtime.sm, cmdEnv,
          ctx.runtime.msgSeq, fallback, log)
        true
      ),
    drainFeishu = proc(): bool =
      drainFeishuGateway(ctx.env.feishuAppId.len > 0, proc(): bool =
        feishu_runtime.drainFeishuEvents(
          ctx.adapters.fs, ctx.env.feishuAppId, ctx.runtime.sm, cmdEnv,
          ctx.runtime.msgSeq, fallback, log)
        true
      ),
    drainSlack = proc(): bool =
      drainSlackGateway(ctx.env.slackBotToken.len > 0 and
                        (ctx.env.slackSigningSecret.len > 0 or
                         ctx.env.slackAppToken.len > 0), proc(): bool =
        slack_runtime.drainSlackEvents(
          ctx.adapters.sl, ctx.runtime.sm, cmdEnv,
          ctx.runtime.msgSeq, fallback, log)
        true
      ),
    drainDingTalk = proc(): bool =
      let count = drainDingTalkGateway(
        ctx.env.dingTalkAppKey.len > 0,
        proc(): (bool, InboundMessage) =
          var (hasEvent, event) = ctx.adapters.dt.tryRecvEvent()
          while hasEvent:
            if event.content.strip.len > 0 or event.downloadCode.len > 0:
              ## The generic gateway fallback does not dispatch `/continue`;
              ## do not admit link commands here until a DingTalk command
              ## runtime exists.
              let auth = authorizeInbound(
                ctx.runtime.sm, ctx.adapters.dt.resolver.identityGate(),
                ckDingTalk, event.rawId, event.content, ilsNone)
              if not auth.allowed:
                log.warn("dingtalk: unauthorized message from " &
                         (if auth.identified: $auth.userId else: "unidentified sender"))
                (hasEvent, event) = ctx.adapters.dt.tryRecvEvent()
                continue
              return (true, InboundMessage(
                userId: auth.userId,
                channel: ckDingTalk,
                channelId: event.messageId,
                messageId: event.messageId,
                text: event.content,
                mediaUrl: event.downloadCode,
              ))
            (hasEvent, event) = ctx.adapters.dt.tryRecvEvent()
          (false, InboundMessage()),
        fallback,
        log
      )
      count > 0,
    drainLine = proc(): bool =
      if ctx.env.lineChannelAccessToken.len == 0:
        return false
      let linePolicy = LinePolicy(
        allowedGroups: ctx.env.lineAllowedGroups,
        allowedUsers:  ctx.env.lineAllowedUsers)
      ## Hand the `/continue` confirmation to the outbox so this drain does not
      ## wait for the LINE POST. The outbox drainer runs later on the same
      ## daemon thread, so this removes the wait from the channel drain, not
      ## from the daemon (an outbound worker is future work).
      let enqueueLineReply = proc(msg: OutboundMessage): Result[void, string] {.gcsafe, raises: [].} =
        try:
          ctx.runtime.globalOutbox.putNoWait(msg)
          ok()
        except AsyncQueueFullError:
          err("LINE: outbox full, /continue reply dropped")
      drainLineEvents(
        ctx.adapters.ln, ctx.runtime.sm, ctx.runtime.lineReplay,
        linePolicy, getTime().toUnix(), fallback, enqueueLineReply, log) > 0,
    drainTeams = proc(): bool =
      if (ctx.env.teamsAppId.len == 0 or ctx.env.teamsAppPassword.len == 0) and
          ctx.adapters.teamsBots.slots.len == 0:
        return false
      let enqueueTeamsReply = proc(msg: OutboundMessage): Result[void, string] {.gcsafe, raises: [].} =
        try:
          ctx.runtime.globalOutbox.putNoWait(msg)
          ok()
        except AsyncQueueFullError:
          err("Teams: outbox full, /continue reply dropped")
      drainTeamsEvents(ctx.adapters.teams, ctx.runtime.sm, ctx.runtime.teamsSeen,
                       fallback, enqueueTeamsReply, log,
        pickBot = proc(bot: string): ptr TeamsAdapter {.gcsafe.} =
          slotAdapter(addr ctx.adapters.teamsBots, addr ctx.adapters.teams, bot),
        noteInbound = proc(userId: UserId; bot: string) {.gcsafe.} =
          noteInbound(ctx.adapters.teamsBots, userId, bot),
        enqueueCallbackTask = proc(userId: UserId; kind: TaskKind;
                                   payload, messageId: string): bool {.gcsafe.} =
          enqueueSessionTask(ctx.runtime.sm, ctx.runtime.msgSeq, userId, kind,
                             payload, ckTeams, messageId)) > 0,
    drainMattermost = proc(): bool =
      if ctx.env.mattermostToken.len == 0:
        return false
      let enqueueMattermostReply = proc(msg: OutboundMessage): Result[void, string] {.gcsafe, raises: [].} =
        try:
          ctx.runtime.globalOutbox.putNoWait(msg)
          ok()
        except AsyncQueueFullError:
          err("Mattermost: outbox full, /continue reply dropped")
      drainMattermostEvents(ctx.adapters.mm, ctx.runtime.sm, fallback,
                            enqueueMattermostReply, log) > 0,
    drainGoogleChat = proc(): bool =
      if ctx.env.googleChatProjectNumber.len == 0:
        return false
      let enqueueChatReply = proc(msg: OutboundMessage): Result[void, string] {.gcsafe, raises: [].} =
        try:
          ctx.runtime.globalOutbox.putNoWait(msg)
          ok()
        except AsyncQueueFullError:
          err("Google Chat: outbox full, /continue reply dropped")
      drainGoogleChatEvents(ctx.adapters.gchat, ctx.runtime.sm, fallback,
                            enqueueChatReply, log) > 0,
    drainIrc = proc(): bool =
      if ctx.env.irc.host.len == 0:
        return false
      let enqueueIrcReply = proc(msg: OutboundMessage): Result[void, string] {.gcsafe, raises: [].} =
        try:
          ctx.runtime.globalOutbox.putNoWait(msg)
          ok()
        except AsyncQueueFullError:
          err("IRC: outbox full, /continue reply dropped")
      drainIrcEvents(ctx.adapters.irc, ctx.runtime.sm, fallback, enqueueIrcReply, log) > 0,
    drainNtfy = proc(): bool =
      if ctx.env.ntfy.topic.len == 0:
        return false
      let enqueueNtfyReply = proc(msg: OutboundMessage): Result[void, string] {.gcsafe, raises: [].} =
        try:
          ctx.runtime.globalOutbox.putNoWait(msg)
          ok()
        except AsyncQueueFullError:
          err("ntfy: outbox full, /continue reply dropped")
      drainNtfyEvents(ctx.adapters.ntfy, ctx.runtime.sm, fallback, enqueueNtfyReply, log) > 0,
    drainBlueBubbles = proc(): bool =
      if ctx.env.blueBubbles.url.len == 0:
        return false
      let enqueueBlueReply = proc(msg: OutboundMessage): Result[void, string] {.gcsafe, raises: [].} =
        try:
          ctx.runtime.globalOutbox.putNoWait(msg)
          ok()
        except AsyncQueueFullError:
          err("BlueBubbles: outbox full, local reply dropped")
      drainBlueBubblesEvents(ctx.adapters.blueBubbles, ctx.runtime.sm, fallback, enqueueBlueReply, log) > 0,
    drainSimplex = proc(): bool =
      if ctx.env.simplexUrl.len == 0:
        return false
      let enqueueSimplexReply = proc(msg: OutboundMessage): Result[void, string] {.gcsafe, raises: [].} =
        try:
          ctx.runtime.globalOutbox.putNoWait(msg)
          ok()
        except AsyncQueueFullError:
          err("SimpleX: outbox full, local reply dropped")
      drainSimplexEvents(ctx.adapters.simplex, ctx.runtime.sm, fallback, enqueueSimplexReply, log) > 0,
    drainSms = proc(): bool =
      if ctx.env.twilioAuthToken.len == 0 or ctx.env.twilioWebhookUrl.len == 0:
        return false
      let enqueueSmsReply = proc(msg: OutboundMessage): Result[void, string] {.gcsafe, raises: [].} =
        try:
          ctx.runtime.globalOutbox.putNoWait(msg)
          ok()
        except AsyncQueueFullError:
          err("SMS: outbox full, local reply dropped")
      drainSmsEvents(ctx.adapters.sms, ctx.runtime.sm, fallback, enqueueSmsReply, log) > 0,
    drainMatrix = proc(): bool =
      let count = drainMatrixGateway(
        ctx.env.matrixConfigured,
        proc(): (bool, InboundMessage) =
          var (hasEvent, event) = ctx.adapters.mx.tryRecvEvent()
          while hasEvent:
            if event.content.strip.len > 0 or event.mediaUrl.len > 0:
              ## The generic gateway fallback does not dispatch `/continue`;
              ## do not admit link commands here until a Matrix command
              ## runtime exists.
              let auth = authorizeInbound(
                ctx.runtime.sm, ctx.adapters.mx.resolver.identityGate(),
                ckMatrix, event.roomId, event.content, ilsNone)
              if not auth.allowed:
                log.warn("matrix: unauthorized message from " &
                         (if auth.identified: $auth.userId else: "unidentified sender"))
                (hasEvent, event) = ctx.adapters.mx.tryRecvEvent()
                continue
              return (true, InboundMessage(
                userId: auth.userId,
                channel: ckMatrix,
                channelId: event.eventId,
                messageId: event.eventId,
                text: event.content,
                mediaUrl: event.mediaUrl,
              ))
            (hasEvent, event) = ctx.adapters.mx.tryRecvEvent()
          (false, InboundMessage()),
        fallback,
        log
      )
      count > 0,
    drainTelegram = proc(): bool =
      if ctx.env.telegramToken.len == 0 and ctx.adapters.tgBots.slots.len == 0:
        return true
      let services =
        buildDaemonSessionServices(ctx, cfg, memory, log) |>->
        withTypingFn(telegramTypingFn(ctx, log))
      result = true
      if ctx.env.telegramToken.len > 0:
        discard drainTelegramEvents(ctx.runtime, ctx.adapters.tg, ctx.runtime.tgPoll,
          proc(msg: var InboundMessage) {.gcsafe.} =
            noteInbound(ctx.adapters.tgBots, msg, ""),
          outboundPorts, services, memory, ctx.services.modelCatalogLoader, log)
      for i in 0 ..< ctx.adapters.tgBots.slots.len:
        let name = ctx.adapters.tgBots.slots[i].name
        discard drainTelegramEvents(ctx.runtime, ctx.adapters.tgBots.slots[i].adapter,
          ctx.adapters.tgBots.slots[i].poll,
          proc(msg: var InboundMessage) {.gcsafe.} =
            noteInbound(ctx.adapters.tgBots, msg, name),
          outboundPorts, services, memory, ctx.services.modelCatalogLoader, log),
    drainWhatsApp = proc(): bool =
      drainWhatsAppGateway(ctx.env.whatsappAccessToken.len > 0, proc(): bool =
        whatsapp_runtime.drainWhatsAppEvents(
          ctx.adapters.wa, ctx.env.whatsappPhoneNumberId, ctx.runtime.sm, cmdEnv,
          ctx.runtime.msgSeq, fallback, log,
          pickNumber = proc(number: string): (ptr WhatsAppAdapter, string) {.gcsafe.} =
            botForNumber(addr ctx.adapters.waBots, addr ctx.adapters.wa, number),
          noteInbound = proc(userId: UserId; bot: string) {.gcsafe.} =
            noteInbound(ctx.adapters.waBots, userId, bot),
          downNotify = proc(detail, device: string) {.gcsafe.} =
            let operator = UserId(ctx.env.operatorUserId)
            if $operator == "":
              return
            var text = "WhatsApp (GOWA) caiu: " & detail & "\n"
            if detail.startsWith("device.logged_out"):
              let code = ctx.adapters.wa.requestPairingCode(device)
              if code.isOk:
                text.add "Código de pareamento: " & code.get() & "\n" &
                  "No celular: Configurações > Aparelhos conectados > " &
                  "Conectar aparelho > Conectar com número de telefone.\n"
              else:
                text.add "Pareie de novo: donkey ctl whatsapp pair <telefone>\n"
            text.add "Estado: donkey ctl whatsapp status"
            let ports = buildRuntimeOutboundPorts(ctx.adapters)
            if ctx.env.telegramToken.len > 0:
              discard ports.telegram.send(OutboundMessage(
                userId: operator, channel: ckTelegram, text: text))
            elif ctx.env.discordToken.len > 0:
              discard ports.discord.send(OutboundMessage(
                userId: operator, channel: ckDiscord, text: text))
            elif ctx.adapters.signal.account.len > 0:
              discard ports.signal.send(OutboundMessage(
                userId: operator, channel: ckSignal, text: text)))
        true
      ),
    drainEmail = proc(): bool =
      if ctx.adapters.em.imapHost.len == 0:
        return false
      if ctx.runtime.emailPoll != nil:
        let finished = ctx.runtime.emailPoll.takeFinished()
        if finished.isNone:
          return false
        let polled = finished.get
        if polled.isErr:
          log.warn("email poll: " & polled.error)
          return false
        for msg in ctx.adapters.em.resolvePolled(polled.value):
          fallback(msg)
        return polled.value.len > 0
      let now = nowMs()
      if now - ctx.runtime.lastEmailPollMs < EmailPollIntervalMs:
        return false
      ctx.runtime.lastEmailPollMs = now
      ctx.runtime.emailPoll = runOffLoop(pollEmail, ctx.adapters.em.inbox)
      false,
    drainSignal = proc(): bool =
      if ctx.adapters.signal.account.len == 0:
        return false
      if ctx.runtime.signalPoll != nil:
        let finished = ctx.runtime.signalPoll.takeFinished()
        if finished.isNone:
          return false
        let polled = finished.get
        if polled.isErr:
          log.warn("signal poll: " & polled.error)
          return false
        for msg in ctx.adapters.signal.resolvePolled(polled.value):
          fallback(msg)
        return polled.value.len > 0
      let now = nowMs()
      if now - ctx.runtime.lastSignalPollMs < SignalPollIntervalMs:
        return false
      ctx.runtime.lastSignalPollMs = now
      ctx.runtime.signalPoll = runOffLoop(pollSignal, ctx.adapters.signal.sockPath)
      false,
  )

proc withOutboxDrain(ctx: DaemonContext;
                     log: Logger;
                     tick: DaemonTickResult): DaemonTickResult =
  result = tick
  drainGlobalOutbox(ctx.runtime, ctx.adapters, log)

proc withGatewayDrain(drainer: GatewayDrainer;
                      tick: DaemonTickResult): DaemonTickResult =
  result = tick
  drainGatewayEvents(drainer)
  result.ok = true  # Always ok, gateways drained

proc withReminderCheck(ctx: DaemonContext;
                       memory: MdFileAdapter;
                       log: Logger;
                       tick: DaemonTickResult): DaemonTickResult =
  result = tick
  if not result.ok:
    return
  publishDueReminders(ctx.runtime, memory, log)
  result.remindersChecked = true

proc runDaemonTick(ctx: DaemonContext;
                   drainer: GatewayDrainer;
                   memory: MdFileAdapter;
                   log: Logger): DaemonTickResult =
  setActiveSessions(ctx.runtime.sm.entries.len)
  result =
    DaemonTickResult(ok: true, remindersChecked: false) |>->
    withOutboxDrain(ctx, log) |>->
    withGatewayDrain(drainer) |>->
    withReminderCheck(ctx, memory, log)

proc runDaemonLoop(ctx: DaemonContext;
                   drainer: GatewayDrainer;
                   memory: MdFileAdapter;
                   log: Logger): DaemonLoopResult =
  if ctx.runtime.stateStore != nil:
    let compactError = ctx.runtime.stateStore.tryCompactError()
    if compactError.isSome:
      log.warn("ledger compaction: " & compactError.get())
  let tick = runDaemonTick(ctx, drainer, memory, log)
  DaemonLoopResult(
    sleepMs: if tick.ok: 100 else: 500,
  )

var gShutdownRequested {.volatile.}: bool

proc handleShutdownSignal(sig: cint) {.noconv.} =
  gShutdownRequested = true

proc startDaemon(cfg: DonkeyConfig; log: Logger) {.async: (raises: [Exception]).} =
  ## Async daemon: Telegram (pollTimeout=0) + Discord (gateway thread) + WeCom (webhook thread).
  ## Loop: drain globalOutbox → drain Discord → drain WeCom → poll Telegram → sleepAsync(100ms)
  if cfg.invalidDmPolicy.len > 0:
    log.error("invalid dm_policy: " & cfg.invalidDmPolicy &
              " (use open|pairing|allowlist)")
    quit(1)
  log.info("daemon starting — Telegram + Discord + WeCom")
  gShutdownRequested = false
  when defined(posix):
    posix.signal(posix.SIGTERM, handleShutdownSignal)
    posix.signal(posix.SIGINT, handleShutdownSignal)
  initMetrics(startedAtMs = epochMs(), version = AppVersion)
  startOptionalMetricsServer(cfg.env, log)

  ## One daemon per state directory. A lease left by a dead process is taken
  ## over; a live one stops this startup before any store is opened.
  var daemonLease = acquireDaemonLease(cfg.home / "state").valueOr:
    stderr.writeLine "Security Error: " & error
    quit(1)
  defer: releaseDaemonLease(daemonLease)

  let bootstrap = loadDaemonBootstrap(cfg, log)
  let memory = bootstrap.memory
  let ctx = bootstrap.ctx
  ## A server may ask to run the person's model during their tool call
  ## (sampling, E5.1-E5.3): set before the listing, whose `initialize` offers
  ## the capability.
  let samplingDeps = SamplingDeps(
    outbox: ctx.runtime.globalOutbox,
    completeFor: proc(userId: UserId): AsyncCompleteFn {.gcsafe.} =
      buildAsyncCompleteFn(
        applyProviderDefaults(memory.loadContext(userId).preferencesMd,
          normalizeProviderDefaults(cfg.defaultProvider, cfg.defaultModel)),
        buildProviderBundle),
    budget: new(SamplingBudget),
    dailyTokenCap: envPositiveInt(cfg.env, "DONKEY_MCP_SAMPLING_DAILY_TOKENS", 50_000),
    maxTokensCap: envPositiveInt(cfg.env, "DONKEY_MCP_SAMPLING_MAX_TOKENS", 4_096),
    log: log.child("sampling"))
  for client in ctx.services.mcpStdio:
    client.onServerRequest = samplingHandler(mcpServerName(client.command, client.args),
      serverIdentity(client.command, client.args), samplingDeps)
  ## MCP servers over stdio run on the loop (E5.0): their tools are listed
  ## here, before any session is built from the catalog.
  ## All at once: a slow server delays only itself.
  var listings: seq[Future[Result[seq[ToolSchema], string]]]
  var labels: seq[string]
  for client in ctx.services.mcpStdio:
    listings.add client.listToolsAsync()
    labels.add client.command & " " & client.args.join(" ")
  for client in ctx.services.mcpHttp:
    listings.add client.listToolsAsync()
    labels.add client.url
  await allFutures(listings)
  for i in 0 ..< listings.len:
    let listed = listings[i].read()
    if listed.isErr:
      log.warn("mcp: " & labels[i] & ": " & listed.error)
      continue
    for s in listed.get:
      ctx.services.tools.add(ToolDescription(
        name: s.name, description: s.description,
        schemaJson: if s.inputSchema != nil: $s.inputSchema else: ""))
  ## The API bridge must exist before the gateway accepts a turn and before
  ## the outbox drainer can route `api:` replies.
  ctx.runtime.apiChatBridge = newChatBridge(apiChatNowMs, apiChatNap)
  configureEditorFiles(newEditorFileRequests())   ## E10.5, before the gateway answers
  configurePersonSecrets(personSecrets(cfg.home))  ## E11: each person's GitHub token
  if cfg.githubPolicyError.len > 0:
    log.error("[github] policy not read, every write will ask: " & cfg.githubPolicyError)
  if cfg.a2aAgentsError.len > 0:
    log.error("[a2a] not read, no agent can be delegated to: " & cfg.a2aAgentsError)
  let editors = newEditorRegistry(newFsAdapter(), cfg.home / "state" / "editors.json",
                                  editorRandom, apiChatNowMs)
  if editors.isErr:
    log.error("editors disabled: " & editors.error)
  else:
    ctx.runtime.editors = editors.get
  if ctx.runtime.stateStore != nil:
    let ledgerErr = ctx.runtime.stateStore.ledgerLastCompactError()
    if ledgerErr.len > 0:
      log.warn("ledger compaction at startup: " & ledgerErr)
    ## Deliveries left pending by the previous process can never finish.
    let reconciled = ctx.runtime.stateStore.reconcileInterruptedDeliveries()
    if reconciled.isErr:
      log.warn("delivery ledger reconciliation: " & reconciled.error)
    elif reconciled.get() > 0:
      log.warn("delivery ledger: " & $reconciled.get() &
               " interrupted deliveries marked failed")
  ## DM authorization is configured once, before any drainer/actor can consume
  ## an inbound message. Service builders stay side-effect free.
  let access = accessPortOf(memory)
  ctx.runtime.sm.configureDmPolicy(
    cfg.dmPolicy,
    proc(userId: UserId): bool {.gcsafe.} = access.dmAllowed(userId))
  ctx.runtime.sm.configureGroupGate(GroupGate(
    allowedChats: parseChatIdList(cfg.env.get(EnvTelegramAllowedGroups))))
  let pairingStore = newPairingStore(cfg.home / "state" / "pairings.json")
  ctx.runtime.sm.pairingRequest =
    proc(kind: ChannelKind; rawId: string): Result[void, string] {.gcsafe.} =
      let res = pairingStore.requestPairing(kind, rawId)
      if res.isErr:
        log.warn("pairing request rejected for " & $kind & " " & rawId &
                 ": " & res.error)
        return err(res.error)
      log.info("pairing request created for " & $kind & " " & rawId &
               " (approve with ctl pair list/approve)")
      ok()
  ctx.runtime.sm.setRegistryErrorHook(
    proc(error: string) {.gcsafe, raises: [].} =
      log.warn("session registry: " & error))
  let restoredSessions = ctx.runtime.sm.restoreSessions()
  if restoredSessions.isErr:
    log.warn("session registry restore: " & restoredSessions.error)
  elif restoredSessions.value > 0:
    log.info("restored " & $restoredSessions.value & " sessions from registry")
  activateDaemonBootstrap(ctx, cfg, memory, log)
  ## E20.6: aprovação tardia (o turno já seguiu) volta como mensagem nova à
  ## agente, que refaz o passo com as checagens de hoje.
  let hookCtx = addr ctx
  let hookCfg = addr cfg
  let hookMemory = addr memory
  setLateApprovalHook(proc(userId: UserId; channel: ChannelKind; text: string) {.gcsafe.} =
    let synthetic = InboundMessage(userId: userId, channel: channel, text: text)
    handleDaemonSessionFallback(hookCtx[].runtime, synthetic,
      buildDaemonSessionServices(hookCtx[], hookCfg[], hookMemory[], log)))
  let sessionServices = buildDaemonSessionServices(ctx, cfg, memory, log)
  ## `[[bots]]` entries left out, and why (domain/bots_pure).
  for problem in cfg.botProblems & ctx.adapters.tgBotProblems &
                 ctx.adapters.dcBotProblems & ctx.adapters.waBotProblems &
                 ctx.adapters.teamsBotProblems:
    log.warn("[[bots]] " & problem)
  ## Turns the previous process died in: replayed when nothing they did
  ## could be repeated, otherwise the user is told. The replays and notices
  ## wait in the queues until the loop and the channels are up.
  let resumed = resumeInterruptedTurns(ctx.runtime.sm, sessionServices,
                                       ctx.runtime.msgSeq, epochMs())
  if resumed.replayed + resumed.notified + resumed.dropped + resumed.deferred > 0:
    log.warn("interrupted turns: " & $resumed.replayed & " replayed, " &
             $resumed.notified & " notified, " & $resumed.dropped & " dropped, " &
             $resumed.deferred & " deferred")
  let drainer = buildDaemonGatewayDrainer(ctx, cfg, memory, log)

  ## Heartbeat: periodic maintenance (reminders go out on the daemon tick)
  var hbReg = newHeartbeatRegistry()
  ## E20.6: lembrete único das aprovações paradas (3h; o pedido vive 24h).
  hbReg.registerTask("approval-reminders", proc() {.gcsafe.} =
    discard remindDueApprovals(currentApprovalService(),
                               ctx.runtime.globalOutbox, epochMs()))
  ## E22.2: o relógio da proatividade avalia a janela de cada pessoa a
  ## cada volta (os disparos são dos E23/E24; aqui só o estado anda).
  block:
    ## E23.1: o relógio recebe os agendamentos da instância (para os
    ## lembretes de amanhã) e entrega pelo outbox global.
    let schedPort = newScheduleStoreRef(cfg.home / "state").toSchedulePort()
    let fluidDecider = buildFluidDecider(memory.toRuntimePort(),
                                         buildProviderBundle,
                                         cfg.env.get("DONKEY_PROACTIVE_MODEL").strip,
                                         envFloatValue(cfg.env, "DONKEY_PROACTIVE_COST_PER_1M_USD", 2.0),
                                         normalizeProviderDefaults(cfg.defaultProvider, cfg.defaultModel))
    let proactiveCostCap = envFloatValue(cfg.env, "DONKEY_PROACTIVE_COST_CAP_USD",
                                       DefaultCostCapUsd)
    let proactiveSend = proc(userId: UserId; text: string):
        Result[void, string] {.gcsafe, raises: [].} =
      try:
        let ch = ctx.runtime.sm.latestChannel(userId).get(ckCli)
        ctx.runtime.globalOutbox.putNoWait(OutboundMessage(
          userId: userId, channel: ch, text: text))
        ok()
      except CatchableError as e:
        err(e.msg)
    hbReg.registerTask("proactive", proc() {.gcsafe.} =
      let schedules = schedPort.all().valueOr(@[])
      discard evaluateProactive(newFsAdapter(), memory.toRuntimePort(), cfg.paddocks,
                                cfg.proactiveEnabled, cfg.proactiveUtcOffsetMin,
                                epochMs(), schedules = schedules,
                                send = proactiveSend,
                                approvals = currentApprovalStore(),
                                fluidDecider = fluidDecider,
                                costCapUsd = proactiveCostCap,
                                log = log.child("proactive")))
  if ctx.services.browserRuntime != nil:
    let browserRuntime = ctx.services.browserRuntime
    ## Independent of DONKEY_HEARTBEAT_CRON: idle browsers must be reaped
    ## within a bounded time even if the main heartbeat runs daily.
    startPeriodicTask(proc() {.gcsafe.} = browserRuntime.evictIdle(),
                      intervalSec = 60, name = "browser-idle")
  block:
    ## Off unless the operator sets a number of days.
    let days = retentionDays(cfg.env.get(AttachmentRetentionEnv))
    if days > 0:
      let paddocksDir = cfg.paddocks
      startPeriodicTask(proc() {.gcsafe.} =
        let removed = pruneAttachments(newFsAdapter(), paddocksDir,
                                       getTime().toUnix(), days,
                                       newLogger("attachments"))
        if removed > 0:
          newLogger("attachments").info("retention: removed " & $removed &
                                        " attachments older than " & $days & " days"),
        intervalSec = 3600, name = "attachment-retention")
      log.info("attachment retention: " & $days & " days")
  block:
    ## Session transcripts: off unless the operator sets a number of days
    ## (E36.2). pruneSessions keeps each person's newest session, always.
    let sessionDays = sessionRetentionDays(cfg.env)
    if sessionDays > 0:
      let paddocksDir = cfg.paddocks
      startPeriodicTask(proc() {.gcsafe.} =
        let removed = pruneAllSessions(newFsAdapter(), paddocksDir,
                                       getTime().toUnix(), sessionDays,
                                       newLogger("sessions"))
        if removed > 0:
          newLogger("sessions").info("retention: removed " & $removed &
                                     " sessions older than " & $sessionDays & " days"),
        intervalSec = 3600, name = "session-retention")
      log.info("session retention: " & $sessionDays & " days")
  if ctx.runtime.stateStore != nil:
    let compactionSec = ctx.runtime.stateStore.ledgerCompactIntervalSec()
    if compactionSec > 0:
      ## Off the loop on the blocking executor, one at a time; failures
      ## reach the loop through `tryCompactError`.
      let runtime = ctx.runtime
      startPeriodicTask(proc() {.gcsafe.} =
        if runtime.ledgerCompaction == nil or runtime.ledgerCompaction.finished:
          runtime.ledgerCompaction = runOffLoop(compactLedgerJob,
            LedgerCompactionJob(store: addr runtime.stateStore, force: true))
        else:
          ## A compaction longer than the whole interval is stuck or the
          ## ledger is huge: say so instead of skipping in silence.
          newLogger("ledger").warn("ledger compaction still running after a " &
                                   "full interval; this tick is skipped"),
        intervalSec = max(1, compactionSec.int), name = "ledger-compaction")
  let heartbeatOutboxFn: HeartbeatOutboxFn = proc(userId, channel, taskPayload: string) {.gcsafe.} =
    let uid = UserId(userId)
    let ck =
      if channel.len > 0:
        parseEnum[ChannelKind](channel, ckTelegram)
      else:
        ctx.runtime.sm.latestChannel(uid).get(ckTelegram)
    ensureSessionTask(
      ctx.runtime.sm,
      InboundMessage(
        userId: uid,
        channelId: "",
        callbackId: "",
        text: "",
        mediaUrl: "",
        channel: ck,
      ),
      sessionServices,
      ctx.runtime.msgSeq,
      tkHeartbeat,
      taskPayload,
    )
  hbReg.registerTask("heartbeat", proc() {.gcsafe.} =
    deliverHeartbeats(newFsAdapter(), cfg.paddocks, heartbeatOutboxFn))
  ## O glibc não devolve ao kernel as páginas que o alocador liberou: sem o
  ## trim o processo fica no tamanho do pico. Uma chamada por tick.
  hbReg.registerAllocatorTrimTask(trimHeap)
  let hbCronExpr = cfg.env.get("DONKEY_HEARTBEAT_CRON").strip()
  if hbCronExpr.len > 0:
    let hbCronStart = startHeartbeatCron(hbReg, hbCronExpr)
    if hbCronStart.isErr:
      log.error("heartbeat cron: " & hbCronStart.error)
      quit(1)
    log.info("heartbeat cron: " & hbCronExpr)
  else:
    let hbIntervalStr = cfg.env.get("DONKEY_HEARTBEAT_SEC")
    let hbInterval = if hbIntervalStr.len > 0:
      try: parseInt(hbIntervalStr) except ValueError: 60
    else: 60
    startHeartbeat(hbReg, intervalSec = hbInterval)
    log.info("heartbeat: every " & $hbInterval & "s")

  ## Scheduler (automação US-006): a dedicated periodic task, never the
  ## heartbeat registry — DONKEY_HEARTBEAT_CRON cannot silence
  ## DONKEY_SCHEDULES_TICK_SEC. Off by default. The store lives in the same
  ## state dir as the runtime store.
  var schedulerTask: SchedulerTask
  block:
    let envLookup: EnvLookup = proc(name: string): string {.
        gcsafe, raises: [], noSideEffect.} = cfg.env.get(name)
    let schedulesCfg = parseSchedulerConfig(envLookup)
    for warning in schedulesCfg.warnings:
      log.warn("scheduler config: " & warning)
    if not schedulesCfg.enabled:
      log.info("scheduler: disabled (DONKEY_SCHEDULES_ENABLED=0)")
    else:
      let scheduleStore = newScheduleStoreRef(cfg.home / "state")
      let loadSchedules: ScheduleSnapshotLoader =
        proc(): Result[seq[ScheduleSnapshot], string] {.
            gcsafe, raises: [].} =
          let records = scheduleStore.loadAllRecords()
          if records.isErr:
            return err(records.error)
          var snapshot: seq[ScheduleSnapshot]
          for record in records.get():
            snapshot.add(ScheduleSnapshot(
              spec: record.spec,
              loadWarning: record.loadWarning,
            ))
          ok(snapshot)
      schedulerTask = startSchedulerTask(
        scheduleStore.scheduleStorePort,
        loadSchedules,
        scheduleEnqueueFn(addr ctx.runtime.sm, sessionServices,
                          addr ctx.runtime.msgSeq),
        schedulesCfg,
        epochMs,
        log.child("scheduler"),
      )

  ## One-time startup: recover messages received while bot was offline.
  block:
    let completeBuilder = makeCompleteBuilder()
    let modelCatalogLoader = ctx.services.modelCatalogLoader
    let outboundPorts = buildRuntimeOutboundPorts(ctx.adapters)
    discord_runtime.checkDiscordOfflineMessages(
      ctx.runtime.sm, ctx.adapters.dc, ctx.env.discordToken, ctx.runtime.presentationState,
      newChannelRuntimeEnv(memory, completeBuilder, modelCatalogLoader,
                           ctx.services.tools.len + nativeSessionTools().len,
                           ctx.services.toolClients.len,
                           ctx.runtime.daemonStartMs, skillRegistry(cfg.env),
                           editorCommandFn(ctx.runtime.editors), githubCommandFn(cfg.home), secretCommandFn(cfg.home)),
      ctx.runtime.msgSeq, log,
      proc(msg: InboundMessage) {.gcsafe.} =
        stageReaction(ctx.runtime.presentationState, outboundPorts, msg),
      proc(msg: InboundMessage) {.gcsafe.} =
        completeReaction(ctx.runtime.presentationState, outboundPorts, msg.channel, msg.userId,
          msg.channelId, statusMessageId(msg), false),
      proc(msg: InboundMessage) {.gcsafe.} =
        handleGatewayFallback(ctx, cfg, memory, msg, log))

  log.info("polling for messages…")
  try:
    while not gShutdownRequested:
      let loopResult = runDaemonLoop(ctx, drainer, memory, log)
      await sleepAsync(ctimer.milliseconds(loopResult.sleepMs.int64))
  finally:
    log.info("daemon shutdown: stopping background workers")
    stopSchedulerTask(schedulerTask)
    if ctx.runtime.ledgerCompaction != nil and not ctx.runtime.ledgerCompaction.finished:
      ## The job writes through a pointer to the store: let it finish.
      discard await ctx.runtime.ledgerCompaction
    stopSlackSocketMode()
    stopMattermostSocket()
    stopIrc()
    stopNtfy()
    stopSimplex()
    stopBlueBubbles()
    discord.stopGateway()
    stopDiscordProcess()
    stopQQOfficialGateway()
    stopWebhookReceiver()
    ## LINE events were acked with 200 when queued, so LINE will not redeliver
    ## them: drain them before the actors are cancelled.
    if ctx.env.lineChannelAccessToken.len > 0:
      discard drainer.drainLine()
      ## The event was acked with 200 and is now being processed; give the
      ## admitted turn the same bounded chance Slack gets before the actors are
      ## cancelled.
      await sleepAsync(ctimer.milliseconds(500))
    ## Teams activities were answered 200 when queued: the same holds.
    if drainer.drainTeams():
      await sleepAsync(ctimer.milliseconds(500))
    ## So were SMS messages and Google Chat events.
    let smsDrained = drainer.drainSms()          ## both run: no short circuit
    let chatDrained = drainer.drainGoogleChat()
    if smsDrained or chatDrained:
      await sleepAsync(ctimer.milliseconds(500))
    ## Stop ingress first, then let already-admitted turns publish their replies.
    ## Connections accepted before the stop may have enqueued Feishu events;
    ## consume them once before exiting. Slack envelopes were already acked
    ## when queued, so give admitted turns a bounded chance to finish before
    ## cancelling actors and children.
    discard drainer.drainSlack()
    let slackInbound = ctx.env.slackBotToken.len > 0 and
      (ctx.env.slackSigningSecret.len > 0 or ctx.env.slackAppToken.len > 0)
    if slackInbound:
      await sleepAsync(ctimer.milliseconds(2000))
    drainGlobalOutbox(ctx.runtime, ctx.adapters, log)
    discard drainer.drainFeishu()
    await sleepAsync(ctimer.milliseconds(500))
    drainGlobalOutbox(ctx.runtime, ctx.adapters, log)
    let actorStop = ctx.runtime.sm.cancelAllActors()
    let actorsStopped = await withTimeout(
      actorStop, ctimer.milliseconds(2_000))
    if not actorsStopped:
      log.warn("daemon shutdown: actor stop deadline elapsed")
    if ctx.services.screenServer != nil:
      let screenStopped = await withTimeout(
        stopScreenServer(ctx.services.screenServer), ctimer.milliseconds(2_000))
      if not screenStopped:
        log.warn("daemon shutdown: screen stop deadline elapsed")
    if ctx.services.browserRuntime != nil:
      let browserStopped = await withTimeout(
        ctx.services.browserRuntime.stop(), ctimer.milliseconds(2_000))
      if not browserStopped:
        log.warn("daemon shutdown: browser stop deadline elapsed")
    drainGlobalOutbox(ctx.runtime, ctx.adapters, log)
    if ctx.runtime.stateStore != nil:
      discard ctx.runtime.stateStore.flushSessions()

# ── main ───────────────────────────────────────────────────────────────────────

proc main =
  var configPath = ""
  var args: seq[string] = @[]
  var logsFollow = false
  var logsCat    = false
  var devMode    = false
  var configPathPending = false

  for kind, key, val in getopt():
    case kind
    of cmdLongOption:
      case key
      of "version": printVersion(); quit(0)
      of "help":    printHelp();    quit(0)
      of "config":
        if val.len > 0:
          configPath = val
          configPathPending = false
        else:
          configPathPending = true
      of "cat":     logsCat    = true
      of "dev-mode": devMode   = true
      else:
        ## The command's own option (`ctl traces --since 7d`): back into its
        ## arguments, in order; it was dropped before.
        args.add passThroughOption(key, val)
    of cmdShortOption:
      case key
      of "v": printVersion(); quit(0)
      of "h": printHelp();    quit(0)
      of "f": logsFollow = true
      else: discard
    of cmdArgument:
      if configPathPending:
        configPath = key
        configPathPending = false
      else:
        args.add key
    of cmdEnd:
      break

  if args.len >= 3 and args[0] == SandboxExecCommand:
    quit(runSandboxWorker(newProcessAdapter(), args[1], args[2]))

  # E26.1 (C4): o despachante — o único processo com o runtime de
  # containers. O daemon fala com ele pelo socket Unix.
  if args.len >= 2 and args[0] == DispatchCommand:
    let runtimeCmd =
      if args.len >= 3 and args[1].strip.len > 0: args[1]
      else: "docker"
    quit(serveDispatchLoop(dispatchSocketPath(readEnvironment()), runtimeCmd))

  # The editor's side (E10.1) needs no config, and stdout is its protocol.
  if args.len >= 1 and args[0] == "acp":
    quit(runAcp(readEnvironment(), args[1 .. ^1]))

  # setup doesn't need config — handle it early
  if args.len >= 1 and args[0] == "setup":
    let env = readEnvironment()
    runSetupWizard(newFsAdapter(), resolveHome(env), env)
    quit(0)

  if configPath.len == 0:
    configPath = getConfigDir() / ConfigDirName / ConfigFileName

  let home = resolveHome(readEnvironment())

  ## Load .env file if present — checks {home}/donkey.env then ~/.config/donkey/donkey.env
  discard loadDonkeyEnv(home)

  ## From here on the environment is read once: `cfg.env` is the snapshot
  ## taken after donkey.env (and, below, the vault) filled it in.
  var cfg = loadConfig(configPath, readEnvironment())
  ## Decrypting the vault must not block administrative commands that do not
  ## consume its variables (service stop/logs, secret recovery, user/pairing).
  let needsVault =
    args.len == 0 or
    args[0] in ["start", "about", "doctor"] or
    (args[0] == "ctl" and args.len >= 2 and
     (args[1] in ["provider", "memory"] or
      (args[1] == "skill" and args.len >= 3 and
       args[2] in ["install", "update", "search"])))
  if needsVault:
    let vaultApplied = newSecretVault(cfg.home).applyToEnv()
    if vaultApplied.isErr:
      stderr.writeLine "Security Error: " & vaultApplied.error
      quit(1)
    if vaultApplied.get() > 0:
      ## Reload env-backed policies (dm_policy, allowlist, ...) after the
      ## vault populated variables that were absent from donkey.env.
      cfg = loadConfig(configPath, readEnvironment())
  ## E12.3: a channel run as its own process. The daemon started it, with
  ## its environment (the vault already applied), and stdout is its wire.
  if args.len >= 2 and args[0] == "channel-worker":
    let workerLog = newLogger(AppSlug & "." & args[1])
    ## Quiet: the other channels' "not set" lines are the daemon's to say.
    let env = loadDaemonEnv(cfg, newLogger(AppSlug, lvlError))
    case args[1]
    of "irc":
      if env.ircProblem.len > 0 or env.irc.host.len == 0:
        workerLog.error("irc: " & (if env.ircProblem.len > 0: env.ircProblem else: "IRC_SERVER not set"))
        quit(1)
      quit(runIrcWorker(env.irc, workerLog))
    of "discord":
      ## The same gateways the daemon would start: the default bot and the
      ## `[[bots]]` on Discord.
      var gateways: seq[(string, string)]
      if env.discordToken.len > 0: gateways.add (env.discordToken, "")
      let (bots, _) = buildDiscordBots(cfg.bots, cfg.env, newDiscordAdapter(env.discordToken, ""))
      for slot in bots.slots: gateways.add (slot.adapter.token, slot.name)
      quit(runDiscordWorker(gateways, workerLog))
    of "mattermost":
      quit(runMattermostWorker(env.mattermostUrl, env.mattermostToken,
                               mattermostSocketHttp, workerLog))
    else:
      stderr.writeLine "channel-worker: " & args[1] & " cannot run as its own process"
      quit(2)
  ## Provider keys and the presence checks of /about and /doctor read the
  ## snapshot installed here, on the loop thread that uses them.
  useCredentials(cfg.env)
  ## The OpenCode gateway id lives next to the state; the app layer resolves it
  ## through this injected adapter (app and ports never import adapters).
  useOpenCodeSessionResolver(opencodeSessionIdAt)
  useA2aAgents(cfg.a2aAgents)   ## E13.4: whom delegate_to_agent may call
  ## Native tools that await I/O (github, git_inspect) run it on the
  ## blocking executor through these, never on the loop.
  useOffLoopIo(OffLoopIo(httpGet: offLoopHttpGet, httpPost: offLoopHttpPost,
                         httpPatch: offLoopHttpPatch,
                         processRun: offLoopProcessRun, webTool: offLoopWebTool,
                         speechTool: offLoopSpeechTool))
  configureApprovalServiceFromEnv(
    newApprovalStore(cfg.home / "state" / "approvals.json").toApprovalPort(), cfg.env,
    newStandingApprovals(cfg.home / "state" / StandingApprovalsFile).toStandingPort())
  ## E26.2/C4: com DONKEY_DISPATCH_SOCKET definida, o sandbox e o
  ## navegador rodam pelo despachante e o daemon não fala com o runtime.
  let dispatchSock = dispatchSocketPath(cfg.env)
  if dispatchSock.len > 0:
    configureDispatch(newDispatchClient(dispatchSock).toPort())
    ## E27.2/C2: com DONKEY_COMPUTER_IMAGE, cada pessoa trabalha no
    ## computador dela (persistente) em vez de um container descartável.
    let computerImage = cfg.env.get("DONKEY_COMPUTER_IMAGE").strip
    if computerImage.len > 0:
      configureComputers(newComputerRuntime(
        currentDispatchPort(),
        idleTimeoutMs = DefaultIdleTimeoutMs,
        maxRunning = envIntValue(cfg.env, "DONKEY_COMPUTER_MAX_RUNNING",
                                 DefaultMaxRunning),
        image = computerImage))
    newLogger(AppSlug).info("dispatch: sandbox and browser go through " &
                            dispatchSock)

  let sandboxPolicy = validateSandboxPolicy(cfg, devMode)
  if sandboxPolicy.isErr:
    stderr.writeLine sandboxPolicy.error
    stderr.writeLine "Use --dev-mode only for local development, or tighten the [sandbox] policy in donkey.toml"
    quit(1)
  let sandboxAvailability =
    if devMode:
      sandboxAvailabilityResult(newProcessAdapter(), newFsAdapter(), cfg)
    else:
      sandboxAvailabilityResult(
        newProcessAdapter(), newFsAdapter(), cfg,
        timeoutMs = StartupProbeTimeoutMs,
        attempts = StartupProbeAttempts,
        pause = proc(attempt: int) {.gcsafe, raises: [].} =
          try:
            stderr.writeLine("sandbox runtime did not answer; trying attempt " &
              $(attempt + 1) & " of " & $StartupProbeAttempts & " in " &
              $StartupProbePauseMs & " ms")
          except CatchableError:
            discard
          sleep(StartupProbePauseMs))
  if not devMode and sandboxAvailability.isErr:
    stderr.writeLine "Security Error: " & sandboxAvailability.error
    stderr.writeLine "Install the configured sandbox runtime, or switch to a supported [sandbox] mode before starting in production"
    quit(1)
  let paddockOwnership = validatePaddockOwnership(newFsAdapter(), cfg, devMode)
  if paddockOwnership.isErr:
    stderr.writeLine paddockOwnership.error
    stderr.writeLine "Fix ownership of the paddocks directory before starting in production"
    quit(1)

  ringInit()            ## enable log ring buffer before the first Logger is created
  initReliability()     ## enable circuit breaker and reliability tracking
  agentEventRingInit()  ## enable agent event ring buffer
  enableHumanLog()
  if isatty(stderr): enableColorLog()
  let log = newLogger(AppSlug)

  let registryPath = cfg.home / "tools.toml"
  let memory       = MdFileAdapter(paddocksDir: cfg.paddocks)

  # ── command registry ────────────────────────────────────────────────────────
  let cmdReg = newCommandRegistry()

  # Pre-bootstrap commands (no config needed)
  cmdReg.register(CommandEntry(
    name: "setup", minArgs: 1,
    handler: proc(a: seq[string]): int =
      runSetupWizard(newFsAdapter(), resolveHome(cfg.env), cfg.env); 0,
    context: ccNone, description: "Interactive first-run configuration wizard"))

  # Post-bootstrap commands
  cmdReg.register(CommandEntry(
    name: "ctl", minArgs: 2,
    handler: proc(a: seq[string]): int =
      dispatchCtl(cfg, memory, registryPath, a,
                  proc(preferencesMd: string): CompleteFn =
                    buildCompleteFn(preferencesMd, buildProviderBundle)),
    context: ccConfigLoaded, description: "Admin commands (user, skill, tool, memory, status)"))
  cmdReg.register(CommandEntry(
    name: "service", minArgs: 2,
    handler: proc(a: seq[string]): int =
      dispatchService(newProcessAdapter(), newFsAdapter(), a, logsFollow, cfg.env),
    context: ccNone, description: "Systemd --user service management"))
  cmdReg.register(CommandEntry(
    name: "tui", minArgs: 1,
    handler: proc(a: seq[string]): int =
      dispatchTui(cfg.home / SockFileName, cfg.env, cfg),
    context: ccConfigLoaded, description: "Open live TUI dashboard"))
  cmdReg.register(CommandEntry(
    name: "doctor", minArgs: 1,
    handler: proc(a: seq[string]): int =
      runDoctor(newProcessAdapter(), newFsAdapter(), cfg, devMode),
    context: ccConfigLoaded, description: "Run full runtime diagnostic"))
  cmdReg.register(CommandEntry(
    name: "about", minArgs: 1,
    handler: proc(a: seq[string]): int =
      echo buildDoctorSummary(cfg, devMode); 0,
    context: ccConfigLoaded, description: "Show concise runtime overview"))
  cmdReg.register(CommandEntry(
    name: "start", minArgs: 1,
    handler: proc(a: seq[string]): int =
      logDaemonStart(log, cfg)
      waitFor startDaemon(cfg, log)
      0,
    context: ccConfigLoaded, description: "Start the daemon"))

  # ── dispatch ────────────────────────────────────────────────────────────────
  if args.len >= 1:
    let exitCode = cmdReg.dispatch(args)
    if exitCode == 2: printHelp()
    quit(if exitCode < 0: 1 else: exitCode)

  # No command given → default to start daemon
  logDaemonStart(log, cfg)
  waitFor startDaemon(cfg, log)

when isMainModule:
  main()
