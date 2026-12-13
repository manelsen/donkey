## proactive_pure — a janela da proatividade (E22.1, P1–P8).
##
## O código abre a janela; o modelo decide dentro dela (E24.2). Esta
## função só responde "agora pode falar?" para gatilhos fixos e para
## fluidas, com o relógio e o fuso injetados: desligada (instância ou
## pessoa), fora do horário de trabalho, acima do teto do dia, acima do
## teto de custo, uma fluida ainda sem resposta, ou WhatsApp Cloud fora
## da janela de 24h — cada uma fecha a sua porta. Puro: nenhum I/O.

type
  ProactivePrefs* = object
    enabled*:         bool   ## a pessoa entrou, com a instância ligada (P2)
    workStartHour*:   int    ## hora local de abertura (0–23)
    workEndHour*:     int    ## hora local de fecho, exclusiva (0–24)
    weekdaysOnly*:    bool   ## seg–sex no fuso da pessoa (P4)
    fluidCap*:        int    ## teto de fluidas/dia aprendido, 1–4 (P3)
    sensitiveFree*:   bool   ## /proativo assuntos livres (P6; usado no E24)

  ProactiveState* = object
    fluidSentToday*:    int     ## fluidas já mandadas hoje (fuso da pessoa)
    lastFluidAtMs*:     int64   ## última fluida; 0 = nunca
    lastFluidAnswered*: bool    ## a pessoa respondeu desde a última fluida
    spentTodayUsd*:     float   ## custo proativo de hoje (P8)

  ProactiveCloseReason* = enum
    pwrOpen
    pwrOff              ## instância ou pessoa desligada
    pwrOutsideHours     ## fora do horário de trabalho dela
    pwrWeekend          ## fim de semana com weekdaysOnly
    pwrCapReached       ## teto de fluidas do dia
    pwrAwaitingReply    ## a última fluida ainda não foi respondida
    pwrCostCap          ## teto de custo diário
    pwrWhatsAppWindow   ## Cloud API fora das 24h da última mensagem dela

  ProactiveWindow* = object
    fixedOpen*: bool
    fluidOpen*: bool
    reason*:    ProactiveCloseReason
      ## O motivo pelo qual a porta mais fechada fechou (fixos têm
      ## precedência de leitura: se os fixos estão fechados, é este).

const
  DefaultFluidCap* = 3
  DefaultCostCapUsd* = 0.05

func defaultProactivePrefs*(): ProactivePrefs =
  ProactivePrefs(enabled: false, workStartHour: 9, workEndHour: 18,
                 weekdaysOnly: true, fluidCap: DefaultFluidCap,
                 sensitiveFree: false)

func floorDiv(a, b: int64): int64 =
  ## Divisão inteira para baixo (o relógio não anda para trás no resto).
  result = a div b
  if (a mod b != 0) and ((a < 0) != (b < 0)):
    dec result

func proactiveWindow*(nowMs: int64; tzOffsetMin: int;
                      prefs: ProactivePrefs; state: ProactiveState;
                      isWhatsAppCloud: bool; lastUserMsgAtMs: int64;
                      costCapUsd: float): ProactiveWindow =
  ## A janela agora, no fuso da pessoa (`tzOffsetMin` minutos a leste de UTC).
  if not prefs.enabled:
    return ProactiveWindow(fixedOpen: false, fluidOpen: false, reason: pwrOff)
  if isWhatsAppCloud and
     (lastUserMsgAtMs <= 0 or nowMs - lastUserMsgAtMs > 24 * 3600 * 1000):
    return ProactiveWindow(fixedOpen: false, fluidOpen: false,
                           reason: pwrWhatsAppWindow)
  let localSec = nowMs div 1000 + int64(tzOffsetMin) * 60
  let days = floorDiv(localSec, 86_400)
  let secOfDay = localSec - days * 86_400
  let hour = int(secOfDay div 3600)
  ## 1970-01-01 foi quinta-feira: com 0 = domingo, o índice é (days + 4) mod 7.
  let weekday = int(((days + 4) mod 7 + 7) mod 7)
  if prefs.weekdaysOnly and weekday in {0, 6}:
    return ProactiveWindow(fixedOpen: false, fluidOpen: false, reason: pwrWeekend)
  let startHour = if prefs.workStartHour in 0 .. 23: prefs.workStartHour else: 9
  var endHour = prefs.workEndHour
  if endHour notin 1 .. 24: endHour = 18
  if hour < startHour or hour >= endHour:
    return ProactiveWindow(fixedOpen: false, fluidOpen: false,
                           reason: pwrOutsideHours)
  result = ProactiveWindow(fixedOpen: true, fluidOpen: true, reason: pwrOpen)
  let cap = if prefs.fluidCap in 1 .. 4: prefs.fluidCap else: DefaultFluidCap
  if state.fluidSentToday >= cap:
    result.fluidOpen = false
    result.reason = pwrCapReached
  elif state.fluidSentToday > 0 and not state.lastFluidAnswered:
    result.fluidOpen = false
    result.reason = pwrAwaitingReply
  elif costCapUsd > 0 and state.spentTodayUsd >= costCapUsd:
    result.fluidOpen = false
    result.reason = pwrCostCap
