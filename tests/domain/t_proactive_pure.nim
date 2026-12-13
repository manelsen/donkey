## E22.1: a janela — dado relógio, fuso e estado, fixos e fluidas podem?
## P-I1 (fora da janela, nada), P-I2 (nunca duas fluidas sem resposta) e
## P-I5 (WhatsApp Cloud fora de 24h, nada) na função pura, com relógio injetado.

import std/[os, strutils, unittest]
import donkey/domain/proactive_pure

# Terça-feira, 5 jan 2027, 12:00 UTC (epoch).
const MonNoonUtc = 1799150400'i64 * 1000

proc prefsOn(): ProactivePrefs =
  ProactivePrefs(enabled: true, workStartHour: 9, workEndHour: 18,
                 weekdaysOnly: true, fluidCap: 3)

proc window(now: int64; prefs = prefsOn(); state = ProactiveState();
            tzMin = 0; waCloud = false; lastUserMsgAtMs: int64 = 0): ProactiveWindow =
  proactiveWindow(now, tzMin, prefs, state, waCloud, lastUserMsgAtMs, 0.05)

proc runTests*() =
  suite "proactive window":
    test "off by person or instance: everything closed (P-I1)":
      let p = prefsOn()
      var off = p
      off.enabled = false
      let w = window(MonNoonUtc, prefs = off)
      check not w.fixedOpen and not w.fluidOpen
      check w.reason == pwrOff

    test "inside work hours on a weekday: both open":
      let w = window(MonNoonUtc)
      check w.fixedOpen and w.fluidOpen
      check w.reason == pwrOpen

    test "before start and at end of hours: closed":
      check not window(MonNoonUtc - 4 * 3600_000).fixedOpen   ## 08:00
      check not window(MonNoonUtc + 6 * 3600_000).fixedOpen   ## 18:00
      check window(MonNoonUtc - 3 * 3600_000).fixedOpen       ## 09:00

    test "weekend closed by default, open when allowed":
      let sat = MonNoonUtc + 5 * 86400_000                   ## sábado 12:00
      check not window(sat).fixedOpen
      var p = prefsOn()
      p.weekdaysOnly = false
      check window(sat, prefs = p).fixedOpen

    test "timezone shifts the local hour":
      ## 12:00 UTC em UTC-3 é 09:00 local (abre); em UTC+8 é 20:00 (fecha).
      check window(MonNoonUtc, tzMin = -180).fixedOpen
      check not window(MonNoonUtc, tzMin = 480).fixedOpen

    test "fluid cap reached: fluidas fecham, fixos seguem (P-I1)":
      var st = ProactiveState(fluidSentToday: 3, lastFluidAnswered: true)
      let w = window(MonNoonUtc, state = st)
      check w.fixedOpen and not w.fluidOpen
      check w.reason == pwrCapReached

    test "never two fluidas unanswered in a row (P-I2)":
      var st = ProactiveState(fluidSentToday: 1, lastFluidAtMs: MonNoonUtc - 3600_000,
                              lastFluidAnswered: false)
      let w = window(MonNoonUtc, state = st)
      check w.fixedOpen and not w.fluidOpen
      check w.reason == pwrAwaitingReply
      st.lastFluidAnswered = true
      check window(MonNoonUtc, state = st).fluidOpen

    test "daily cost cap closes only fluidas (P8)":
      let st = ProactiveState(spentTodayUsd: 0.05)
      let w = window(MonNoonUtc, state = st)
      check w.fixedOpen and not w.fluidOpen
      check w.reason == pwrCostCap

    test "WhatsApp Cloud outside 24h: everything closed (P-I5)":
      let w = window(MonNoonUtc, waCloud = true,
                     lastUserMsgAtMs = MonNoonUtc - 25 * 3600_000)
      check not w.fixedOpen and not w.fluidOpen
      check w.reason == pwrWhatsAppWindow
      let inside = window(MonNoonUtc, waCloud = true,
                          lastUserMsgAtMs = MonNoonUtc - 3600_000)
      check inside.fixedOpen and inside.fluidOpen

proc runTimezoneTests*() =
  suite "timezone resolution":
    test "numeric UTC offsets parse; names do not":
      check parseUtcOffset("UTC-3") == -180
      check parseUtcOffset("GMT+5:30") == 330
      check parseUtcOffset("-03:00") == -180
      check parseUtcOffset("UTC") == 0
      check parseUtcOffset("America/Sao_Paulo") == TzUnknown
      check parseUtcOffset("") == TzUnknown

    test "TZif: Sao Paulo is -03 in 2027 and was -02 in Jan 2018 (DST)":
      let path = "/usr/share/zoneinfo/America/Sao_Paulo"
      if not fileExists(path):
        echo "[skip] sem tzdata nesta máquina"
        skip()
      let data = readFile(path)
      check tzOffsetMinutesAt(data, 1799150400) == -180        ## 2027-01-05 UTC
      check tzOffsetMinutesAt(data, 1516017600) == -120       ## 2018-01-15 UTC (DST)
      check tzOffsetMinutesAt("lixo", 1799150400) == TzUnknown

    test "USER.md timezone line wins; numeric beats name; default last":
      let md = "# USER\n- **Timezone:** America/Sao_Paulo\n"
      let path = "/usr/share/zoneinfo/America/Sao_Paulo"
      let tzData = if fileExists(path): readFile(path) else: ""
      check userTimezoneOffsetMin(md, 1799150400, tzData, 0) == -180
      check userTimezoneOffsetMin("# USER\n- **Timezone:** UTC-3\n",
                                  1799150400, "", 0) == -180
      check userTimezoneOffsetMin("# USER\n", 1799150400, "", -180) == -180

when isMainModule:
  runTests()
  runTimezoneTests()
