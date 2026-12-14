## donkey — AI agent system entry point.

import std/[json, options, os, parseopt, strutils, sysrand, tables, terminal, times]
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
when defined(withPostgres) or defined(withSqlite):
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


proc printVersion = echo versionText()

proc printHelp = echo cliHelpText()

# ── daemon ─────────────────────────────────────────────────────────────────────

const TelegramLongPollSec = 10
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

proc makeTgTypingFn(token, identityPath, apiBase: string;
                    settings: TelegramSettings; log: Logger): TypingFn =
  ## Returns a TypingFn that sends typing indicators to Telegram users.
  ## Uses its own TelegramAdapter instance (token + resolver shared via ref).
  let tg = new TelegramAdapter
  tg[] = newTelegramAdapter(token, identityPath, apiBase = apiBase,
                            settings = settings,
                            pollTimeout = 0)
  result = proc(userId: UserId; channel: ChannelKind) {.gcsafe, raises: [].} =
    if channel == ckTelegram:
      try:
        tg[].sendTyping(userId).isOkOr:
          log.warn("tg sendTyping failed for user=" & $userId & " reason=" & error)
      except CatchableError: discard

type DaemonToolBundle = object
  clients: seq[ToolRuntimePort]
  tools:   seq[ToolDescription]
  browserRuntime: BrowserExecutor
  browserCheckedProxy: CheckedProxy  ## E25.2: mantido vivo enquanto o daemon roda
  screenService:     ScreenService   ## E29.2: a tela do captcha/2FA (link, frames, entrada)
  mcpStdio: seq[McpClient]   ## listed asynchronously at startup (E5.0)
  mcpHttp:  seq[McpHttpClient]
  skills:   SkillClients     ## one client per skill, shared by sessions

type GlobalProviderBundle = object
  completeFn:    CompleteFn
  streamFactory: StreamFactory

type DaemonEnv = object
  telegramToken: string
  discordToken:  string
  discordGuildId: string
  wecomCorpId:   string
  wechatAppId:   string
  feishuAppId:   string
  slackBotToken: string
  slackAppToken: string
  dingTalkAppKey: string
  dingTalkAppSecret: string
  dingTalkRobotCode: string
  qqApiBase:     string
  qqOfficialAppId: string
  qqOfficialApiBase: string
  memory:        MdFileAdapter
  identityPath:  string
  wecomAgentId:  int
  whatsappAccessToken: string
  whatsappPhoneNumberId: string
  webhookPort: int
  webhookHost: string
  webhookTlsCert: string
  webhookTlsKey: string
  slackSigningSecret: string
  feishuVerificationToken: string
  feishuEncryptKey: string
  lineChannelSecret: string
  lineChannelAccessToken: string
  lineAllowedGroups: seq[string]
  lineAllowedUsers: seq[string]
  matrixWebhookToken: string
  whatsappVerifyToken: string
  whatsappAppSecret: string
  wecomCallbackToken: string
  wechatCallbackToken: string
  retiredWebhookPorts: seq[string]
    ## *_WEBHOOK_PORT variables still set from before the shared receiver
  matrixConfigured: bool
  qqOneBotSecret: string
  teamsAppId: string        ## MICROSOFT_APP_ID
  teamsAppPassword: string  ## MICROSOFT_APP_PASSWORD
  teamsTenantId: string     ## MICROSOFT_APP_TENANT_ID; empty = multi-tenant
  teamsCertPath: string     ## MICROSOFT_APP_CERT: PEM with the app's certificate and key
  teamsServiceHosts: seq[string]
  mattermostUrl: string     ## MATTERMOST_URL (https only)
  mattermostToken: string   ## MATTERMOST_TOKEN: the bot's personal access token
  twilioAccountSid: string  ## TWILIO_ACCOUNT_SID
  twilioAuthToken: string   ## TWILIO_AUTH_TOKEN: sends, and signs /webhook/sms
  twilioFromNumber: string  ## TWILIO_FROM_NUMBER: the number replies come from
  twilioWebhookUrl: string  ## TWILIO_WEBHOOK_URL: the exact URL Twilio calls
  irc: IrcSettings          ## IRC_SERVER, IRC_NICK, IRC_PASSWORD, IRC_CHANNELS, IRC_REALNAME
  ircProblem: string        ## why IRC_SERVER could not be read
  processChannels: set[ChannelKind]  ## DONKEY_CHANNEL_PROCESSES (E12.3)
  processProblem: string    ## why DONKEY_CHANNEL_PROCESSES could not be read
  ntfy: NtfySettings        ## NTFY_URL, NTFY_TOPIC, NTFY_TOKEN (E13.1)
  simplexUrl: string        ## SIMPLEX_URL: the local simplex-chat (E13.2); "" = off
  blueBubbles: BlueBubblesSettings  ## BLUEBUBBLES_URL, BLUEBUBBLES_PASSWORD (E13.3)
  googleChatProjectNumber: string  ## GOOGLE_CHAT_PROJECT_NUMBER: the token audience
  googleChatServiceAccount: string ## GOOGLE_CHAT_SERVICE_ACCOUNT: the key's JSON (vault)

type DaemonAdapters = object
  tg: TelegramAdapter
  tgBots: TelegramBots       ## the `[[bots]]` on Telegram (E3.3)
  tgBotProblems: seq[string] ## bots left out, logged at startup
  dcBots: DiscordBots        ## the `[[bots]]` on Discord (E3.4)
  dcBotProblems: seq[string]
  waBots: WhatsAppBots       ## the `[[bots]]` on WhatsApp: other numbers (E3.5)
  waBotProblems: seq[string]
  teamsBots: TeamsBots       ## the `[[bots]]` on Teams: other apps (E3.6)
  teamsBotProblems: seq[string]
  dc: DiscordAdapter
  wc: WeComAdapter
  wch: WeChatAdapter
  qq: QQChannelAdapter
  fs: FeishuAdapter
  sl: SlackAdapter
  dt: DingTalkAdapter
  ln: LineAdapter
  teams: TeamsAdapter
  mm: MattermostAdapter
  sms: SmsAdapter
  irc: IrcAdapter
  ntfy: NtfyAdapter
  simplex: SimplexAdapter
  blueBubbles: BlueBubblesAdapter
  gchat: GoogleChatAdapter
  mx: MatrixAdapter
  em: EmailAdapter
  wa: WhatsAppAdapter
  cli: CliAdapter
  signal: SignalAdapter

proc telegramPick(adapters: var DaemonAdapters): TelegramPick =
  ## The adapter of the Telegram bot each person last wrote to. The adapters
  ## live in the daemon context for the whole process (see buildOutboundPorts).
  let bots = addr adapters.tgBots
  let primary = addr adapters.tg
  result = proc(userId: UserId): ptr TelegramAdapter {.gcsafe.} =
    adapterFor(bots, primary, userId)

proc discordPick(adapters: var DaemonAdapters): DiscordPick =
  ## The adapter of the Discord bot each person last wrote to.
  let bots = addr adapters.dcBots
  let primary = addr adapters.dc
  result = proc(userId: UserId): ptr DiscordAdapter {.gcsafe.} =
    adapterFor(bots, primary, userId)

proc whatsappPick(adapters: var DaemonAdapters): WhatsAppPick =
  ## The number each person last wrote to.
  let bots = addr adapters.waBots
  let primary = addr adapters.wa
  result = proc(userId: UserId): ptr WhatsAppAdapter {.gcsafe.} =
    adapterFor(bots, primary, userId)

