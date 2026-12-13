## proactive_runtime — o relógio por pessoa (E22.2).
##
## A cada volta do heartbeat, avalia a janela de cada pessoa
## (`domain/proactive_pure.proactiveWindow`) e persiste o estado mínimo
## para o dia seguinte não recomeçar do zero: contador de fluidas, custo
## do dia, última fluida e se foi respondida. Os disparos (fixos e
## fluidos) são dos E23/E24 — aqui só o relógio anda e o estado sobrevive
## a reinício, no mesmo molde do estado do heartbeat.

import std/[json, os, sequtils, strutils]
import ../core/log
import ../core/pipeops
import ../core/types
import ../domain/proactive_pure
import ../ports/fs
import ../ports/memory
import ./channel_prefs_parse
import ./metrics
import ./task_board
import ../domain/automation/schedule_pure
import ../domain/automation/schedule_view
import ../domain/tasks/task_board_pure
import ../core/security/approval
import ../ports/approval

const ProactiveStateFile* = "memory/proactive-state.json"

proc loadProactiveState*(fs: FsRuntimePort; paddockDir: string): Result[ProactiveState, string] =
  ## Missing/unreadable is a fresh state — asking again is always safe.
  let text = fs.readFile(paddockDir / ProactiveStateFile).valueOr:
    return ok(ProactiveState())
  try:
    let j = parseJson(text)
    ok(ProactiveState(
      dayKey: j{"day_key"}.getStr(""),
      fixedSentKeys: (block:
        var keys: seq[string]
        for k in j{"fixed_sent"}:
          keys.add k.getStr("")
        keys),
      sentFixed: j{"sent_fixed"}.getInt(0),
      sentFluid: j{"sent_fluid"}.getInt(0),
      answeredFluid: j{"answered_fluid"}.getInt(0),
      ignoredFluid: j{"ignored_fluid"}.getInt(0),
      fluidSentToday: j{"fluid_today"}.getInt(0),
      lastFluidAtMs: j{"last_fluid_ms"}.getBiggestInt(0),
      lastFluidAnswered: j{"last_answered"}.getBool(false),
      spentTodayUsd: j{"spent_usd"}.getFloat(0.0),
      answeredStreak: j{"answered_streak"}.getInt(0),
      ignoredStreak: j{"ignored_streak"}.getInt(0),
      watchItems: (block:
        var items: seq[WatchItem]
        for node in j{"watch_items"}:
          items.add WatchItem(id: node{"id"}.getStr(""),
                              text: node{"text"}.getStr(""),
                              createdMs: node{"created_ms"}.getInt(0))
        items),
    ))
  except CatchableError as e:
    err(e.msg)

proc saveProactiveState*(fs: FsRuntimePort; paddockDir: string;
                         state: ProactiveState): Result[void, string] {.gcsafe, raises: [].} =
  ? fs.createDir(paddockDir / "memory")
  fs.writeFile(paddockDir / ProactiveStateFile, $(%* {
    "day_key": state.dayKey,
    "sent_fixed": state.sentFixed,
    "sent_fluid": state.sentFluid,
    "answered_fluid": state.answeredFluid,
    "ignored_fluid": state.ignoredFluid,
    "fixed_sent": state.fixedSentKeys,
    "answered_streak": state.answeredStreak,
    "ignored_streak": state.ignoredStreak,
    "watch_items": state.watchItems.mapIt(%* {"id": it.id, "text": it.text,
                                              "created_ms": it.createdMs}),
    "fluid_today": state.fluidSentToday,
    "last_fluid_ms": state.lastFluidAtMs,
    "last_answered": state.lastFluidAnswered,
    "spent_usd": state.spentTodayUsd,
  }))

proc rollDay*(state: var ProactiveState; todayKey: string) =
  ## Novo dia no fuso da pessoa: zera contadores do dia; a pendência de
  ## resposta atravessa a meia-noite (P-I2 não enfraquece dormindo).
  if state.dayKey == todayKey:
    return
  state.dayKey = todayKey
  state.fluidSentToday = 0
  state.spentTodayUsd = 0.0

