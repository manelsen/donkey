## gateway_startup — optional inbound gateway/webhook startup for the daemon.
##
## Composition-root code extracted from `src/donkey.nim`; it is not app logic
## and may reference concrete adapters.
##
## Each proc is a no-op when its channel credentials are absent, so the daemon
## can start every transport unconditionally.

import std/[net, os, strutils]
import donkey/core/log
import donkey/core/pipeops
import donkey/ports/http
import donkey/adapters/channel/discord
import donkey/adapters/channel/wecom
import donkey/adapters/channel/wechat
import donkey/adapters/channel/feishu
import donkey/adapters/channel/slack
import donkey/adapters/channel/slack_socket
import donkey/adapters/channel/dingtalk
import donkey/adapters/channel/matrix
import donkey/adapters/channel/whatsapp
import donkey/adapters/channel/qq_channel
import donkey/adapters/webhook/webhook_receiver
import donkey/domain/channels/qq_pure
import donkey/adapters/http/std_http
import donkey/adapters/channel/mattermost_socket
import donkey/adapters/channel/mattermost
import ./daemon_types

proc startOptionalDiscordGateway*(dcAdapter: var DiscordAdapter;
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

proc startOptionalWeComGateway*(wecomCorpId: string; log: Logger) =
  ## Inbound arrives through the shared webhook receiver (/webhook/wecom).
  if wecomCorpId.len == 0:
    log.info("WECOM_CORP_ID not set — WeCom disabled")
    return
  log.info("WeCom enabled; callbacks on the webhook receiver at " & WeComPath)

proc startOptionalFeishuGateway*(fsAdapter: var FeishuAdapter;
                                feishuAppId: string;
                                log: Logger) =
  if feishuAppId.len == 0:
    log.info("FEISHU_APP_ID not set — Feishu disabled")
    return

  fsAdapter.startGateway()
  log.info("Feishu WebSocket gateway started")

proc startOptionalWeChatGateway*(wechatAppId: string; log: Logger) =
  ## Inbound arrives through the shared webhook receiver (/webhook/wechat).
  if wechatAppId.len == 0:
    log.info("WECHAT_APP_ID not set — WeChat disabled")
    return
  log.info("WeChat enabled; callbacks on the webhook receiver at " & WeChatPath)

proc mattermostSocketHttp*(): HttpRuntimePort {.nimcall, gcsafe.} =
  ## Built on the Mattermost socket thread (see MattermostHttpFactory).
  newStdHttpAdapter(timeout = 15, maxRetries = 2,
                    circuitBreaker = false).toRuntimePort()

proc startOptionalMattermostGateway*(url, token: string; asProcess: bool; log: Logger) =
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

proc startOptionalSlackGateway*(slAdapter: var SlackAdapter;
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

proc startOptionalDingTalkGateway*(dtAdapter: var DingTalkAdapter;
                                  dingTalkAppKey: string;
                                  log: Logger) =
  if dingTalkAppKey.len == 0:
    log.info("DINGTALK_APP_KEY not set — DingTalk disabled")
    return

  dtAdapter.openQueue()
  log.info("DingTalk gateway started")

proc startOptionalMatrixGateway*(mxAdapter: var MatrixAdapter;
                                configured: bool;
                                log: Logger) =
  if not configured:
    log.info("MATRIX_HOMESERVER/MATRIX_BOT_USER_ID/MATRIX_ACCESS_TOKEN not set — Matrix disabled")
    return

  mxAdapter.startGateway()
  log.info("Matrix gateway started")

proc startOptionalWhatsAppGateway*(waAdapter: var WhatsAppAdapter;
                                  accessToken: string;
                                  phoneNumberId: string;
                                  log: Logger) =
  if accessToken.len == 0 or phoneNumberId.len == 0:
    log.info("WHATSAPP_ACCESS_TOKEN/WHATSAPP_PHONE_NUMBER_ID not set — WhatsApp disabled")
    return

  waAdapter.openQueue()
  log.info("WhatsApp webhook queue started")

proc startOptionalWebhookReceiver*(env: DaemonEnv; qqOneBot: bool; log: Logger;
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
    whatsappGowaWebhookSecret: env.gowaWebhookSecret,
    whatsappGowaAllowGroups: env.whatsappAllowGroups,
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

proc startOptionalQQGateway*(qqAdapter: var QQChannelAdapter;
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