proc teamsPick(adapters: var DaemonAdapters): TeamsPick =
  ## The Teams app each person last wrote to.
  let bots = addr adapters.teamsBots
  let primary = addr adapters.teams
  result = proc(userId: UserId): ptr TeamsAdapter {.gcsafe.} =
    adapterFor(bots, primary, userId)

proc buildRuntimeOutboundPorts(adapters: var DaemonAdapters): OutboundChannelPorts =
  let signalPtr =
    if adapters.signal.account.len > 0: addr adapters.signal
    else: nil
  buildOutboundPorts(
    addr adapters.tg, addr adapters.dc, addr adapters.wc,
    addr adapters.wch, addr adapters.qq, addr adapters.fs, addr adapters.mx,
    addr adapters.em, addr adapters.sl, addr adapters.dt, addr adapters.wa,
    addr adapters.cli, signalPtr, addr adapters.ln, addr adapters.teams,
    mattermostAdapter = addr adapters.mm, smsAdapter = addr adapters.sms,
    ircAdapter = addr adapters.irc, googleChatAdapter = addr adapters.gchat,
    ntfyAdapter = addr adapters.ntfy, simplexAdapter = addr adapters.simplex,
    blueBubblesAdapter = addr adapters.blueBubbles,
    tgPick = telegramPick(adapters), dcPick = discordPick(adapters),
    waPick = whatsappPick(adapters), teamsPick = teamsPick(adapters))

type DaemonServices = object
  toolClients:      seq[ToolRuntimePort]
  tools:            seq[ToolDescription]
  browserRuntime:   BrowserExecutor
  browserCheckedProxy: CheckedProxy
  screenService:    ScreenService    ## E29.2: link/frames/entrada da tela
  screenServer:     ScreenServer     ## E29.2: o servidor HTTP da tela, quando ligado
  mcpStdio:         seq[McpClient]
  mcpHttp:          seq[McpHttpClient]
  skills:           SkillClients
  globalCompleteFn: CompleteFn
  globalStreamFactory: StreamFactory
  tgTypingFn:       TypingFn
  globalSearchFn:   SearchFn
  modelCatalogLoader: ModelCatalogLoader
    ## One for the daemon: its 5-minute catalog cache lives in the closure,
    ## so building one per poll (as Telegram did) never reused it.

type
  PollResult = Result[seq[(string, InboundMessage)], string]
    ## Sender and message, unresolved: identities are resolved on the loop.
    ## The polls run on the blocking executor and get plain data (IMAP access,
    ## the signal-cli socket path), never the adapter.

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

type DaemonRuntime = ref object
  globalOutbox:         AsyncQueue[OutboundMessage]
  sm:                   SessionManager
  apiChatBridge:        ChatBridge
  editors:              EditorRegistry
    ## Paired editors (E10.2): the gateway's editor routes and `/editor`.
    ## API turns: the gateway registers and waits, the outbox drainer
    ## delivers `api:` replies here instead of to a channel port. Both run on
    ## the daemon loop.
  stateStore:           RuntimeStateStore
  ledger:               DeliveryLedgerPort
  deadLetters:          DeadLetterBox   ## replies the channel refused, retried (app/dead_letters)
  ledgerCompaction:     Future[Result[bool, string]]
    ## The ledger compaction in flight on the blocking executor; it holds a
    ## pointer to `stateStore`, so shutdown awaits it.
  presentationState:    PresentationState
  routeHealth:          RouteHealth
  lastReminderCheckMs:  int64
  tgPoll:               Future[Result[HttpResponse, string]]
    ## Telegram's getUpdates in flight on the blocking executor; nil between polls.
  emailPoll:            Future[PollResult]
  signalPoll:           Future[PollResult]
    ## The email and Signal polls in flight on the blocking executor.
  lastEmailPollMs:      int64
  lastSignalPollMs:     int64
  lineReplay:           LineReplayCache
  teamsSeen:            TeamsSeen
  msgSeq:               int
  daemonStartMs:        int64

type DaemonContext = ref object
  env:      DaemonEnv
  adapters: DaemonAdapters
  services: DaemonServices
  runtime:  DaemonRuntime

type DaemonTickResult = object
  ok:               bool
  remindersChecked: bool

type DaemonLoopResult = object
  sleepMs: int

type DaemonBootstrap = object
  memory: MdFileAdapter
  ctx:    DaemonContext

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

proc offLoopMcpPost(url, body: string; headers: seq[HttpHeader]):
    Future[Result[HttpResponse, string]] {.async: (raises: []).} =
  ## An MCP POST on the blocking executor, from plain data.
  try:
    return await runOffLoop(mcpHttpPostJob, McpHttpPostJob(url: url, body: body,
      headers: headers, timeoutSec: McpHttpTimeoutSec))
  except CancelledError:
    return err("mcp: cancelled")
  except CatchableError as e:
    return err("mcp: " & e.msg)

proc offLoopMcpToken(dir, serverUrl: string; env: Environment): McpHttpTokenAsync =
  ## A server's OAuth token, read and refreshed on the blocking executor.
  ## The environment snapshot travels as plain pairs, so the worker finds
  ## whichever secret the login names and nothing is read on the loop.
  var secrets: seq[(string, string)]
  for name, value in env.pairs:
    secrets.add (name, value)
  result = proc(forceRefresh: bool): Future[Result[string, string]] {.async: (raises: []), gcsafe.} =
    try:
      return await runOffLoop(mcpTokenJob, McpTokenJob(dir: dir, serverUrl: serverUrl,
        forceRefresh: forceRefresh, secrets: secrets))
    except CancelledError:
      return err("oauth: cancelled")
    except CatchableError as e:
      return err("oauth: " & e.msg)

proc personSecrets(home: string): PersonSecretsPort {.gcsafe.}
  ## Forward: defined below with the command factories that share it.

proc screenListen(cfg: DonkeyConfig; log: Logger):
    tuple[bindAddr: string, port: int, valid: bool] =
  ## E29.2/C7: onde a tela escuta (DONKEY_SCREEN_BIND/PORT; a base pública
  ## do link é DONKEY_SCREEN_BASE_URL, ex.: o túnel do operador).
  let bindAddrRaw = cfg.env.get("DONKEY_SCREEN_BIND").strip()
  let bindAddr = if bindAddrRaw.len > 0: bindAddrRaw else: "127.0.0.1"
  let portRaw = cfg.env.get("DONKEY_SCREEN_PORT").strip()
  var port = 9312
  var valid = true
  if portRaw.len > 0:
    try:
      port = parseInt(portRaw)
      if port <= 0 or port > 65535:
        valid = false
    except ValueError:
      valid = false
  if not valid:
    log.warn("screen: invalid DONKEY_SCREEN_PORT='" & portRaw & "'; screen disabled")
  (bindAddr, port, valid)