proc recordProactiveSent*(fs: FsRuntimePort; paddockDir: string;
                            kind: ProactiveKind): bool {.gcsafe, raises: [].} =
  ## Um disparo aconteceu: conta no estado da pessoa (sobrevive) e no
  ## Prometheus. False = estado não pôde ser gravado (o envio aconteceu
  ## mesmo assim — quem chama decide se isso importa).
  var state = loadProactiveState(fs, paddockDir).valueOr(ProactiveState())
  case kind
  of pkFixed: inc state.sentFixed
  of pkFluid:
    inc state.sentFluid
    inc state.fluidSentToday
    state.lastFluidAtMs = epochMs()
    state.lastFluidAnswered = false
  recordProactiveSent(proactiveKindName(kind))
  saveProactiveState(fs, paddockDir, state).isOk

proc recordProactiveAnswered*(fs: FsRuntimePort; paddockDir: string;
                              kind: ProactiveKind): bool {.gcsafe, raises: [].} =
  ## A pessoa respondeu desde a última fluida: destrava a próxima (P-I2) e
  ## conta a resposta para o aprendizado (E24.4) e as métricas.
  var state = loadProactiveState(fs, paddockDir).valueOr(ProactiveState())
  if kind == pkFluid:
    state.lastFluidAnswered = true
    inc state.answeredFluid
    inc state.answeredStreak
    state.ignoredStreak = 0
  recordProactiveAnswered(proactiveKindName(kind))
  saveProactiveState(fs, paddockDir, state).isOk

func formatProactiveInsights*(state: ProactiveState): string =
  ## A seção do /insights: vazia quando nada foi mandado ainda.
  if state.sentFixed + state.sentFluid + state.answeredFluid +
     state.ignoredFluid == 0:
    return ""
  "Proactive messages: " & $state.sentFixed & " fixed sent, " &
    $state.sentFluid & " fluid sent, " & $state.answeredFluid &
    " answered, " & $state.ignoredFluid & " ignored."

proc addWatchItem*(fs: FsRuntimePort; paddockDir: string; text: string;
                       nowMs: int64): Result[WatchItem, string] {.gcsafe, raises: [].} =
  ## Persiste um "me avisa se…" (E24.1). Texto vazio não entra.
  let trimmed = text.strip
  if trimmed.len == 0:
    return err("o aviso precisa de um texto")
  var state = loadProactiveState(fs, paddockDir).valueOr(ProactiveState())
  let item = WatchItem(id: "w-" & $nowMs & "-" & $state.watchItems.len,
                       text: trimmed, createdMs: nowMs)
  state.watchItems.add item
  discard saveProactiveState(fs, paddockDir, state)
  ok(item)

proc watchItemsOf*(fs: FsRuntimePort; paddockDir: string): seq[WatchItem] {.gcsafe, raises: [].} =
  loadProactiveState(fs, paddockDir).valueOr(ProactiveState()).watchItems

proc removeWatchItem*(fs: FsRuntimePort; paddockDir: string; id: string): bool {.gcsafe, raises: [].} =
  var state = loadProactiveState(fs, paddockDir).valueOr(ProactiveState())
  let before = state.watchItems.len
  state.watchItems = state.watchItems.filterIt(it.id != id)
  if state.watchItems.len == before:
    return false
  discard saveProactiveState(fs, paddockDir, state)
  true

proc noteUserSpoke*(fs: FsRuntimePort; paddockDir: string; nowMs: int64): bool
    {.gcsafe, raises: [].} =
  ## A pessoa falou: a fluida pendente (se havia) foi respondida — destrava
  ## a próxima e conta para as métricas e o aprendizado (E24.4). Chamado no
  ## início do turno pelo orquestrador. False = nada pendente.
  discard nowMs
  let state = loadProactiveState(fs, paddockDir).valueOr(ProactiveState())
  if state.lastFluidAtMs == 0 or state.lastFluidAnswered:
    return false
  discard recordProactiveAnswered(fs, paddockDir, pkFluid)
  true

proc tzNameOf(userMd: string): string =
  ## O valor bruto da linha Timezone do USER.md ("" quando não há).
  for line in userMd.splitLines:
    if "timezone" in line.toLowerAscii:
      let colon = line.find(':')
      if colon >= 0:
        return line[colon + 1 .. ^1].strip(leading = true, trailing = false,
                                           chars = {'*', ' '})
  ""

