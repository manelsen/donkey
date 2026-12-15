## daemon_types — shared daemon state and wiring value types.
##
## Composition-root code extracted from `src/donkey.nim`; it is not app logic
## and may reference concrete adapters.
##
## Extracted from the entry point so route metrics, gateway startup and
## daemon wiring can share one definition of the runtime state without
## importing `donkey.nim`.

import std/tables
import chronos/asyncsync
import donkey/adapters/memory/md_file
import donkey/adapters/state/runtime_store
import donkey/adapters/channel/telegram
import donkey/adapters/channel/discord
import donkey/adapters/channel/wecom
import donkey/adapters/channel/wechat
import donkey/adapters/channel/qq_channel
import donkey/adapters/channel/feishu
import donkey/adapters/channel/slack
import donkey/adapters/channel/dingtalk
import donkey/adapters/channel/line
import donkey/adapters/channel/matrix
import donkey/adapters/channel/email
import donkey/adapters/channel/whatsapp
import donkey/adapters/channel/cli_repl
import donkey/adapters/channel/signal
import donkey/adapters/tools/browser
import donkey/app/session_manager
import donkey/app/tool_loop_runtime
import donkey/core/outbound/outbound
import donkey/domain/channels/line_policy
import donkey/domain/message
import donkey/domain/channels/gowa_pure
import donkey/ports/memory
import donkey/ports/provider
import donkey/ports/runtime_state
import donkey/ports/tool
import donkey/adapters/tool/mcp_client
import donkey/adapters/tool/mcp_http_client
import donkey/adapters/tool/runtime_builder
import donkey/adapters/channel/irc
import donkey/adapters/channel/ntfy
import donkey/adapters/channel/bluebubbles
import donkey/adapters/channel/telegram_bots
import donkey/adapters/channel/discord_bots
import donkey/adapters/channel/whatsapp_bots
import donkey/adapters/channel/teams_bots
import donkey/adapters/channel/teams
import donkey/adapters/channel/mattermost
import donkey/adapters/channel/sms
import donkey/adapters/channel/simplex
import donkey/adapters/channel/google_chat
import donkey/adapters/tools/browser_executor
import donkey/adapters/tools/checked_proxy
import donkey/adapters/http/screen_server
import donkey/app/screen_service
import donkey/app/chat_bridge
import donkey/app/editor_registry
import donkey/app/dead_letters
import donkey/app/route_health
import donkey/ports/http
import donkey/domain/channels/teams_pure

type DaemonToolBundle* = object
  clients*: seq[ToolRuntimePort]
  tools*:   seq[ToolDescription]
  browserRuntime*: BrowserExecutor
  browserCheckedProxy*: CheckedProxy  ## E25.2: mantido vivo enquanto o daemon roda
  screenService*:     ScreenService   ## E29.2: a tela do captcha/2FA (link, frames, entrada)
  mcpStdio*: seq[McpClient]   ## listed asynchronously at startup (E5.0)
  mcpHttp*:  seq[McpHttpClient]
  skills*:   SkillClients     ## one client per skill, shared by sessions

type GlobalProviderBundle* = object
  completeFn*:    CompleteFn
  streamFactory*: StreamFactory