proc loadDaemonToolBundle(cfg: DonkeyConfig; log: Logger): DaemonToolBundle =
  for entry in loadToolRegistry(cfg.home / "tools.toml"):
    var port: ToolRuntimePort
    var schemasRes: Result[seq[ToolSchema], string]
    case entry.kind
    of tkMcp:
      ## Asynchronous: its tools are listed by startDaemon, which can await.
      let client = buildMcpClient(entry)
      result.mcpStdio.add client
      result.clients.add client.toRuntimePort()
      continue
    of tkMcpHttp:
      ## The bearer comes from the variable the entry names, read from the
      ## environment snapshot; the registry holds only the name.
      let bearer = if entry.tokenEnv.len > 0: cfg.env.get(entry.tokenEnv) else: ""
      ## An OAuth refresh (a file read and a POST to the token endpoint)
      ## runs on the blocking executor, like every POST to the server.
      let tokenAsync: McpHttpTokenAsync =
        if entry.oauth: offLoopMcpToken(cfg.home / "state" / McpOAuthDirName, entry.url, cfg.env)
        else: nil
      ## The POST runs on the blocking executor; listed by startDaemon.
      let client = newMcpHttpClient(entry.url, bearer = bearer, tokenAsync = tokenAsync,
                                    postAsync = offLoopMcpPost)
      result.mcpHttp.add client
      result.clients.add client.toRuntimePort()
      continue
    if schemasRes.isOk:
      for s in schemasRes.value:
        result.tools.add(ToolDescription(
          name:        s.name,
          description: s.description,
          schemaJson:  if s.inputSchema != nil: $s.inputSchema else: "",
        ))
    else:
      log.warn("mcp: " & (if entry.kind == tkMcpHttp: entry.url else: entry.command) &
               ": " & schemasRes.error)
    result.clients.add(port)
  ## Skills are MCP servers in Deno: listed with them by startDaemon, and
  ## their clients kept for the sessions' own skills too.
  result.skills = newSkillClients()
  for manifest in loadSkillRegistry(cfg.home / "skills.toml"):
    let client = result.skills.clientFor(
      manifest.script, manifest.permissions, buildSkillRuntimePolicy(cfg, manifest.name))
    if client.isErr:
      log.warn("skill " & manifest.name & ": " & client.error)
      continue
    result.mcpStdio.add client.get
    result.clients.add client.get.toRuntimePort()

  ## Browser tools are opt-in: no process is spawned until the first
  ## browser_navigate call. Backend selection is pure/strategy-based.
  let parsedBackend = parseBrowserBackend(cfg.env.get("DONKEY_BROWSER_BACKEND"))
  var browserBackend = bbOff
  if parsedBackend.isSome:
    browserBackend = parsedBackend.get()
  elif cfg.env.get("DONKEY_BROWSER_BACKEND").strip.len > 0:
    log.warn("browser: invalid DONKEY_BROWSER_BACKEND='" &
             cfg.env.get("DONKEY_BROWSER_BACKEND") & "'; tools disabled")
  if browserBackend != bbOff:
    let rawBrowserTimeout = cfg.env.get("DONKEY_BROWSER_TIMEOUT_MS").strip()
    var browserTimeoutMs = BrowserDefaultTimeoutMs
    if rawBrowserTimeout.len > 0:
      try:
        discard parseInt(rawBrowserTimeout)
        browserTimeoutMs = parseBrowserTimeoutMs(rawBrowserTimeout)
      except ValueError:
        log.warn("browser: invalid DONKEY_BROWSER_TIMEOUT_MS='" &
                 rawBrowserTimeout & "'; using " & $BrowserDefaultTimeoutMs)
    ## E25.2: a saída conferida liga com o container (C1) ou por env
    ## explícita; em container o proxy também ouve além do loopback,
    ## com pares limitados a loopback/ponte Docker (checked_proxy).
    let browserImage = cfg.env.get("DONKEY_BROWSER_IMAGE").strip
    let wantCheckedProxy = browserImage.len > 0 or
      cfg.env.get("DONKEY_BROWSER_CHECKED_PROXY").strip == "1"
    var checkedProxyPort = 0
    if wantCheckedProxy:
      let started = startCheckedProxy(bindAll = browserImage.len > 0)
      if started.isErr:
        log.warn("browser checked proxy disabled: " & started.error)
      else:
        result.browserCheckedProxy = started.get()
        checkedProxyPort = started.get().port
    ## E29.2/C7: a tela do captcha/2FA. O serviço nasce antes do executor
    ## (o link entra na configuração dele); o backend olha o executor por
    ## um holder preenchido logo abaixo — as rotas HTTP só rodam no laço,
    ## depois do boot.
    let (screenBind, screenPort, screenValid) = screenListen(cfg, log)
    let screenBaseRaw = cfg.env.get("DONKEY_SCREEN_BASE_URL").strip()
    let screenBaseUrl = if screenBaseRaw.len > 0: screenBaseRaw
                        else: "http://" & screenBind & ":" & $screenPort
    var screenExec: BrowserExecutor
    let screenSvc = newScreenService(
      backend = ScreenBackend(
        frame: proc(userId: string): Future[Result[string, string]]
            {.async, gcsafe.} =
          if screenExec == nil:
            return err(Result[string, string], "navegador indisponível")
          return await screenExec.screen(userId, "frame", ""),
        input: proc(userId, payloadJson: string): Future[Result[void, string]]
            {.async, gcsafe.} =
          if screenExec == nil:
            return err(Result[void, string], "navegador indisponível")
          let sent = await screenExec.screen(userId, "input", payloadJson)
          if sent.isOk:
            return ok(Result[void, string])
          return err(Result[void, string], sent.error),
        stop: proc(userId: string): Future[Result[void, string]]
            {.async, gcsafe.} =
          if screenExec == nil:
            return err(Result[void, string], "navegador indisponível")
          let stopped = await screenExec.screen(userId, "stop", "")
          if stopped.isOk:
            return ok(Result[void, string])
          return err(Result[void, string], stopped.error)),
      baseUrl = screenBaseUrl, enabled = screenValid)
    let browserRuntime =
      try:
        newBrowserExecutor(
          backend = browserBackend,
          executablePath = cfg.env.get("DONKEY_BROWSER_PATH"),
          profileBaseDir = cfg.env.get("DONKEY_BROWSER_PROFILE_DIR"),
          proxyServer = cfg.env.get("DONKEY_BROWSER_PROXY"),
          containerImage = browserImage,
          checkedProxyPort = checkedProxyPort,
          gateFactory = gateFactory(newFsAdapter(), cfg.paddocks,
                                    log.child("browser.gate")),
          loginFactory = browserLoginFactory(personSecrets(cfg.home)),
          screenLink = screenSvc.createLinkFn(),
          containerRuntime = (if cfg.env.get("DONKEY_BROWSER_RUNTIME").strip.len > 0:
                                cfg.env.get("DONKEY_BROWSER_RUNTIME").strip
                              else: "docker"),
          timeoutMs = browserTimeoutMs)
      except CatchableError as e:
        log.warn("browser disabled: " & e.msg)
        return
    result.browserRuntime = browserRuntime
    screenExec = browserRuntime
    result.screenService = screenSvc
    let browserPort = browserRuntime.toRuntimePort()
    let browserSchemas = browserPort.listTools().valueOr:
      @[]
    for s in browserSchemas:
      result.tools.add(ToolDescription(
        name:        s.name,
        description: s.description,
        schemaJson:  if s.inputSchema != nil: $s.inputSchema else: "",
      ))
    result.clients.add(browserPort)

proc makeProviderFn[A](a: A): CompleteFn =
  makeFn(a)

