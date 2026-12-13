## proactive_pure — a janela da proatividade (E22.1, P1–P8).
##
## O código abre a janela; o modelo decide dentro dela (E24.2). Esta
## função só responde "agora pode falar?" para gatilhos fixos e para
## fluidas, com o relógio e o fuso injetados: desligada (instância ou
## pessoa), fora do horário de trabalho, acima do teto do dia, acima do
## teto de custo, uma fluida ainda sem resposta, ou WhatsApp Cloud fora
## da janela de 24h — cada uma fecha a sua porta. Puro: nenhum I/O.

import std/strutils

type
  ProactivePrefs* = object
    enabled*:         bool   ## a pessoa entrou, com a instância ligada (P2)
    workStartHour*:   int    ## hora local de abertura (0–23)
    workEndHour*:     int    ## hora local de fecho, exclusiva (0–24)
    weekdaysOnly*:    bool   ## seg–sex no fuso da pessoa (P4)
    fluidCap*:        int    ## teto de fluidas/dia aprendido, 1–4 (P3)
    sensitiveFree*:   bool   ## /proativo assuntos livres (P6; usado no E24)

  ProactiveKind* = enum
    pkFixed    ## gatilho fixo: prazo, aprovação esquecida, tarefa terminada
    pkFluid    ## fluida: assunto puxado pelo decisor (E24)

  WatchItem* = object
    ## Um "me avisa se…" da pessoa (E24.1): o decisor (E24.2) avalia o
    ## texto dentro da janela fluida; consumido quando avisado.
    id*:        string
    text*:      string
    createdMs*: int64

  ProactiveState* = object
    dayKey*:            string  ## dia local corrente do contador ("2027-01-05")
    sentFixed*:         int     ## fixas mandadas (acumulado, para o /insights)
    fixedSentKeys*:     seq[string]  ## chaves dos gatilhos fixos já anunciados (uma vez)
    sentFluid*:         int     ## fluidas mandadas (acumulado)
    answeredFluid*:     int     ## fluidas respondidas (acumulado)
    ignoredFluid*:      int     ## fluidas sem resposta até a próxima (acumulado)
    fluidSentToday*:    int     ## fluidas já mandadas hoje (fuso da pessoa)
    lastFluidAtMs*:     int64   ## última fluida; 0 = nunca
    lastFluidAnswered*: bool    ## a pessoa respondeu desde a última fluida
    spentTodayUsd*:     float   ## custo proativo de hoje (P8)
    watchItems*:        seq[WatchItem]  ## itens "me avisa se…" aguardando (E24.1)
    answeredStreak*:    int     ## fluidas respondidas em sequência (E24.4)
    ignoredStreak*:     int     ## fluidas ignoradas em sequência (E24.4)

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

func decisionCostUsd*(tokens: int; per1mUsd: float): float =
  ## Estimativa do custo de uma avaliação do decisor (E24.3): tokens
  ## (entrada+saída) x taxa configurada por 1M de tokens. Taxa 0 = sem
  ## estimativa (o teto então nunca fecha pela janela — configuração do
  ## operador, registrada como 0).
  if tokens <= 0 or per1mUsd <= 0:
    return 0.0
  float(tokens) * per1mUsd / 1_000_000.0

const
  DefaultFluidCap* = 3
  DefaultCostCapUsd* = 0.05

  TzUnknown* = -999999
    ## Sentinela de fuso não resolvido (nenhum offset real chega perto dele).

func effectiveFluidCap*(baseCap: int; state: ProactiveState): int =
  ## E24.4/P3: três fluidas boas seguidas sobem o teto um degrau; três
  ## ignoradas descem. Sempre entre 1 e 4 (o teto da pessoa é o centro).
  let base = if baseCap in 1 .. 4: baseCap else: DefaultFluidCap
  let adjusted = base +
    (if state.answeredStreak >= 3: 1
     elif state.ignoredStreak >= 3: -1
     else: 0)
  max(1, min(4, adjusted))

func defaultProactivePrefs*(): ProactivePrefs =
  ProactivePrefs(enabled: false, workStartHour: 9, workEndHour: 18,
                 weekdaysOnly: true, fluidCap: DefaultFluidCap,
                 sensitiveFree: false)

func floorDiv(a, b: int64): int64 =
  ## Divisão inteira para baixo (o relógio não anda para trás no resto).
  result = a div b
  if (a mod b != 0) and ((a < 0) != (b < 0)):
    dec result

func parseUtcOffset*(text: string): int =
  ## "UTC-3", "GMT+5:30", "-03:00", "UTC" → minutos; resto → `TzUnknown`.
  var t = text.strip.toUpperAscii
  if t.startsWith("UTC"):
    t = t[3 .. ^1].strip
  elif t.startsWith("GMT"):
    t = t[3 .. ^1].strip
  if t.len == 0 and text.strip.len > 0:
    return 0
  if t.len < 2 or t[0] notin {'+', '-'}:
    return TzUnknown
  let sign = if t[0] == '-': -1 else: 1
  let rest = t[1 .. ^1]
  let parts = rest.split(':')
  if parts.len > 2:
    return TzUnknown
  for p in parts:
    if p.len == 0 or not p.allCharsInSet({'0'..'9'}):
      return TzUnknown
  var hours = 0
  var mins = 0
  try:
    hours = parseInt(parts[0])
    if parts.len > 1: mins = parseInt(parts[1])
  except ValueError:
    return TzUnknown
  if hours > 14 or mins > 59:
    return TzUnknown
  sign * (hours * 60 + mins)