type DaemonEnv* = object
  telegramToken*: string
  discordToken*:  string
  discordGuildId*: string
  wecomCorpId*:   string
  wechatAppId*:   string
  feishuAppId*:   string
  slackBotToken*: string
  slackAppToken*: string
  dingTalkAppKey*: string
  dingTalkAppSecret*: string
  dingTalkRobotCode*: string
  qqApiBase*:     string
  qqOfficialAppId*: string
  qqOfficialApiBase*: string
  memory*:        MdFileAdapter
  identityPath*:  string
  wecomAgentId*:  int
  whatsappAccessToken*: string
  whatsappPhoneNumberId*: string
  webhookPort*: int
  webhookHost*: string
  webhookTlsCert*: string
  webhookTlsKey*: string
  slackSigningSecret*: string
  feishuVerificationToken*: string
  feishuEncryptKey*: string
  lineChannelSecret*: string
  lineChannelAccessToken*: string
  lineAllowedGroups*: seq[string]
  lineAllowedUsers*: seq[string]
  matrixWebhookToken*: string
  whatsappVerifyToken*: string
  whatsappAppSecret*: string
  whatsappMode*:      WaMode  ## E30.1/W2: cloud (padrão) ou gowa, por número
  gowaBaseUrl*:       string  ## WHATSAPP_GOWA_URL
  gowaBasicAuth*:     string  ## WHATSAPP_GOWA_BASIC_AUTH
  gowaWebhookSecret*: string  ## WHATSAPP_GOWA_WEBHOOK_SECRET
  gowaDeviceId*:      string  ## WHATSAPP_GOWA_DEVICE_ID (slot do número padrão)
  whatsappAllowGroups*: bool  ## WHATSAPP_ALLOW_GROUPS=1 (W5: desligado por padrão)
  operatorUserId*:    string  ## DONKEY_OPERATOR_USER_ID: recebe o aviso de queda do GOWA (E31.3)
  wecomCallbackToken*: string
  wechatCallbackToken*: string
  retiredWebhookPorts*: seq[string]
    ## *_WEBHOOK_PORT variables still set from before the shared receiver
  matrixConfigured*: bool
  qqOneBotSecret*: string
  teamsAppId*: string        ## MICROSOFT_APP_ID
  teamsAppPassword*: string  ## MICROSOFT_APP_PASSWORD
  teamsTenantId*: string     ## MICROSOFT_APP_TENANT_ID; empty = multi-tenant
  teamsCertPath*: string     ## MICROSOFT_APP_CERT: PEM with the app's certificate and key
  teamsServiceHosts*: seq[string]
  mattermostUrl*: string     ## MATTERMOST_URL (https only)
  mattermostToken*: string   ## MATTERMOST_TOKEN: the bot's personal access token
  twilioAccountSid*: string  ## TWILIO_ACCOUNT_SID
  twilioAuthToken*: string   ## TWILIO_AUTH_TOKEN: sends, and signs /webhook/sms
  twilioFromNumber*: string  ## TWILIO_FROM_NUMBER: the number replies come from
  twilioWebhookUrl*: string  ## TWILIO_WEBHOOK_URL: the exact URL Twilio calls
  irc*: IrcSettings          ## IRC_SERVER, IRC_NICK, IRC_PASSWORD, IRC_CHANNELS, IRC_REALNAME
  ircProblem*: string        ## why IRC_SERVER could not be read
  processChannels*: set[ChannelKind]  ## DONKEY_CHANNEL_PROCESSES (E12.3)
  processProblem*: string    ## why DONKEY_CHANNEL_PROCESSES could not be read
  ntfy*: NtfySettings        ## NTFY_URL, NTFY_TOPIC, NTFY_TOKEN (E13.1)
  simplexUrl*: string        ## SIMPLEX_URL: the local simplex-chat (E13.2); "" = off
  blueBubbles*: BlueBubblesSettings  ## BLUEBUBBLES_URL, BLUEBUBBLES_PASSWORD (E13.3)
  googleChatProjectNumber*: string  ## GOOGLE_CHAT_PROJECT_NUMBER: the token audience
  googleChatServiceAccount*: string ## GOOGLE_CHAT_SERVICE_ACCOUNT: the key's JSON (vault)