proc openRouterKey(env: Environment): string =
  let openRouter = descriptorOr("openrouter")
  if openRouter.envNames.len > 0: env.get(openRouter.envNames[0]) else: ""

proc openRouterStream(apiKey: string): StreamFn {.nimcall, gcsafe.} =
  ## Runs on the stream thread: the adapter and its closure are built there.
  newOpenRouterAdapter(apiKey).makeStreamFn()

proc buildGlobalProviderBundle(env: Environment): GlobalProviderBundle =
  let orKey = openRouterKey(env)
  let orAdapter = newOpenRouterAdapter(orKey)
  result.completeFn = if orKey.len > 0: makeProviderFn(orAdapter) else: nil
  result.streamFactory =
    if orKey.len > 0: StreamFactory(build: openRouterStream, credential: orKey,
                                 provider: "openrouter")
    else: StreamFactory()

func routeCostProviderIds(): seq[string] =
  ## Cost hints cover every provider that has a descriptor.
  for descriptor in providerDescriptors():
    result.add descriptor.id

proc buildGlobalSearchFn(memory: MdFileAdapter): SearchFn {.gcsafe.}

func accessPortOf(memory: MdFileAdapter): AccessPort =
  ## Revocation from the profile, DM access from the instance allowlist.
  memory.toAccessPort(dmAllowlistOf(memory.paddocksDir))

func defaultMagmaSqlitePath(home: string): string =
  home / "state" / "magma.sqlite"

func configuredMagmaSqlitePath(home: string; env: Environment): string =
  when defined(withSqlite):
    env.get("DONKEY_MAGMA_SQLITE_PATH", defaultMagmaSqlitePath(home))
  else:
    env.get("DONKEY_MAGMA_SQLITE_PATH")

proc daemonBacktrail(cfg: DonkeyConfig): BacktrailPort =
  ## Opt-in: on when PERPLEXITY_API_KEY is set (the vault fills it), off
  ## with DONKEY_BACKTRAIL=off. Messages then go to Perplexity's own
  ## endpoint (paid access, not used for training) to be classified.
  if cfg.env.get("DONKEY_BACKTRAIL").strip.toLowerAscii in ["off", "0", "false", "no"]:
    return BacktrailPort()
  let key = cfg.env.get("PERPLEXITY_API_KEY").strip
  if key.len == 0:
    return BacktrailPort()
  ## The HTTP runs on a worker (app/blocking_executor): only the key and the
  ## message cross, as text; the loop keeps serving while Perplexity answers.
  BacktrailPort(classify: proc(message: string): Future[Result[RouteDecision, string]]
                              {.async.} =
    var raw: Result[string, string]
    try:
      raw = await runOffLoop(perplexityBacktrailJob, $(%*{"key": key, "message": message}))
    except CatchableError as e:
      raw = err(Result[string, string], e.msg)
    if raw.isErr:
      return err(Result[RouteDecision, string], raw.error)
    return decodeDecision(raw.get))

proc initDaemonServices(cfg: DonkeyConfig;
                        env: DaemonEnv;
                        log: Logger): DaemonServices =
  let toolBundle = loadDaemonToolBundle(cfg, log)
  result.toolClients = toolBundle.clients
  result.tools = toolBundle.tools
  result.browserRuntime = toolBundle.browserRuntime
  result.browserCheckedProxy = toolBundle.browserCheckedProxy
  result.screenService = toolBundle.screenService
  result.mcpStdio = toolBundle.mcpStdio
  result.mcpHttp = toolBundle.mcpHttp
  result.skills = toolBundle.skills

  let providerBundle = buildGlobalProviderBundle(cfg.env)
  result.globalCompleteFn = providerBundle.completeFn
  result.globalStreamFactory = providerBundle.streamFactory
  result.tgTypingFn = makeTgTypingFn(env.telegramToken, env.identityPath,
                                     cfg.env.stripped("DONKEY_TELEGRAM_API_BASE"),
                                     telegramSettings(cfg.env), log)
  result.globalSearchFn = buildGlobalSearchFn(env.memory)
  result.modelCatalogLoader = buildModelCatalogLoader(cfg.env)
  when defined(withPostgres) or defined(withSqlite):
    if result.globalSearchFn != nil:
      log.info("MAGMA semantic search enabled")
  if daemonBacktrail(cfg).backtrailAvailable:
    log.info("Backtrail on: messages about the past start with a search " &
             "(Perplexity Decider 1.3; DONKEY_BACKTRAIL=off to disable)")

