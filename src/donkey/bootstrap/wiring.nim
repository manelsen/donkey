## wiring — construction of the daemon's runtime state.
##
## Composition-root code extracted from `src/donkey.nim`; it is not app logic
## and may reference concrete adapters.
##
## Pure wiring: load configuration/env, build ports, adapters and services.
## The daemon loop and dispatch logic stay in the entry point.

import std/[options, os, strutils]
import chronos/asyncsync
import donkey/config/types
import donkey/config/environment
import donkey/ports/command_services
import donkey/config/tools_registry
import donkey/config/skills_registry
import donkey/adapters/tool/runtime_builder
import donkey/adapters/tool/mcp_client
import donkey/adapters/tool/mcp_http_client
import donkey/adapters/tool/mcp_oauth
import donkey/app/blocking_executor
import donkey/ports/http
import donkey/ports/backtrail
import donkey/adapters/decision/perplexity_backtrail
import donkey/domain/memory/backtrail_pure
import donkey/domain/channels/channel_wire
import donkey/adapters/channel/google_chat
import donkey/adapters/channel/simplex
import donkey/adapters/channel/sms
import donkey/adapters/channel/mattermost
import donkey/app/dead_letters
import donkey/app/route_health
import donkey/adapters/state/route_health_file
import donkey/domain/memory/query_policy_pure
import donkey/adapters/embedding/openrouter_embed
import donkey/adapters/channel/ntfy
import donkey/adapters/channel/bluebubbles
import donkey/adapters/channel/irc
import donkey/adapters/provider/model_catalog
import donkey/adapters/tools/browser
import donkey/adapters/tools/checked_proxy
import donkey/adapters/tools/browser_executor
import donkey/app/browser_gate
import donkey/app/browser_login
import donkey/app/screen_service
import donkey/adapters/filesystem/fs_adapter
import donkey/adapters/provider/runtime_builder
import donkey/adapters/memory/md_file
when defined(withPostgres) or defined(withSqlite):
  import donkey/adapters/memory/multigraph_runtime
import donkey/adapters/provider/openrouter
import donkey/adapters/http/std_http
import donkey/adapters/channel/telegram
import donkey/adapters/channel/telegram_bots
import donkey/adapters/channel/teams
import donkey/adapters/secrets/vault
import donkey/app/github_token
import donkey/app/secret_command
import donkey/app/senha_command
import donkey/app/editor_registry
import donkey/adapters/channel/discord_bots
import donkey/adapters/channel/whatsapp_bots
import donkey/adapters/channel/teams_bots
import donkey/adapters/channel/outbound_builder
import donkey/adapters/channel/discord
import donkey/adapters/channel/wecom
import donkey/adapters/channel/wechat
import donkey/adapters/channel/qq_channel
import donkey/adapters/channel/feishu
import donkey/adapters/channel/whatsapp
import donkey/adapters/channel/matrix
import donkey/adapters/channel/email
import donkey/adapters/channel/signal
import donkey/adapters/channel/slack
import donkey/adapters/channel/dingtalk
import donkey/adapters/channel/line
import donkey/adapters/channel/cli_repl
import donkey/adapters/state/runtime_store
import donkey/core/log
import donkey/core/pipeops
import donkey/core/security/dm_policy
import donkey/core/outbound/outbound
import donkey/domain/message
import donkey/domain/channels/gowa_pure
import donkey/domain/providers/descriptors
import donkey/domain/tools/browser_pure
import donkey/ports/channel
import donkey/ports/memory
import donkey/ports/provider
import donkey/ports/tool
import donkey/app/session_manager
import donkey/app/session_ingress
import donkey/app/tool_loop_runtime
import ./daemon_types

const TelegramLongPollSec* = 10