type DaemonAdapters* = object
  tg*: TelegramAdapter
  tgBots*: TelegramBots       ## the `[[bots]]` on Telegram (E3.3)
  tgBotProblems*: seq[string] ## bots left out, logged at startup
  dcBots*: DiscordBots        ## the `[[bots]]` on Discord (E3.4)
  dcBotProblems*: seq[string]
  waBots*: WhatsAppBots       ## the `[[bots]]` on WhatsApp: other numbers (E3.5)
  waBotProblems*: seq[string]
  teamsBots*: TeamsBots       ## the `[[bots]]` on Teams: other apps (E3.6)
  teamsBotProblems*: seq[string]
  dc*: DiscordAdapter
  wc*: WeComAdapter
  wch*: WeChatAdapter
  qq*: QQChannelAdapter
  fs*: FeishuAdapter
  sl*: SlackAdapter
  dt*: DingTalkAdapter
  ln*: LineAdapter
  teams*: TeamsAdapter
  mm*: MattermostAdapter
  sms*: SmsAdapter
  irc*: IrcAdapter
  ntfy*: NtfyAdapter
  simplex*: SimplexAdapter
  blueBubbles*: BlueBubblesAdapter
  gchat*: GoogleChatAdapter
  mx*: MatrixAdapter
  em*: EmailAdapter
  wa*: WhatsAppAdapter
  cli*: CliAdapter
  signal*: SignalAdapter

type DaemonServices* = object
  toolClients*:      seq[ToolRuntimePort]
  tools*:            seq[ToolDescription]
  browserRuntime*:   BrowserExecutor
  browserCheckedProxy*: CheckedProxy
  screenService*:    ScreenService    ## E29.2: link/frames/entrada da tela
  screenServer*:     ScreenServer     ## E29.2: o servidor HTTP da tela, quando ligado
  mcpStdio*:         seq[McpClient]
  mcpHttp*:          seq[McpHttpClient]
  skills*:           SkillClients
  globalCompleteFn*: CompleteFn
  globalStreamFactory*: StreamFactory
  tgTypingFn*:       TypingFn
  globalSearchFn*:   SearchFn
  modelCatalogLoader*: ModelCatalogLoader
    ## One for the daemon: its 5-minute catalog cache lives in the closure,
    ## so building one per poll (as Telegram did) never reused it.

type
  PollResult* = Result[seq[(string, InboundMessage)], string]
    ## Sender and message, unresolved: identities are resolved on the loop.
    ## The polls run on the blocking executor and get plain data (IMAP access,
    ## the signal-cli socket path), never the adapter.

type DaemonRuntime* = ref object
  globalOutbox*:         AsyncQueue[OutboundMessage]
  sm*:                   SessionManager
  apiChatBridge*:        ChatBridge
  editors*:              EditorRegistry
    ## Paired editors (E10.2): the gateway's editor routes and `/editor`.
    ## API turns: the gateway registers and waits, the outbox drainer
    ## delivers `api:` replies here instead of to a channel port. Both run on
    ## the daemon loop.
  stateStore*:           RuntimeStateStore
  ledger*:               DeliveryLedgerPort
  deadLetters*:          DeadLetterBox   ## replies the channel refused, retried (app/dead_letters)
  ledgerCompaction*:     Future[Result[bool, string]]
    ## The ledger compaction in flight on the blocking executor; it holds a
    ## pointer to `stateStore`, so shutdown awaits it.
  presentationState*:    PresentationState
  routeHealth*:          RouteHealth
  lastReminderCheckMs*:  int64
  tgPoll*:               Future[Result[HttpResponse, string]]
    ## Telegram's getUpdates in flight on the blocking executor; nil between polls.
  emailPoll*:            Future[PollResult]
  signalPoll*:           Future[PollResult]
    ## The email and Signal polls in flight on the blocking executor.
  lastEmailPollMs*:      int64
  lastSignalPollMs*:     int64
  lineReplay*:           LineReplayCache
  teamsSeen*:            TeamsSeen
  msgSeq*:               int
  daemonStartMs*:        int64

type DaemonContext* = ref object
  env*:      DaemonEnv
  adapters*: DaemonAdapters
  services*: DaemonServices
  runtime*:  DaemonRuntime

type DaemonTickResult* = object
  ok*:               bool
  remindersChecked*: bool

type DaemonLoopResult* = object
  sleepMs*: int

type DaemonBootstrap* = object
  memory*: MdFileAdapter
  ctx*:    DaemonContext