proc loadDaemonEnv(cfg: DonkeyConfig; log: Logger): DaemonEnv =
  result.telegramToken = cfg.env.get("TELEGRAM_BOT_TOKEN").strip()
  if result.telegramToken.len == 0:
    log.warn("TELEGRAM_BOT_TOKEN not set — Telegram disabled")

  result.discordToken = cfg.env.get("DISCORD_BOT_TOKEN")
  result.discordGuildId = cfg.env.get("DISCORD_GUILD_ID")
  result.wecomCorpId = cfg.env.get("WECOM_CORP_ID")
  result.wechatAppId = cfg.env.get("WECHAT_APP_ID")
  result.feishuAppId = cfg.env.get("FEISHU_APP_ID")
  result.slackBotToken = cfg.env.get("SLACK_BOT_TOKEN")
  result.slackAppToken = cfg.env.get("SLACK_APP_TOKEN")
  result.dingTalkAppKey = cfg.env.get("DINGTALK_APP_KEY")
  result.dingTalkAppSecret = cfg.env.get("DINGTALK_APP_SECRET")
  result.dingTalkRobotCode = cfg.env.get("DINGTALK_ROBOT_CODE")
  result.qqApiBase = cfg.env.get("QQ_ONEBOT_URL")
  result.qqOfficialAppId = cfg.env.get("QQ_OFFICIAL_APP_ID")
  result.qqOfficialApiBase = cfg.env.get("QQ_OFFICIAL_API_BASE")
  let pgDsn = cfg.env.get("DONKEY_PG_DSN")
  result.memory = MdFileAdapter(
    paddocksDir:     cfg.paddocks,
    magmaDsn:       pgDsn,
    magmaSqlitePath: configuredMagmaSqlitePath(cfg.home, cfg.env),
    magmaEnv:       magmaEnvironment(cfg.env),
    magmaSqliteVectorPath:
      block:
        let vecPath = cfg.env.get("DONKEY_SQLITE_VEC_PATH")
        if vecPath.len > 0: vecPath else: cfg.env.get("DONKEY_SQLITE_VECTOR_PATH"),
  )
  result.identityPath = cfg.home / "identities.tsv"
  let wecomAgentIdStr = cfg.env.get("WECOM_AGENT_ID")
  result.wecomAgentId =
    if wecomAgentIdStr.len > 0: parseInt(wecomAgentIdStr) else: 0
  
  # WhatsApp Cloud API
  result.whatsappAccessToken = cfg.env.get("WHATSAPP_ACCESS_TOKEN")
  result.whatsappPhoneNumberId = cfg.env.get("WHATSAPP_PHONE_NUMBER_ID")

  # HTTP webhook receiver (Slack / Feishu / DingTalk / Matrix / WhatsApp)
  let webhookPortStr = cfg.env.get("DONKEY_WEBHOOK_PORT")
  result.webhookPort = 0
  if webhookPortStr.len > 0:
    try:
      result.webhookPort = parseInt(webhookPortStr)
    except ValueError:
      result.webhookPort = 0
  let webhookHost = cfg.env.get("DONKEY_WEBHOOK_HOST")
  result.webhookHost = if webhookHost.len > 0: webhookHost else: "127.0.0.1"
  result.webhookTlsCert = cfg.env.get("DONKEY_WEBHOOK_TLS_CERT").strip()
  result.webhookTlsKey = cfg.env.get("DONKEY_WEBHOOK_TLS_KEY").strip()
  result.slackSigningSecret = cfg.env.get("SLACK_SIGNING_SECRET")
  result.feishuVerificationToken = cfg.env.get("FEISHU_VERIFICATION_TOKEN")
  result.feishuEncryptKey = cfg.env.get("FEISHU_ENCRYPT_KEY")
  ## LINE: the route is mounted only when the access token exists; the channel
  ## secret is the HMAC key for X-Line-Signature. Groups are default-deny
  ## (empty = none), users are opt-in (empty = all) — see line_policy.
  result.lineChannelSecret = cfg.env.get("LINE_CHANNEL_SECRET").strip()
  result.lineChannelAccessToken = cfg.env.get("LINE_CHANNEL_ACCESS_TOKEN").strip()
  result.lineAllowedGroups = parseChatIdList(cfg.env.get("LINE_ALLOWED_GROUPS"))
  result.lineAllowedUsers = parseChatIdList(cfg.env.get("LINE_ALLOWED_USERS"))
  ## Teams: the route is mounted only with both the App ID (the JWT audience)
  ## and its password (the app token). TEAMS_SERVICE_HOSTS adds connector
  ## hosts beyond smba.trafficmanager.net (e.g. a government cloud's).
  result.teamsAppId = cfg.env.get("MICROSOFT_APP_ID").strip()
  result.teamsAppPassword = cfg.env.get("MICROSOFT_APP_PASSWORD").strip()
  result.teamsTenantId = cfg.env.get("MICROSOFT_APP_TENANT_ID").strip()
  result.teamsCertPath = cfg.env.get("MICROSOFT_APP_CERT").strip()
  result.teamsServiceHosts = DefaultServiceHosts & parseChatIdList(cfg.env.get("TEAMS_SERVICE_HOSTS"))
  result.mattermostUrl = cfg.env.get("MATTERMOST_URL").strip()
  result.mattermostToken = cfg.env.get("MATTERMOST_TOKEN").strip()
  result.twilioAccountSid = cfg.env.get("TWILIO_ACCOUNT_SID").strip()
  result.twilioAuthToken = cfg.env.get("TWILIO_AUTH_TOKEN").strip()
  result.twilioFromNumber = cfg.env.get("TWILIO_FROM_NUMBER").strip()
  result.twilioWebhookUrl = cfg.env.get("TWILIO_WEBHOOK_URL").strip()
  result.googleChatProjectNumber = cfg.env.get("GOOGLE_CHAT_PROJECT_NUMBER").strip()
  result.googleChatServiceAccount = cfg.env.get("GOOGLE_CHAT_SERVICE_ACCOUNT")
  result.ntfy = NtfySettings(url: cfg.env.get("NTFY_URL").strip(),
                             topic: cfg.env.get("NTFY_TOPIC").strip(),
                             token: cfg.env.get("NTFY_TOKEN").strip())
  result.simplexUrl = cfg.env.get("SIMPLEX_URL").strip()
  result.blueBubbles = BlueBubblesSettings(url: cfg.env.get("BLUEBUBBLES_URL").strip(),
                                           password: cfg.env.get("BLUEBUBBLES_PASSWORD"))
  let ircServer = cfg.env.get("IRC_SERVER").strip()
  if ircServer.len > 0:
    let parsed = parseIrcServer(ircServer)
    if parsed.isErr:
      result.ircProblem = parsed.error
    else:
      let nick = cfg.env.get("IRC_NICK").strip()
      result.irc = IrcSettings(host: parsed.get[0], port: parsed.get[1], nick: nick,
        realName: (let r = cfg.env.get("IRC_REALNAME").strip(); if r.len > 0: r else: "Donkey"),
        password: cfg.env.get("IRC_PASSWORD"),
        channels: parseChatIdList(cfg.env.get("IRC_CHANNELS")),
        tlsCaFile: cfg.env.get("IRC_TLS_CA").strip(),
        tls: true)   ## always: the SASL password and every message cross it
  let asProcess = processChannels(cfg.env.get("DONKEY_CHANNEL_PROCESSES"))
  if asProcess.isErr: result.processProblem = asProcess.error
  else: result.processChannels = asProcess.get
  result.matrixWebhookToken = cfg.env.get("MATRIX_WEBHOOK_TOKEN")
  result.whatsappVerifyToken = cfg.env.get("WHATSAPP_VERIFY_TOKEN")
  result.whatsappAppSecret = cfg.env.get("WHATSAPP_APP_SECRET")
  result.wecomCallbackToken = cfg.env.get("WECOM_CALLBACK_TOKEN").strip()
  result.wechatCallbackToken = cfg.env.get("WECHAT_CALLBACK_TOKEN").strip()
  for retired in ["WECOM_WEBHOOK_PORT", "WECHAT_WEBHOOK_PORT",
                  "QQ_ONEBOT_WEBHOOK_PORT", "QQ_ONEBOT_WEBHOOK_HOST"]:
    if cfg.env.get(retired).len > 0:
      result.retiredWebhookPorts.add retired
  result.matrixConfigured =
    cfg.env.get("MATRIX_HOMESERVER").len > 0 and
    cfg.env.get("MATRIX_BOT_USER_ID").len > 0 and
    cfg.env.get("MATRIX_ACCESS_TOKEN").len > 0
  result.qqOneBotSecret = cfg.env.get("QQ_ONEBOT_SECRET")