func be32(data: string; at: int): int32 =
  ## Bitcast, não conversão: tempos de transição pré-1970 são int32
  ## negativos legítimos — a conversão checada estoura com RangeDefect.
  result = cast[int32](uint32(data[at]) shl 24 or uint32(data[at + 1]) shl 16 or
                       uint32(data[at + 2]) shl 8 or uint32(data[at + 3]))

func tzOffsetMinutesAt*(data: string; epochSec: int64): int =
  ## Offset (minutos) de um TZif do sistema no instante dado; `TzUnknown`
  ## quando os bytes não são um TZif legível. Lê v1 e v2 (tempos de 64 bits).
  if data.len < 44 or data[0 ..< 4] != "TZif":
    return TzUnknown
  let version = data[4]
  var timecnt = int(be32(data, 32))
  var typecnt = int(be32(data, 36))
  var charcnt = int(be32(data, 40))
  var leapcnt = int(be32(data, 28))
  var ttisstdcnt = int(be32(data, 24))
  var ttisutcnt = int(be32(data, 20))
  var blockStart = 44
  var wide = false
  if version != '\0':
    # Pula o bloco v1 inteiro para o cabeçalho v2 que vem depois dele.
    let v1Size = timecnt * 4 + timecnt + typecnt * 6 + charcnt +
                 leapcnt * 8 + ttisstdcnt + ttisutcnt
    let v2 = blockStart + v1Size
    if v2 + 44 > data.len or data[v2 ..< v2 + 4] != "TZif":
      return TzUnknown
    timecnt = int(be32(data, v2 + 32))
    typecnt = int(be32(data, v2 + 36))
    charcnt = int(be32(data, v2 + 40))
    leapcnt = int(be32(data, v2 + 28))
    ttisstdcnt = int(be32(data, v2 + 24))
    ttisutcnt = int(be32(data, v2 + 20))
    blockStart = v2 + 44
    wide = true
  let timeSize = if wide: 8 else: 4
  let transStart = blockStart
  let idxStart = transStart + timecnt * timeSize
  let typesStart = idxStart + timecnt
  if typesStart + typecnt * 6 > data.len or typecnt == 0:
    return TzUnknown
  var chosen = 0
  var found = false
  for i in 0 ..< timecnt:
    let tval =
      if wide:
        var v: int64 = 0
        for k in 0 ..< 8:
          v = (v shl 8) or int64(uint8(data[transStart + i * 8 + k]))
        if v >= (1'i64 shl 62) and v < (1'i64 shl 63):
          v -= (1'i64 shl 63)
        v
      else:
        int64(be32(data, transStart + i * 4))
    if tval <= epochSec:
      chosen = int(uint8(data[idxStart + i]))
      found = true
    else:
      break
  if not found:
    chosen = 0
  if chosen < 0 or chosen >= typecnt:
    return TzUnknown
  int(be32(data, typesStart + chosen * 6) div 60)

func userTimezoneOffsetMin*(userMd: string; nowSec: int64; tzData: string;
                            defaultMin: int): int =
  ## O fuso da pessoa como o `USER.md` o declara (`- **Timezone:** ...`):
  ## offset numérico direto; nome de zona resolvido no TZif correspondente
  ## (bytes lidos pelo chamador); sem nada disso, o padrão da instância.
  for line in userMd.splitLines:
    let lowered = line.toLowerAscii
    if "timezone" in lowered:
      let colon = line.find(':')
      if colon < 0: continue
      ## O rótulo vem em negrito (`**Timezone:** UTC-3`): o primeiro `:`
      ## é o do rótulo e o valor carrega o `**` de fecho — limpa ambos.
      let value = line[colon + 1 .. ^1].strip(leading = true, trailing = false,
                                              chars = {'*', ' '})
      let numeric = parseUtcOffset(value)
      if numeric != TzUnknown:
        return numeric
      if tzData.len > 0:
        let fromTzif = tzOffsetMinutesAt(tzData, nowSec)
        if fromTzif != TzUnknown:
          return fromTzif
      return defaultMin
  defaultMin

func localDayKey*(nowMs: int64; tzOffsetMin: int): string =
  ## "YYYY-MM-DD" local (para o rollover do contador diário).
  let localSec = nowMs div 1000 + int64(tzOffsetMin) * 60
  let days = floorDiv(localSec, 86_400)
  # civil_from_days (Hinnant): days desde 1970-01-01 para y/m/d.
  let z = days + 719_468
  let era = floorDiv(z, 146_097)
  let doe = z - era * 146_097
  let yoe = (doe - doe div 1460 + doe div 36524 - doe div 146096) div 365
  var y = yoe + era * 400
  let doy = doe - (365 * yoe + yoe div 4 - yoe div 100)
  let mp = (5 * doy + 2) div 153
  let d = doy - (153 * mp + 2) div 5 + 1
  let m = if mp < 10: mp + 3 else: mp - 9
  if m <= 2: inc y
  $y & "-" & (if m < 10: "0" else: "") & $m & "-" & (if d < 10: "0" else: "") & $d

func proactiveKindName*(kind: ProactiveKind): string =
  case kind
  of pkFixed: "fixed"
  of pkFluid: "fluid"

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
