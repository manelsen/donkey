## Core types — no external imports, all func.
## Everything else in the project builds on these.

type
  UserId*    = distinct string
  SessionId* = distinct string

  ChannelKind* = enum
    ## Identifies which messaging channel a message arrived on / should be sent to.
    ckTelegram, ckDiscord, ckWeCom, ckWeChat, ckQQ, ckFeishu, ckSlack, ckWhatsApp,
    ckSignal, ckDingTalk, ckMatrix, ckEmail, ckCli, ckLine, ckTeams, ckMattermost, ckSms, ckIrc, ckGoogleChat, ckNtfy, ckSimplex, ckBlueBubbles

  ChannelPrefs* = object
    ## User preferences for a channel. Defined in core so app/domain can use it
    ## without depending on the adapter. Parsing lives in adapters/channel/.
    provider*:  string
    model*:     string
    thinking*:  string
    budget*:    string
    reasoning*: string  ## "on" | "off"
    voice*:     bool    ## /voz: respostas como nota de voz (E19.1)
    transcript*: bool   ## /transcricao: devolver a transcrição dos áudios da pessoa
    length*:    string  ## "normal" | "short" | "long" (/curto, /longo)
    proactive*: bool    ## proatividade ligada para esta pessoa (E22.3)
    proactiveStartHour*: int  ## janela de trabalho: abertura (E22.3)
    proactiveEndHour*:   int  ## janela de trabalho: fecho exclusivo
    proactiveCap*:       int  ## teto aprendido de fluidas/dia (1–4, P3)
    proactiveSensitiveFree*: bool  ## /proativo assuntos livres (P6)

func defaultChannelPrefs*(): ChannelPrefs =
  ChannelPrefs(
    provider: "zai-coding",
    model: "",
    thinking: "off",
    budget: "balanced",
    reasoning: "on",
    length: "normal",
    proactiveStartHour: 9,
    proactiveEndHour: 18,
    proactiveCap: 3
  )

type
  LogLevel* = enum
    lvlDebug, lvlInfo, lvlWarn, lvlError, lvlFatal

# ── LogLevel helpers ──────────────────────────────────────────────────────────

func `$`*(l: LogLevel): string =
  case l
  of lvlDebug: "debug"
  of lvlInfo:  "info"
  of lvlWarn:  "warn"
  of lvlError: "error"
  of lvlFatal: "fatal"

func parseLogLevel*(s: string): LogLevel =
  ## Unknown strings default to info (never crash on bad config).
  case s
  of "debug": lvlDebug
  of "warn":  lvlWarn
  of "error": lvlError
  of "fatal": lvlFatal
  else:       lvlInfo

# ── UserId / SessionId helpers ────────────────────────────────────────────────

func `$`*(id: UserId): string    {.borrow.}
func `==`*(a, b: UserId): bool   {.borrow.}
func `$`*(id: SessionId): string  {.borrow.}
func `==`*(a, b: SessionId): bool {.borrow.}

func `$`*(k: ChannelKind): string =
  case k
  of ckTelegram: "telegram"
  of ckDiscord:  "discord"
  of ckWeCom:    "wecom"
  of ckWeChat:   "wechat"
  of ckQQ:       "qq"
  of ckFeishu:   "feishu"
  of ckSlack:      "slack"
  of ckWhatsApp:   "whatsapp"
  of ckSignal:     "signal"
  of ckDingTalk:   "dingtalk"
  of ckMatrix:     "matrix"
  of ckEmail:      "email"
  of ckCli:        "cli"
  of ckLine:       "line"
  of ckTeams:      "teams"
  of ckMattermost: "mattermost"
  of ckSms:        "sms"
  of ckIrc:        "irc"
  of ckGoogleChat: "google-chat"
  of ckNtfy:       "ntfy"
  of ckSimplex:    "simplex"
  of ckBlueBubbles: "bluebubbles"