proc initDaemonAdapters(cfg: DonkeyConfig; env: DaemonEnv): DaemonAdapters =
  result.tg = newTelegramAdapter(
    env.telegramToken, env.identityPath,
    apiBase = cfg.env.get("DONKEY_TELEGRAM_API_BASE").strip(),
    pollTimeout = TelegramLongPollSec, settings = telegramSettings(cfg.env))
  (result.tgBots, result.tgBotProblems) = buildTelegramBots(cfg.bots, cfg.env, result.tg)
  result.dc = newDiscordAdapter(env.discordToken, env.identityPath,
                                requireMention = discordRequireMention(cfg.env),
                                allowedChannels = discordAllowedChannels(cfg.env))
  (result.dcBots, result.dcBotProblems) = buildDiscordBots(cfg.bots, cfg.env, result.dc)
  result.wc = newWeComAdapter(env.wecomCorpId, cfg.env.get("WECOM_CORP_SECRET"),
                              cfg.env.get("WECOM_CALLBACK_TOKEN"), env.wecomAgentId,
                              env.identityPath)
  result.wch = newWeChatAdapter(env.wechatAppId, cfg.env.get("WECHAT_APP_SECRET"),
                                cfg.env.get("WECHAT_CALLBACK_TOKEN"),
                                cfg.env.get("WECHAT_TEMPLATE_ID"),
                                env.identityPath)
  if env.qqOfficialAppId.len > 0 and cfg.env.get("QQ_OFFICIAL_CLIENT_SECRET").len > 0:
    result.qq = newQQOfficialChannelAdapter(
      env.qqOfficialAppId,
      cfg.env.get("QQ_OFFICIAL_CLIENT_SECRET"),
      env.identityPath,
      apiBase = cfg.env.get("QQ_OFFICIAL_API_BASE"),
      tokenBase = cfg.env.get("QQ_OFFICIAL_TOKEN_BASE"),
    )
  elif env.qqApiBase.len > 0:
    result.qq = newQQOneBotChannelAdapter(env.qqApiBase, cfg.env.get("QQ_ONEBOT_TOKEN"),
                                          env.identityPath)
  else:
    result.qq = newQQDisabledChannelAdapter(env.identityPath)
  result.fs = newFeishuAdapter(env.feishuAppId, cfg.env.get("FEISHU_APP_SECRET"),
                               env.identityPath)
  result.sl = newSlackAdapter(env.slackBotToken, env.identityPath)
  result.dt = newDingTalkAdapter(env.dingTalkAppKey, env.dingTalkAppSecret,
                                 env.dingTalkRobotCode, env.identityPath)
  ## A stale/bad `LINE_API_BASE` must not abort startup when LINE is not
  ## configured: construct at the default base in that case (the adapter then
  ## fails sends with "missing token", which is the truth).
  result.ln =
    if env.lineChannelAccessToken.len > 0:
      newLineAdapter(env.lineChannelAccessToken, env.identityPath,
                     apiBase = cfg.env.stripped("LINE_API_BASE"))
    else:
      newLineAdapter("", env.identityPath, apiBase = "https://api.line.me")
  result.teams = newTeamsAdapter(env.teamsAppId, env.teamsAppPassword,
    env.teamsTenantId, env.identityPath,
    cfg.home / "state" / "teams_conversations.json",
    serviceHosts = env.teamsServiceHosts, certPath = env.teamsCertPath)
  result.gchat = newGoogleChatAdapter(env.googleChatServiceAccount, env.identityPath,
    cfg.home / "state" / "google_chat_spaces.json")
  result.ntfy = newNtfyAdapter(env.ntfy, env.identityPath)
  result.simplex = newSimplexAdapter(env.simplexUrl, env.identityPath)
  result.blueBubbles = newBlueBubblesAdapter(env.blueBubbles, env.identityPath)
  result.irc = newIrcAdapter(env.irc.host.len > 0 and env.irc.nick.len > 0,
    env.identityPath, cfg.home / "state" / "irc_nicks.json")
  result.sms = newSmsAdapter(env.twilioAccountSid, env.twilioAuthToken,
    env.twilioFromNumber, env.identityPath)
  result.mm = newMattermostAdapter(env.mattermostUrl, env.mattermostToken,
    env.identityPath, cfg.home / "state" / "mattermost_channels.json")
  (result.teamsBots, result.teamsBotProblems) =
    buildTeamsBots(cfg.bots, cfg.env, result.teams, cfg.home / "state")
  result.mx = newMatrixAdapter(cfg.env.get("MATRIX_HOMESERVER"), cfg.env.get("MATRIX_BOT_USER_ID"),
                               cfg.env.get("MATRIX_ACCESS_TOKEN"), env.identityPath)
  result.em = newEmailAdapter(cfg.env.get("EMAIL_IMAP_HOST"), cfg.env.get("EMAIL_SMTP_HOST"),
                              cfg.env.get("EMAIL_USER"), cfg.env.get("EMAIL_PASSWORD"),
                              env.identityPath)
  result.cli = newCliAdapter()
  
  # WhatsApp (optional - only if credentials are set)
  if env.whatsappAccessToken.len > 0 and env.whatsappPhoneNumberId.len > 0:
    result.wa = newWhatsAppAdapter(env.whatsappAccessToken, env.whatsappPhoneNumberId,
                                   env.identityPath)
  (result.waBots, result.waBotProblems) = buildWhatsAppBots(cfg.bots, result.wa)

  # Signal (optional - requires a running signal-cli daemon socket)
  let signalAccount = cfg.env.get("SIGNAL_ACCOUNT").strip()
  if signalAccount.len > 0:
    let rawSock = cfg.env.get("SIGNAL_SOCKET").strip()
    result.signal = newSignalAdapter(
      signalAccount,
      env.identityPath,
      sockPath = if rawSock.len > 0: rawSock else: SignalDefaultSock,
    )

proc envSeconds(env: Environment; name: string; default: int64): int64 =
  ## A positive whole number of seconds from the environment, or `default`.
  let raw = env.stripped(name)
  if raw.len == 0:
    return default
  try:
    let value = parseInt(raw)
    if value > 0: value else: default
  except ValueError:
    default

proc envIntValue(env: Environment; name: string; default: int): int =
  let raw = env.stripped(name)
  if raw.len == 0:
    return default
  try:
    result = parseInt(raw)
  except ValueError:
    result = default

proc envFloatValue(env: Environment; name: string; default: float): float =
  let raw = env.stripped(name)
  if raw.len == 0:
    return default
  try:
    result = parseFloat(raw)
  except ValueError:
    result = default

proc initDaemonRuntime(home: string; env: Environment): DaemonRuntime =
  new(result)
  result.globalOutbox = newAsyncQueue[OutboundMessage]()
  result.sm.init()
  let stateStore = newRuntimeStateStore(
    home / "state",
    ledgerRetentionDays = envFloatValue(env, "DONKEY_LEDGER_RETENTION_DAYS",
                                        LedgerRetentionDaysDefault),
    ledgerCompactIntervalSec = envFloatValue(env, "DONKEY_LEDGER_COMPACT_INTERVAL_SEC",
                                             LedgerCompactIntervalSecDefault),
  )
  result.stateStore = stateStore
  result.sm.setRegistryStore(stateStore.sessionRegistry())
  result.ledger = stateStore.deliveryLedger()
  result.deadLetters = newDeadLetterBox(newFsAdapter(), home / "state" / "dead_letters.json")
  result.presentationState = initPresentationState()
  result.routeHealth = newRouteHealth(
    routeHealthFileStore(home / "state" / "route_health.json"),
    sampleTtlSec = envSeconds(env, "DONKEY_ROUTE_HEALTH_TTL_SEC",
                              DefaultRecentRouteSampleTtlSec),
    cooldownSec = envSeconds(env, "DONKEY_PROVIDER_COOLDOWN_SEC",
                             DefaultProviderCooldownSec))
  result.routeHealth.load()
  result.daemonStartMs = nowMs()

proc initDaemonContext(cfg: DonkeyConfig;
                       env: DaemonEnv;
                       log: Logger): DaemonContext =
  new(result)
  result.env = env
  result.adapters = initDaemonAdapters(cfg, env)
  result.services = initDaemonServices(cfg, env, log)
  result.runtime = initDaemonRuntime(cfg.home, cfg.env)

proc loadDaemonBootstrap(cfg: DonkeyConfig;
                         log: Logger): DaemonBootstrap =
  let env = loadDaemonEnv(cfg, log)
  result.memory = env.memory
  result.ctx = initDaemonContext(cfg, env, log)

