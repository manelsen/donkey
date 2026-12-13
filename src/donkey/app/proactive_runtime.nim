## proactive_runtime — o relógio por pessoa (E22.2).
##
## A cada volta do heartbeat, avalia a janela de cada pessoa
## (`domain/proactive_pure.proactiveWindow`) e persiste o estado mínimo
## para o dia seguinte não recomeçar do zero: contador de fluidas, custo
## do dia, última fluida e se foi respondida. Os disparos (fixos e
## fluidos) são dos E23/E24 — aqui só o relógio anda e o estado sobrevive
## a reinício, no mesmo molde do estado do heartbeat.

import std/[json, os, strutils]
import ../core/log
import ../core/pipeops
import ../core/types
import ../domain/media/inbound_pure
import ../domain/proactive_pure
import ../ports/fs
import ../ports/memory
import ./channel_prefs_parse

const ProactiveStateFile* = "memory/proactive-state.json"

proc loadProactiveState*(fs: FsRuntimePort; paddockDir: string): Result[ProactiveState, string] =
  ## Missing/unreadable is a fresh state — asking again is always safe.
  let text = fs.readFile(paddockDir / ProactiveStateFile).valueOr:
    return ok(ProactiveState())
  try:
    let j = parseJson(text)
    ok(ProactiveState(
      dayKey: j{"day_key"}.getStr(""),
      fluidSentToday: j{"fluid_today"}.getInt(0),
      lastFluidAtMs: j{"last_fluid_ms"}.getBiggestInt(0),
      lastFluidAnswered: j{"last_answered"}.getBool(false),
      spentTodayUsd: j{"spent_usd"}.getFloat(0.0),
    ))
  except CatchableError as e:
    err(e.msg)

proc saveProactiveState*(fs: FsRuntimePort; paddockDir: string;
                         state: ProactiveState): Result[void, string] {.gcsafe, raises: [].} =
  ? fs.createDir(paddockDir / "memory")
  fs.writeFile(paddockDir / ProactiveStateFile, $(%* {
    "day_key": state.dayKey,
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

proc tzNameOf(userMd: string): string =
  ## O valor bruto da linha Timezone do USER.md ("" quando não há).
  for line in userMd.splitLines:
    if "timezone" in line.toLowerAscii:
      let colon = line.find(':')
      if colon >= 0:
        return line[colon + 1 .. ^1].strip
  ""

proc evaluateProactive*(fs: FsRuntimePort; memory: MemoryRuntimePort;
                        paddocksDir: string; instanceEnabled: bool;
                        defaultTzMin: int; nowMs: int64;
                        log: Logger): int {.gcsafe, raises: [].} =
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
    let proactivePrefs = ProactivePrefs(
      enabled: prefs.proactive,
      workStartHour: prefs.proactiveStartHour,
      workEndHour: prefs.proactiveEndHour,
      weekdaysOnly: true,
      fluidCap: prefs.proactiveCap,
      sensitiveFree: prefs.proactiveSensitiveFree)
    let window = proactiveWindow(nowMs, tzMin, proactivePrefs, state,
                                 isWhatsAppCloud = false, lastUserMsgAtMs = 0,
                                 costCapUsd = DefaultCostCapUsd)
    log.debug("proactive " & userId & ": fixed=" & $window.fixedOpen &
              " fluid=" & $window.fluidOpen & " reason=" & $window.reason)
    inc result
