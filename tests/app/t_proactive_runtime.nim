## E22.2: o relógio por pessoa — estado persistido que sobrevive a reinício,
## rollover de dia no fuso da pessoa, avaliação da janela a cada volta.

import std/[json, os, strutils, unittest]
import donkey/adapters/filesystem/fs_adapter
import donkey/app/proactive_runtime
import donkey/core/log
import donkey/core/pipeops
import donkey/core/types
import donkey/domain/message
import donkey/domain/proactive_pure
import donkey/ports/memory

let rtLog = newLogger("test.proactive_runtime", lvlError)
const TueNoonUtcMs = 1799150400000'i64   ## terça 2027-01-05 12:00 UTC

proc fakeMemory(prefsMd: string): MemoryRuntimePort =
  MemoryRuntimePort(
    loadContext: proc(userId: UserId): UserContext {.gcsafe, raises: [].} =
      UserContext(userId: userId, preferencesMd: prefsMd))

proc runTests*() =
  suite "proactive runtime state":
    test "state survives a reload (new instance, same file)":
      let root = getTempDir() / "donkey_proactive_state"
      removeDir(root)
      defer: removeDir(root)
      let dir = root / "u1"
      createDir(dir / "memory")
      let fs = newFsAdapter()
      var st = ProactiveState(fluidSentToday: 2,
                              lastFluidAtMs: TueNoonUtcMs - 1000,
                              lastFluidAnswered: false, spentTodayUsd: 0.03)
      st.dayKey = "2027-01-05"
      check saveProactiveState(fs, dir, st).isOk
      let loaded = loadProactiveState(fs, dir)
      check loaded.isOk
      check loaded.get().fluidSentToday == 2
      check loaded.get().lastFluidAnswered == false
      check loaded.get().spentTodayUsd == 0.03
      check loaded.get().dayKey == "2027-01-05"

    test "a new day in the person's timezone resets today's counters only":
      let root = getTempDir() / "donkey_proactive_roll"
      removeDir(root)
      defer: removeDir(root)
      let dir = root / "u1"
      createDir(dir / "memory")
      let fs = newFsAdapter()
      var st = ProactiveState(fluidSentToday: 3,
                              lastFluidAtMs: TueNoonUtcMs - 86400_000,
                              lastFluidAnswered: false, spentTodayUsd: 0.05)
      st.dayKey = "2027-01-04"
      check saveProactiveState(fs, dir, st).isOk
      let mem = fakeMemory("proactive = \"on\"\n")
      check evaluateProactive(fs, mem, root, instanceEnabled = true,
                              defaultTzMin = 0, nowMs = TueNoonUtcMs,
                              log = rtLog) == 1
      let after = loadProactiveState(fs, dir).get()
      check after.fluidSentToday == 0
      check after.spentTodayUsd == 0.0
      check after.dayKey == "2027-01-05"
      check after.lastFluidAnswered == false   ## a pendência atravessa o dia

    test "sent/answered counters persist per person for the insights":
      let root = getTempDir() / "donkey_proactive_counts"
      removeDir(root)
      defer: removeDir(root)
      let dir = root / "u1"
      createDir(dir / "memory")
      let fs = newFsAdapter()
      check recordProactiveSent(fs, dir, pkFixed)
      check recordProactiveSent(fs, dir, pkFluid)
      check recordProactiveSent(fs, dir, pkFluid)
      check loadProactiveState(fs, dir).get().sentFixed == 1
      check loadProactiveState(fs, dir).get().sentFluid == 2
      check recordProactiveAnswered(fs, dir, pkFluid)
      let st = loadProactiveState(fs, dir).get()
      check st.answeredFluid == 1 and st.lastFluidAnswered
      let section = formatProactiveInsights(st)
      check "Proactive messages" in section and "fluid" in section

    test "no proactives yet: no insights section":
      check formatProactiveInsights(ProactiveState()).len == 0

    test "instance off: nobody is evaluated, state untouched":
      let root = getTempDir() / "donkey_proactive_off"
      removeDir(root)
      defer: removeDir(root)
      let dir = root / "u1"
      createDir(dir / "memory")
      let fs = newFsAdapter()
      var st = ProactiveState(fluidSentToday: 3)
      st.dayKey = "2027-01-04"
      check saveProactiveState(fs, dir, st).isOk
      let mem = fakeMemory("proactive = \"on\"\n")
      check evaluateProactive(fs, mem, root, instanceEnabled = false,
                              defaultTzMin = 0, nowMs = TueNoonUtcMs,
                              log = rtLog) == 0
      check loadProactiveState(fs, dir).get().fluidSentToday == 3

when isMainModule:
  runTests()