proc startOptionalDiscordGateway(dcAdapter: var DiscordAdapter;
                                 discordToken: string;
                                 discordGuildId: string;
                                 log: Logger;
                                 bot = "";
                                 gatewayHere = true) =
  ## `gatewayHere` false: the gateway runs in the Discord child (E12.3);
  ## the slash commands are still registered from here, by REST.
  if discordToken.len == 0:
    log.info("DISCORD_BOT_TOKEN not set — Discord disabled")
    return

  if gatewayHere:
    log.info("Discord gateway starting" & (if bot.len > 0: " for bot " & bot else: "") &
             " (token len=" & $discordToken.len & ")")
    dcAdapter.startGateway(log, bot)
  let appId = dcAdapter.getAppId().valueOr:
    log.warn("Discord getAppId failed: " & error); ""
  if appId.len > 0:
    log.info("Discord appId: " & appId)
    ## Register globally (DM support via integration_types=[0,1] + contexts=[0,1,2])
    dcAdapter.registerSlashCommands(appId, guildId = "").isOkOr:
      log.warn("Discord slash cmd reg (global) failed: " & error)
    ## Also register guild commands when DISCORD_GUILD_ID is set — takes effect immediately
    if discordGuildId.len > 0:
      dcAdapter.registerSlashCommands(appId, guildId = discordGuildId).isOkOr:
        log.warn("Discord slash cmd reg (guild) failed: " & error)
      log.info("Discord slash commands registered (global + guild " & discordGuildId & ")")
    else:
      log.info("Discord slash commands registered (global)")
  else:
    log.warn("Discord slash commands NOT registered — appId unavailable")
  log.info("Discord gateway thread started")

proc startOptionalWeComGateway(wecomCorpId: string; log: Logger) =
  ## Inbound arrives through the shared webhook receiver (/webhook/wecom).
  if wecomCorpId.len == 0:
    log.info("WECOM_CORP_ID not set — WeCom disabled")
    return
  log.info("WeCom enabled; callbacks on the webhook receiver at " & WeComPath)

proc startOptionalFeishuGateway(fsAdapter: var FeishuAdapter;
                                feishuAppId: string;
                                log: Logger) =
  if feishuAppId.len == 0:
    log.info("FEISHU_APP_ID not set — Feishu disabled")
    return

  fsAdapter.startGateway()
  log.info("Feishu WebSocket gateway started")

proc startOptionalWeChatGateway(wechatAppId: string; log: Logger) =
  ## Inbound arrives through the shared webhook receiver (/webhook/wechat).
  if wechatAppId.len == 0:
    log.info("WECHAT_APP_ID not set — WeChat disabled")
    return
  log.info("WeChat enabled; callbacks on the webhook receiver at " & WeChatPath)

proc slackSocketHttp(): HttpRuntimePort {.nimcall, gcsafe.} =
  ## Built on the Socket Mode reader thread (see SlackHttpFactory).
  newStdHttpAdapter(timeout = 15, maxRetries = 2,
                    circuitBreaker = false).toRuntimePort()

proc mattermostSocketHttp(): HttpRuntimePort {.nimcall, gcsafe.} =
  ## Built on the Mattermost socket thread (see MattermostHttpFactory).
  newStdHttpAdapter(timeout = 15, maxRetries = 2,
                    circuitBreaker = false).toRuntimePort()

proc startOptionalMattermostGateway(url, token: string; asProcess: bool; log: Logger) =
  if url.len == 0 and token.len == 0:
    log.info("MATTERMOST_URL not set — Mattermost disabled")
    return
  if asProcess:
    ## E12.3: the socket in a child, so a Defect there spares the daemon.
    let started = startMattermostProcess(getAppFilename(), url, token, log)
    if started.isOk:
      log.info("Mattermost socket started as its own process")
      return
    ## No child: the socket runs here, rather than Mattermost going dark.
    log.error("mattermost: " & started.error & "; running the socket in the daemon")
  startMattermostSocket(url, token, mattermostSocketHttp, log).isOkOr:
    log.error("mattermost: " & error)
    return
  log.info("Mattermost socket started")

proc startOptionalSlackGateway(slAdapter: var SlackAdapter;
                               slackBotToken: string;
                               slackAppToken: string;
                               slackSigningSecret: string;
                               slackHttp: SlackHttpFactory;
                               log: Logger) =
  if slackBotToken.len == 0:
    log.info("SLACK_BOT_TOKEN not set — Slack disabled")
    return

  slAdapter.openQueue()
  if slackAppToken.len > 0:
    startSlackSocketMode(slackAppToken, slackHttp, log).isOkOr:
      log.error("slack socket: " & error)
  elif slackSigningSecret.len == 0:
    log.warn("SLACK_SIGNING_SECRET/SLACK_APP_TOKEN not set — Slack inbound disabled")
  log.info("Slack gateway started")

proc startOptionalDingTalkGateway(dtAdapter: var DingTalkAdapter;
                                  dingTalkAppKey: string;
                                  log: Logger) =
  if dingTalkAppKey.len == 0:
    log.info("DINGTALK_APP_KEY not set — DingTalk disabled")
    return

  dtAdapter.openQueue()
  log.info("DingTalk gateway started")

proc startOptionalMatrixGateway(mxAdapter: var MatrixAdapter;
                                configured: bool;
                                log: Logger) =
  if not configured:
    log.info("MATRIX_HOMESERVER/MATRIX_BOT_USER_ID/MATRIX_ACCESS_TOKEN not set — Matrix disabled")
    return

  mxAdapter.startGateway()
  log.info("Matrix gateway started")

proc startOptionalWhatsAppGateway(waAdapter: var WhatsAppAdapter;
                                  accessToken: string;
                                  phoneNumberId: string;
                                  log: Logger) =
  if accessToken.len == 0 or phoneNumberId.len == 0:
    log.info("WHATSAPP_ACCESS_TOKEN/WHATSAPP_PHONE_NUMBER_ID not set — WhatsApp disabled")
    return

  waAdapter.openQueue()
  log.info("WhatsApp webhook queue started")