type ProactiveSendFn* = proc(userId: UserId; text: string):
    Result[void, string] {.gcsafe, raises: [].}
  ## Entrega uma proativa à pessoa (o canal é resolvido por quem chama).

type FluidDecision* = object
  ## O que o decisor (E24.2) decidiu sobre um item vigiado: a mensagem a
  ## enviar ("" = nada a avisar agora) e o custo da avaliação em USD.
  text*:    string
  costUsd*: float

type FluidDeciderFn* = proc(userId: UserId; watchText: string): FluidDecision
    {.gcsafe, raises: [].}
  ## Avalia UM item vigiado: texto pronto para enviar ou vazio. A produção
  ## injeta o modelo auxiliar barato (session_bootstrap.buildFluidDecider);
  ## sem decisor injetado, nenhuma fluida sai.

proc evaluateProactive*(fs: FsRuntimePort; memory: MemoryRuntimePort;
                        paddocksDir: string; instanceEnabled: bool;
                        defaultTzMin: int; nowMs: int64;
                        schedules: seq[ScheduleViewRecord] = @[];
                        send: ProactiveSendFn = nil;
                        approvals: ApprovalStorePort = ApprovalStorePort();
                        fluidDecider: FluidDeciderFn = nil;
                        costCapUsd: float = DefaultCostCapUsd;
                        log: Logger = newLogger("proactive.runtime")): int {.gcsafe, raises: [].} =
  ## Uma volta do relógio: para cada pessoa, resolve o fuso, vira o dia se
  ## preciso (e persiste), e avalia a janela. Devolve quantas pessoas
  ## foram avaliadas. Instância desligada: ninguém, nada tocado.
  if not instanceEnabled:
    return 0
  let entries = fs.listDir(paddocksDir).valueOr:
    log.warn("proactive: cannot list " & paddocksDir & ": " & error)
    return 0
  for entry in entries:
    if entry.kind != fekDir:
      continue
    let paddockDir = entry.path
    let userId = extractFilename(paddockDir)
    let ctx = memory.loadContext(UserId(userId))
    let prefs = parseChannelPrefs(ctx.preferencesMd)
    let tzName = tzNameOf(ctx.userMd)
    var tzData = ""
    if tzName.len > 0 and parseUtcOffset(tzName) == TzUnknown and
       tzName.allCharsInSet({'a'..'z', 'A'..'Z', '0'..'9', '/', '_', '+', '-'}):
      tzData = fs.readFile("/usr/share/zoneinfo/" & tzName).valueOr("")
    let tzMin = userTimezoneOffsetMin(ctx.userMd, nowMs div 1000, tzData,
                                      defaultTzMin)
    var state = loadProactiveState(fs, paddockDir).valueOr(ProactiveState())
    let todayKey = localDayKey(nowMs, tzMin)
    let rolled = state.dayKey != todayKey
    if rolled:
      rollDay(state, todayKey)
      discard saveProactiveState(fs, paddockDir, state)
    ## E24.2: fluida de ontem sem resposta virou ignorada (consumida) —
    ## antes da janela, para ela reabrir nesta volta.
    if state.lastFluidAtMs > 0 and not state.lastFluidAnswered and
       nowMs - state.lastFluidAtMs >= 86400_000:
      state.lastFluidAnswered = true
      inc state.ignoredFluid
      inc state.ignoredStreak
      state.answeredStreak = 0
      recordProactiveIgnored(proactiveKindName(pkFluid))
      discard saveProactiveState(fs, paddockDir, state)
    let proactivePrefs = ProactivePrefs(
      enabled: prefs.proactive,
      workStartHour: prefs.proactiveStartHour,
      workEndHour: prefs.proactiveEndHour,
      weekdaysOnly: true,
      fluidCap: effectiveFluidCap(prefs.proactiveCap, state),
      sensitiveFree: prefs.proactiveSensitiveFree)
    let window = proactiveWindow(nowMs, tzMin, proactivePrefs, state,
                                 isWhatsAppCloud = false, lastUserMsgAtMs = 0,
                                 costCapUsd = costCapUsd)
    if window.fixedOpen or window.fluidOpen:
      recordProactiveWindowOpen()
    log.debug("proactive " & userId & ": fixed=" & $window.fixedOpen &
              " fluid=" & $window.fluidOpen & " reason=" & $window.reason)
    ## E23.1: gatilhos fixos de prazo/lembrete vencendo hoje ou amanhã —
    ## uma vez por chave, só com a janela de fixos aberta.
    if window.fixedOpen and send != nil:
      let tomorrowKey = localDayKey(nowMs + 86400_000, tzMin)
      var changed = false
      proc announce(key, text: string): bool =
        if key in state.fixedSentKeys:
          return false
        if send(UserId(userId), text).isErr:
          return false
        state.fixedSentKeys.add key
        inc state.sentFixed
        recordProactiveSent(proactiveKindName(pkFixed))
        changed = true
        true
      let board = try:
        loadBoard(fs, paddockDir).valueOr(newBoard())
      except CatchableError:  ## effect boundary: callee raises are unannotated
        newBoard()
      for task in board.tasks:
        if task.state == tsDone or task.dueMs == 0:
          continue
        let dueDay = localDayKey(task.dueMs, tzMin)
        if dueDay != todayKey and dueDay != tomorrowKey:
          continue
        discard announce("task:" & task.id & ":" & dueDay,
          "Amanhã vence: \"" & task.title & "\". Quer que eu te lembre de manhã?")
      for record in schedules:
        let spec = record.spec
        if spec.userId != userId or not spec.enabled:
          continue
        let next = nextRunAfterMs(spec, nowMs)
        if next.isNone:
          continue
        let dueDay = localDayKey(next.get(), tzMin)
        if dueDay != todayKey and dueDay != tomorrowKey:
          continue
        let payloadLines = spec.payload.splitLines
        let firstLine = if payloadLines.len > 0: payloadLines[0].strip else: "" 
        discard announce("sched:" & spec.id & ":" & dueDay,
          "Amanhã tem: " & firstLine & ". Quer que eu te lembre de manhã?")
      ## E23.2: aprovação parada há mais de 3h vira gatilho fixo (uma vez);
      ## marcar como lembrada suprime o lembrete do A5(b) — um aviso só.
      if approvals.listPending != nil and approvals.markReminded != nil:
        let pending = approvals.listPending(userId).valueOr(@[])
        for request in pending:
          if request.remindedAtMs > 0:
            continue
          if nowMs - request.createdAtMs < ApprovalReminderMs:
            continue
          let text = approvalFirstLine(request) &
            "\nAinda esperando a sua confirmação — responda sim ou não."
          if announce("approval:" & request.id, text):
            discard approvals.markReminded(request.id, nowMs)
      ## E23.3: tarefa de agente terminada hoje é avisada uma vez (a pessoa
      ## não estava na conversa do agente; o resultado está no quadro).
      for task in board.tasks:
        if task.state != tsDone or task.doneMs == 0:
          continue
        if not task.assignee.startsWith("@"):
          continue
        if task.doneMs > nowMs or nowMs - task.doneMs > 86400_000:
          continue
        var text = "A tarefa \"" & task.title & "\" terminou"
        if task.notes.len > 0:
          let noteLines = task.notes[^1].text.splitLines
          let note = if noteLines.len > 0: noteLines[0].strip else: ""
          if note.len > 0:
            text.add ": " & (if note.len > 160: note[0 ..< 160] & "…" else: note)
        text.add ". O resultado está no quadro de tarefas."
        discard announce("agenttask:" & task.id & ":" & $task.doneMs, text)
      ## E24.2: a fluida roda depois dos fixos, um item por vez, só com a
      ## janela fluida aberta (teto, custo e espera de resposta já estão
      ## na janela). O custo da avaliação conta mesmo quando não avisa.
      if window.fluidOpen and fluidDecider != nil and
         state.watchItems.len > 0:
        let item = state.watchItems[0]
        let decision = fluidDecider(UserId(userId), item.text)
        state.spentTodayUsd += max(decision.costUsd, 0.0)
        changed = true
        let text = decision.text.strip
        if text.len > 0 and send(UserId(userId), text).isOk:
          state.watchItems = state.watchItems[1 .. ^1]
          inc state.sentFluid
          inc state.fluidSentToday
          state.lastFluidAtMs = nowMs
          state.lastFluidAnswered = false
          recordProactiveSent(proactiveKindName(pkFluid))
      if changed:
        discard saveProactiveState(fs, paddockDir, state)
    inc result