proc makeTgTypingFn*(token, identityPath, apiBase: string;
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

proc telegramPick*(adapters: var DaemonAdapters): TelegramPick =
  ## The adapter of the Telegram bot each person last wrote to. The adapters
  ## live in the daemon context for the whole process (see buildOutboundPorts).
  let bots = addr adapters.tgBots
  let primary = addr adapters.tg
  result = proc(userId: UserId): ptr TelegramAdapter {.gcsafe.} =
    adapterFor(bots, primary, userId)

proc discordPick*(adapters: var DaemonAdapters): DiscordPick =
  ## The adapter of the Discord bot each person last wrote to.
  let bots = addr adapters.dcBots
  let primary = addr adapters.dc
  result = proc(userId: UserId): ptr DiscordAdapter {.gcsafe.} =
    adapterFor(bots, primary, userId)

proc whatsappPick*(adapters: var DaemonAdapters): WhatsAppPick =
  ## The number each person last wrote to.
  let bots = addr adapters.waBots
  let primary = addr adapters.wa
  result = proc(userId: UserId): ptr WhatsAppAdapter {.gcsafe.} =
    adapterFor(bots, primary, userId)

proc teamsPick*(adapters: var DaemonAdapters): TeamsPick =
  ## The Teams app each person last wrote to.
  let bots = addr adapters.teamsBots
  let primary = addr adapters.teams
  result = proc(userId: UserId): ptr TeamsAdapter {.gcsafe.} =
    adapterFor(bots, primary, userId)

proc buildRuntimeOutboundPorts*(adapters: var DaemonAdapters): OutboundChannelPorts =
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

proc screenListen*(cfg: DonkeyConfig; log: Logger):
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

proc personSecrets*(home: string): PersonSecretsPort {.gcsafe.} =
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

proc githubCommandFn*(home: string): GithubCommandFn =
  let secrets = personSecrets(home)
  proc(userId: UserId; value: string; privateChat: bool): Result[string, string] {.gcsafe.} =
    githubCommand(secrets, userId, value, privateChat)

proc secretCommandFn*(home: string): GithubCommandFn =
  let secrets = personSecrets(home)
  proc(userId: UserId; value: string; privateChat: bool): Result[string, string] {.gcsafe.} =
    secretCommand(secrets, userId, value, privateChat)

proc senhaCommandFn*(home: string): GithubCommandFn =
  ## E29.1/C6: o login do navegador no mesmo cofre da pessoa.
  let secrets = personSecrets(home)
  proc(userId: UserId; value: string; privateChat: bool): Result[string, string] {.gcsafe.} =
    senhaCommand(secrets, userId, value, privateChat)

proc editorCommandFn*(editors: EditorRegistry): CommandArgFn =
  ## `/editor` on the channels; nil when the registry could not be opened.
  if editors.isNil: return nil
  proc(userId: UserId; value: string): Result[string, string] {.gcsafe.} =
    editors.editorCommand(userId, value)

proc offLoopMcpPost*(url, body: string; headers: seq[HttpHeader]):
    Future[Result[HttpResponse, string]] {.async: (raises: []).} =
  ## An MCP POST on the blocking executor, from plain data.
  try:
    return await runOffLoop(mcpHttpPostJob, McpHttpPostJob(url: url, body: body,
      headers: headers, timeoutSec: McpHttpTimeoutSec))
  except CancelledError:
    return err("mcp: cancelled")
  except CatchableError as e:
    return err("mcp: " & e.msg)

proc offLoopMcpToken*(dir, serverUrl: string; env: Environment): McpHttpTokenAsync =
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

proc loadDaemonToolBundle*(cfg: DonkeyConfig; log: Logger): DaemonToolBundle =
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

proc openRouterKey*(env: Environment): string =
  let openRouter = descriptorOr("openrouter")
  if openRouter.envNames.len > 0: env.get(openRouter.envNames[0]) else: ""

proc openRouterStream*(apiKey: string): StreamFn {.nimcall, gcsafe.} =
  ## Runs on the stream thread: the adapter and its closure are built there.
  newOpenRouterAdapter(apiKey).makeStreamFn()

proc buildGlobalProviderBundle*(env: Environment): GlobalProviderBundle =
  let orKey = openRouterKey(env)
  let orAdapter = newOpenRouterAdapter(orKey)
  result.completeFn = if orKey.len > 0: makeProviderFn(orAdapter) else: nil
  result.streamFactory =
    if orKey.len > 0: StreamFactory(build: openRouterStream, credential: orKey,
                                 provider: "openrouter")
    else: StreamFactory()

func routeCostProviderIds*(): seq[string] =
  ## Cost hints cover every provider that has a descriptor.
  for descriptor in providerDescriptors():
    result.add descriptor.id

func defaultMagmaSqlitePath*(home: string): string =
  home / "state" / "magma.sqlite"

func configuredMagmaSqlitePath*(home: string; env: Environment): string =
  when defined(withSqlite):
    env.get("DONKEY_MAGMA_SQLITE_PATH", defaultMagmaSqlitePath(home))
  else:
    env.get("DONKEY_MAGMA_SQLITE_PATH")

proc buildGlobalSearchFn*(memory: MdFileAdapter): SearchFn {.gcsafe.}

proc daemonBacktrail*(cfg: DonkeyConfig): BacktrailPort =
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

proc initDaemonServices*(cfg: DonkeyConfig;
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

proc loadDaemonEnv*(cfg: DonkeyConfig; log: Logger): DaemonEnv =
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
  ## E30.1/W2: modo por número. Inválido avisa e cai para a Cloud API.
  let waMode = parseWhatsAppMode(cfg.env.get("WHATSAPP_MODE"))
  if waMode.isErr:
    log.warn(waMode.error & "; usando a Cloud API")
    result.whatsappMode = wamCloud
  else:
    result.whatsappMode = waMode.get()
  result.gowaBaseUrl = cfg.env.get("WHATSAPP_GOWA_URL")
  result.gowaBasicAuth = cfg.env.get("WHATSAPP_GOWA_BASIC_AUTH")
  result.gowaWebhookSecret = cfg.env.get("WHATSAPP_GOWA_WEBHOOK_SECRET")
  result.gowaDeviceId = cfg.env.get("WHATSAPP_GOWA_DEVICE_ID")
  result.whatsappAllowGroups =
    cfg.env.get("WHATSAPP_ALLOW_GROUPS").strip.toLowerAscii in ["1", "true", "yes"]
  result.operatorUserId = cfg.env.get("DONKEY_OPERATOR_USER_ID")
  block:
    var anyGowa = result.whatsappMode == wamGowa
    for bot in cfg.bots:
      if bot.kind == ckWhatsApp and bot.mode.strip.toLowerAscii == "gowa":
        anyGowa = true
    if anyGowa:
      log.warn("WhatsApp via GOWA (não oficial): o número pode ser deslogado " &
               "ou suspenso a qualquer momento, e o GOWA vê e guarda as " &
               "mensagens e a mídia. Recomendado um número dedicado.")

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

proc daemonGowaConfig*(env: DaemonEnv): GowaConfig =
  ## As settings GOWA do ambiente, no formato que adapter/bots consomem.
  GowaConfig(baseUrl: env.gowaBaseUrl, basicAuth: env.gowaBasicAuth,
             webhookSecret: env.gowaWebhookSecret, deviceId: env.gowaDeviceId,
             allowGroups: env.whatsappAllowGroups)

proc initDaemonAdapters*(cfg: DonkeyConfig; env: DaemonEnv): DaemonAdapters =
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
  if env.whatsappMode == wamGowa:
    let gcfg = daemonGowaConfig(env)
    if gcfg.isComplete:
      result.wa = newGowaWhatsAppAdapter(gcfg.baseUrl, gcfg.basicAuth,
                                         gcfg.deviceId, env.identityPath,
                                         env.whatsappAllowGroups)
    else:
      result.waBotProblems.add "WHATSAPP_MODE=gowa com GOWA incompleto " &
        "(WHATSAPP_GOWA_URL/_BASIC_AUTH/_WEBHOOK_SECRET/_DEVICE_ID); WhatsApp desligado"
  elif env.whatsappAccessToken.len > 0 and env.whatsappPhoneNumberId.len > 0:
    result.wa = newWhatsAppAdapter(env.whatsappAccessToken, env.whatsappPhoneNumberId,
                                   env.identityPath)
  (result.waBots, result.waBotProblems) = buildWhatsAppBots(cfg.bots, result.wa,
                                                            daemonGowaConfig(env))

  # Signal (optional - requires a running signal-cli daemon socket)
  let signalAccount = cfg.env.get("SIGNAL_ACCOUNT").strip()
  if signalAccount.len > 0:
    let rawSock = cfg.env.get("SIGNAL_SOCKET").strip()
    result.signal = newSignalAdapter(
      signalAccount,
      env.identityPath,
      sockPath = if rawSock.len > 0: rawSock else: SignalDefaultSock,
    )

proc envFloatValue*(env: Environment; name: string; default: float): float =
  let raw = env.stripped(name)
  if raw.len == 0:
    return default
  try:
    result = parseFloat(raw)
  except ValueError:
    result = default

proc envSeconds*(env: Environment; name: string; default: int64): int64 =
  ## A positive whole number of seconds from the environment, or `default`.
  let raw = env.stripped(name)
  if raw.len == 0:
    return default
  try:
    let value = parseInt(raw)
    if value > 0: value else: default
  except ValueError:
    default

proc initDaemonRuntime*(home: string; env: Environment): DaemonRuntime =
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

proc initDaemonContext*(cfg: DonkeyConfig;
                       env: DaemonEnv;
                       log: Logger): DaemonContext =
  new(result)
  result.env = env
  result.adapters = initDaemonAdapters(cfg, env)
  result.services = initDaemonServices(cfg, env, log)
  result.runtime = initDaemonRuntime(cfg.home, cfg.env)

proc loadDaemonBootstrap*(cfg: DonkeyConfig;
                         log: Logger): DaemonBootstrap =
  let env = loadDaemonEnv(cfg, log)
  result.memory = env.memory
  result.ctx = initDaemonContext(cfg, env, log)

proc buildGlobalSearchFn*(memory: MdFileAdapter): SearchFn {.gcsafe.} =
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