proc startOptionalWebhookReceiver(env: DaemonEnv; qqOneBot: bool; log: Logger;
                                  teamsApps: seq[TeamsApp] = @[]) =
  ## Mounts only the routes whose channel is configured AND has a secret.
  ## WeCom, WeChat and QQ OneBot have no listener of their own: their
  ## callbacks come here too.
  for retired in env.retiredWebhookPorts:
    log.warn(retired & " is no longer used: WeCom, WeChat and QQ OneBot " &
             "callbacks go to the webhook receiver (DONKEY_WEBHOOK_PORT) at " &
             WeComPath & ", " & WeChatPath & " and " & QQOneBotPath &
             "; re-register the callback URL")
  let callbackChannels = env.wecomCorpId.len > 0 or env.wechatAppId.len > 0 or qqOneBot
  if env.webhookPort <= 0:
    if callbackChannels:
      log.error("DONKEY_WEBHOOK_PORT not set — WeCom, WeChat and QQ OneBot " &
                "receive nothing without the webhook receiver")
    else:
      log.info("DONKEY_WEBHOOK_PORT not set — webhook receiver disabled")
    return
  if (env.webhookTlsCert.len > 0) != (env.webhookTlsKey.len > 0):
    log.error("DONKEY_WEBHOOK_TLS_CERT and DONKEY_WEBHOOK_TLS_KEY must be set together — webhook receiver disabled")
    return

  ## Unsigned OneBot only on a loopback receiver: anyone who reaches it could
  ## post as any QQ user.
  let qqMount = oneBotListenerCheck(env.webhookHost, env.qqOneBotSecret)
  if qqOneBot and qqMount.isErr:
    log.error("QQ OneBot route not mounted: " & qqMount.error)
  let cfg = WebhookConfig(
    ## Slack events are drained by slack_runtime; only accept them when the
    ## bot token and signature secret are configured.
    slackSigningSecret:
      if env.slackBotToken.len > 0: env.slackSigningSecret else: "",
    feishuVerificationToken:
      if env.feishuAppId.len > 0: env.feishuVerificationToken else: "",
    feishuEncryptKey:
      if env.feishuAppId.len > 0: env.feishuEncryptKey else: "",
    dingtalkAppSecret:
      if env.dingTalkAppKey.len > 0: env.dingTalkAppSecret else: "",
    lineChannelSecret:
      if env.lineChannelAccessToken.len > 0: env.lineChannelSecret else: "",
    lineChannelAccessToken: env.lineChannelAccessToken,
    lineAllowedGroups: env.lineAllowedGroups,
    lineAllowedUsers: env.lineAllowedUsers,
    matrixToken:
      if env.matrixConfigured: env.matrixWebhookToken else: "",
    whatsappVerifyToken:
      if env.whatsappAccessToken.len > 0 and env.whatsappPhoneNumberId.len > 0:
        env.whatsappVerifyToken
      else: "",
    whatsappAppSecret:
      if env.whatsappVerifyToken.len > 0: env.whatsappAppSecret else: "",
    wecomToken:
      if env.wecomCorpId.len > 0: env.wecomCallbackToken else: "",
    wechatToken:
      if env.wechatAppId.len > 0: env.wechatCallbackToken else: "",
    qqOneBotEnabled: qqOneBot and qqMount.isOk,
    qqOneBotSecret: env.qqOneBotSecret,
    teamsAppId:
      if env.teamsAppPassword.len > 0: env.teamsAppId else: "",
    teamsApps: teamsApps,
    twilioAuthToken: env.twilioAuthToken,
    twilioWebhookUrl: env.twilioWebhookUrl,
    googleChatProjectNumber: env.googleChatProjectNumber,
    tlsCertFile: env.webhookTlsCert,
    tlsKeyFile: env.webhookTlsKey,
  )
  startWebhookReceiver(cfg, env.webhookPort, env.webhookHost, log).isOkOr:
    log.error("webhook receiver: " & error)
    return
  let scheme = if env.webhookTlsCert.len > 0: "https" else: "http"
  log.info("webhook receiver started on " & scheme & "://" &
           env.webhookHost & ":" & $env.webhookPort)

proc startOptionalQQGateway(qqAdapter: var QQChannelAdapter;
                             env: DaemonEnv;
                             log: Logger) =
  if not qqAdapter.enabled():
    log.info("QQ not configured — QQ disabled")
    return
  case qqAdapter.kind
  of qbkOneBot:
    log.info("QQ OneBot enabled; events on the webhook receiver at " & QQOneBotPath)
  of qbkOfficial:
    log.info("QQ official API client enabled")
    qqAdapter.startGateway()
    log.info("QQ official gateway started")
  of qbkNone:
    discard

proc buildGlobalSearchFn(memory: MdFileAdapter): SearchFn {.gcsafe.} =
  ## The memory agent's recall. The question's embedding is an HTTP call
  ## that blocks until its deadline, so it runs on a worker
  ## (app/blocking_executor); the SQLite search then runs here with the
  ## vector. Without an embedding key, or when the call fails, recall ranks
  ## by literal terms, as it already did when embedding was unavailable.
  when defined(withPostgres) or defined(withSqlite):
    let vectorSearch = buildGlobalMagmaVectorSearchFn(memory)
    if vectorSearch == nil:
      return nil
    let key = memory.magmaEnv.get("OPENROUTER_API_KEY").strip
    result = proc(userId: UserId; query: string; limit: int;
                  policy: Option[QueryPolicy]): Future[seq[MemoryHit]] {.async.} =
      var embedding: seq[float32]
      if key.len > 0 and query.strip.len > 0:
        try:
          let raw = await runOffLoop(openRouterEmbedJob, $(%*{"key": key, "text": query}))
          if raw.isOk:
            embedding = decodeEmbedding(raw.get).get(@[])
        except CatchableError:
          discard
      return vectorSearch(userId, query, limit, embedding, policy)
  else:
    discard

proc apiChatNowMs(): int64 {.gcsafe, raises: [].} =
  int64(epochTime() * 1000)

proc editorRandom(n: int): Result[seq[byte], string] {.gcsafe, raises: [].} =
  var bytes = newSeq[byte](n)
  if not urandom(bytes): return err("no system randomness")
  ok(bytes)

proc personSecrets(home: string): PersonSecretsPort {.gcsafe.} =
  ## Each person's own secrets (E11.2): their vault file, the instance's key.
  ## gcsafe: o corpo só monta as closures (cada uma já gcsafe); quem chama
  ## do caminho do tool bundle do navegador roda na cadeia do startDaemon.
  PersonSecretsPort(
    get: proc(userId: UserId; name: string): Result[string, string] {.gcsafe, raises: [].} =
      let vault = ? newPersonVault(home, $userId)
      vault.getSecret(name),
    set: proc(userId: UserId; name, value: string): Result[void, string] {.gcsafe, raises: [].} =
      let vault = ? newPersonVault(home, $userId)
      vault.setSecret(name, value),
    remove: proc(userId: UserId; name: string): Result[void, string] {.gcsafe, raises: [].} =
      let vault = ? newPersonVault(home, $userId)
      discard ? vault.removeSecret(name)
      ok(),
    list: proc(userId: UserId): Result[seq[string], string] {.gcsafe, raises: [].} =
      let vault = ? newPersonVault(home, $userId)
      vault.listSecretNames())

proc githubCommandFn(home: string): GithubCommandFn =
  let secrets = personSecrets(home)
  proc(userId: UserId; value: string; privateChat: bool): Result[string, string] {.gcsafe.} =
    githubCommand(secrets, userId, value, privateChat)

proc secretCommandFn(home: string): GithubCommandFn =
  let secrets = personSecrets(home)
  proc(userId: UserId; value: string; privateChat: bool): Result[string, string] {.gcsafe.} =
    secretCommand(secrets, userId, value, privateChat)

proc senhaCommandFn(home: string): GithubCommandFn =
  ## E29.1/C6: o login do navegador no mesmo cofre da pessoa.
  let secrets = personSecrets(home)
  proc(userId: UserId; value: string; privateChat: bool): Result[string, string] {.gcsafe.} =
    senhaCommand(secrets, userId, value, privateChat)

proc editorCommandFn(editors: EditorRegistry): CommandArgFn =
  ## `/editor` on the channels; nil when the registry could not be opened.
  if editors.isNil: return nil
  proc(userId: UserId; value: string): Result[string, string] {.gcsafe.} =
    editors.editorCommand(userId, value)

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
    when defined(withPostgres) or defined(withSqlite):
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
    ctx.services.globalCompleteFn,
    ctx.services.globalStreamFactory,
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
            noteInbound(ctx.adapters.waBots, userId, bot))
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
                                         envFloatValue(cfg.env, "DONKEY_PROACTIVE_COST_PER_1M_USD", 2.0))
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
  let sandboxAvailability = sandboxAvailabilityResult(newProcessAdapter(), newFsAdapter(), cfg)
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
