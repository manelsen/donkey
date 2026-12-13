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
import donkey/domain/automation/schedule_view
import donkey/domain/automation/schedule_pure
import donkey/domain/tasks/task_board_pure
import donkey/core/security/approval
import donkey/ports/approval
import donkey/app/task_board
import donkey/ports/memory

let rtLog = newLogger("test.proactive_runtime", lvlError)
const TueNoonUtcMs = 1799150400000'i64   ## terça 2027-01-05 12:00 UTC

proc fakeMemory(prefsMd: string): MemoryRuntimePort =
  MemoryRuntimePort(
    loadContext: proc(userId: UserId): UserContext {.gcsafe, raises: [].} =
      UserContext(userId: userId, preferencesMd: prefsMd))

proc captureSend(): (ref seq[(string, string)], ProactiveSendFn) =
    let sent = new(seq[(string, string)])
    result = (sent, proc(userId: UserId; text: string): Result[void, string]
                     {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        sent[].add ($userId, text)
      ok())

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
                              lastFluidAtMs: TueNoonUtcMs - 7200_000,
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

proc setupBoard(root: string): FsRuntimePort =
  removeDir(root)
  createDir(root / "u1" / "memory")
  result = newFsAdapter()
  var board = newBoard()
  let tomorrow = TueNoonUtcMs + 86400_000
  board = board.addTask("entregar relatório", TueNoonUtcMs, tomorrow).get()[0]
  board = board.addTask("longe", TueNoonUtcMs, TueNoonUtcMs + 5 * 86400_000).get()[0]
  discard result.writeFile(root / "u1" / "tasks.json", boardJson(board))

proc runDueTests*() =
  suite "fixed triggers — due tomorrow (E23.1)":
    test "a task due tomorrow is announced once, inside the window":
      let root = getTempDir() / "donkey_proactive_due"
      defer: removeDir(root)
      let fs = setupBoard(root)
      let mem = fakeMemory("proactive = \"on\"\n")
      let (sent, sendFn) = captureSend()
      check evaluateProactive(fs, mem, root, instanceEnabled = true,
                              defaultTzMin = 0, nowMs = TueNoonUtcMs,
                              send = sendFn, log = rtLog) == 1
      check sent[].len == 1
      check "entregar relatório" in sent[][0][1]
      check loadProactiveState(fs, root / "u1").get().sentFixed == 1
      # Segunda volta no mesmo dia: não repete.
      check evaluateProactive(fs, mem, root, instanceEnabled = true,
                              defaultTzMin = 0, nowMs = TueNoonUtcMs + 3600_000,
                              send = sendFn, log = rtLog) == 1
      check sent[].len == 1

    test "outside the window nothing is sent and nothing is marked":
      let root = getTempDir() / "donkey_proactive_due2"
      defer: removeDir(root)
      let fs = setupBoard(root)
      let mem = fakeMemory("proactive = \"on\"\n")
      let (sent, sendFn) = captureSend()
      let evening = TueNoonUtcMs + 8 * 3600_000   ## 20:00 — janela fechada
      check evaluateProactive(fs, mem, root, instanceEnabled = true,
                              defaultTzMin = 0, nowMs = evening,
                              send = sendFn, log = rtLog) == 1
      check sent[].len == 0
      check loadProactiveState(fs, root / "u1").get().sentFixed == 0

    test "a reminder due tomorrow is announced too":
      let root = getTempDir() / "donkey_proactive_due3"
      defer: removeDir(root)
      let fs = setupBoard(root)
      let mem = fakeMemory("proactive = \"on\"\n")
      let (sent, sendFn) = captureSend()
      let schedules = @[ScheduleViewRecord(spec: ScheduleSpec(
        id: "s1", cronExpr: "0 9 * * *", tzOffsetMinutes: 0, userId: "u1",
        channel: "telegram", payload: "ligar para o fornecedor", enabled: true))]
      discard evaluateProactive(fs, mem, root, instanceEnabled = true,
                                defaultTzMin = 0, nowMs = TueNoonUtcMs,
                                schedules = schedules, send = sendFn, log = rtLog)
      check sent[].len == 2   ## a tarefa de amanhã e o lembrete das 9h de amanhã
      check "fornecedor" in sent[][1][1]

proc writeBoard(root: string; board: TaskBoard): FsRuntimePort =
  removeDir(root)
  createDir(root / "u1" / "memory")
  result = newFsAdapter()
  discard result.writeFile(root / "u1" / "tasks.json", boardJson(board))

proc fakeApprovals(requests: ref seq[ApprovalRequest];
                      marked: ref seq[string]): ApprovalStorePort =
  result = ApprovalStorePort()
  result.listPending = proc(userId: string): Result[seq[ApprovalRequest], string]
      {.gcsafe, raises: [].} =
    {.cast(gcsafe).}:
      ok(requests[])
  result.markReminded = proc(id: string; nowMs: int64): Result[void, string]
      {.gcsafe, raises: [].} =
    {.cast(gcsafe).}:
      marked[].add id
      for i in 0 ..< requests[].len:
        if requests[][i].id == id:
          requests[][i].remindedAtMs = nowMs
    ok()

proc runApprovalForgotTests*() =
  suite "fixed triggers — forgotten approval (E23.2)":
    test "a request pending over 3h is announced once and marked reminded":
      let root = getTempDir() / "donkey_proactive_appr"
      defer: removeDir(root)
      let fs = setupBoard(root)
      let mem = fakeMemory("proactive = \"on\"\n")
      let (sent, sendFn) = captureSend()
      let requests = new(seq[ApprovalRequest])
      requests[] = @[ApprovalRequest(
        id: "a1", userId: "u1", channel: "telegram", toolName: "bash",
        summary: "rm -rf /tmp/x", createdAtMs: TueNoonUtcMs - 4 * 3600_000,
        remindedAtMs: 0, status: apsPending)]
      let marked = new(seq[string])
      let approvals = fakeApprovals(requests, marked)
      discard evaluateProactive(fs, mem, root, instanceEnabled = true,
                                defaultTzMin = 0, nowMs = TueNoonUtcMs,
                                send = sendFn, approvals = approvals, log = rtLog)
      block:
        var hasBash = false
        for m in sent[]:
          if "rm -rf" in m[1]: hasBash = true
        check hasBash
      check marked[] == @["a1"]   ## o lembrete do A5 não duplica
      let before = sent[].len
      discard evaluateProactive(fs, mem, root, instanceEnabled = true,
                                defaultTzMin = 0, nowMs = TueNoonUtcMs + 60_000,
                                send = sendFn, approvals = approvals, log = rtLog)
      check sent[].len == before

    test "a fresh request is not announced":
      let root = getTempDir() / "donkey_proactive_appr2"
      defer: removeDir(root)
      let fs = setupBoard(root)
      let mem = fakeMemory("proactive = \"on\"\n")
      let (sent, sendFn) = captureSend()
      let requests = new(seq[ApprovalRequest])
      requests[] = @[ApprovalRequest(
        id: "a2", userId: "u1", channel: "telegram", toolName: "bash",
        summary: "ls", createdAtMs: TueNoonUtcMs - 3600_000,
        remindedAtMs: 0, status: apsPending)]
      let marked = new(seq[string])
      let approvals = fakeApprovals(requests, marked)
      discard evaluateProactive(fs, mem, root, instanceEnabled = true,
                                defaultTzMin = 0, nowMs = TueNoonUtcMs,
                                send = sendFn, approvals = approvals, log = rtLog)
      check marked[].len == 0
      block:
        var hasBash = false
        for m in sent[]:
          if "rm -rf" in m[1]: hasBash = true
        check not hasBash

proc runAgentDoneTests*() =
  suite "fixed triggers — finished agent task (E23.3)":
    test "an agent task finished today is announced once":
      let root = getTempDir() / "donkey_proactive_agent"
      defer: removeDir(root)
      var board = newBoard()
      board = board.addTask("pesquisa de fornecedores", TueNoonUtcMs - 7200_000).get()[0]
      board = board.assignTask("t1", "@pesquisador", TueNoonUtcMs - 7100_000).get()
      board = board.moveTask("t1", tsDone, TueNoonUtcMs - 3600_000).get()
      let fs = writeBoard(root, board)
      let mem = fakeMemory("proactive = \"on\"\n")
      let (sent, sendFn) = captureSend()
      discard evaluateProactive(fs, mem, root, instanceEnabled = true,
                                defaultTzMin = 0, nowMs = TueNoonUtcMs,
                                send = sendFn, log = rtLog)
      check sent[].len == 1
      check "pesquisa de fornecedores" in sent[][0][1]
      discard evaluateProactive(fs, mem, root, instanceEnabled = true,
                                defaultTzMin = 0, nowMs = TueNoonUtcMs + 60_000,
                                send = sendFn, log = rtLog)
      check sent[].len == 1

    test "the person's own finished task and an old one are not announced":
      let root = getTempDir() / "donkey_proactive_agent2"
      defer: removeDir(root)
      var board = newBoard()
      board = board.addTask("minha tarefa", TueNoonUtcMs - 7200_000).get()[0]
      board = board.moveTask("t1", tsDone, TueNoonUtcMs - 3600_000).get()
      board = board.addTask("antiga do agente", TueNoonUtcMs - 4 * 86400_000).get()[0]
      board = board.assignTask("t2", "@pesquisador", TueNoonUtcMs - 4 * 86400_000).get()
      board = board.moveTask("t2", tsDone, TueNoonUtcMs - 3 * 86400_000).get()
      let fs = writeBoard(root, board)
      let mem = fakeMemory("proactive = \"on\"\n")
      let (sent, sendFn) = captureSend()
      discard evaluateProactive(fs, mem, root, instanceEnabled = true,
                                defaultTzMin = 0, nowMs = TueNoonUtcMs,
                                send = sendFn, log = rtLog)
      check sent[].len == 0

proc runWatchTests*() =
  suite "watch items — me avisa se… (E24.1)":
    test "add, list and remove persist across reloads":
      let root = getTempDir() / "donkey_watch"
      defer: removeDir(root)
      removeDir(root)
      createDir(root / "u1" / "memory")
      let fs = newFsAdapter()
      let dir = root / "u1"
      check watchItemsOf(fs, dir).len == 0
      let item = addWatchItem(fs, dir, "o fornecedor responder", TueNoonUtcMs).get()
      check item.text == "o fornecedor responder"
      discard addWatchItem(fs, dir, "baixo o dólar de 6", TueNoonUtcMs + 1000)
      let listed = watchItemsOf(fs, dir)
      check listed.len == 2
      check listed[0].text == "o fornecedor responder"
      check listed[1].text == "baixo o dólar de 6"
      check removeWatchItem(fs, dir, listed[0].id)
      let after = watchItemsOf(fs, dir)
      check after.len == 1 and after[0].text == "baixo o dólar de 6"
      check not removeWatchItem(fs, dir, "w-inexistente")
      check addWatchItem(fs, dir, "   ", TueNoonUtcMs).isErr

proc runFluidTests*() =
  suite "fluid decider (E24.2)":
    proc setupWatch(root: string): FsRuntimePort =
      removeDir(root)
      createDir(root / "u1" / "memory")
      result = newFsAdapter()
      discard addWatchItem(result, root / "u1", "o fornecedor responder", TueNoonUtcMs - 1000)

    test "the decider's message is sent once, item consumed, cost counted":
      let root = getTempDir() / "donkey_fluid"
      defer: removeDir(root)
      let fs = setupWatch(root)
      let mem = fakeMemory("proactive = \"on\"\n")
      let (sent, sendFn) = captureSend()
      var calls = 0
      let decider = proc(userId: UserId; watchText: string): FluidDecision
          {.gcsafe, raises: [].} =
        {.cast(gcsafe).}:
          inc calls
        FluidDecision(text: "O fornecedor respondeu: pode fechar o pedido.",
                      costUsd: 0.01)
      discard evaluateProactive(fs, mem, root, instanceEnabled = true,
                                defaultTzMin = 0, nowMs = TueNoonUtcMs,
                                send = sendFn, fluidDecider = decider, log = rtLog)
      check sent[].len == 1
      check "fornecedor" in sent[][0][1]
      let st = loadProactiveState(fs, root / "u1").get()
      check st.sentFluid == 1 and st.fluidSentToday == 1
      check st.spentTodayUsd == 0.01
      check st.watchItems.len == 0
      ## Segunda volta: item consumido e última fluida sem resposta —
      ## o decisor nem é chamado.
      discard evaluateProactive(fs, mem, root, instanceEnabled = true,
                                defaultTzMin = 0, nowMs = TueNoonUtcMs + 60_000,
                                send = sendFn, fluidDecider = decider, log = rtLog)
      check calls == 1
      check sent[].len == 1

    test "decider says nothing: item stays, cost still counts":
      let root = getTempDir() / "donkey_fluid2"
      defer: removeDir(root)
      let fs = setupWatch(root)
      let mem = fakeMemory("proactive = \"on\"\n")
      let (sent, sendFn) = captureSend()
      let decider = proc(userId: UserId; watchText: string): FluidDecision
          {.gcsafe, raises: [].} =
        FluidDecision(text: "", costUsd: 0.005)
      discard evaluateProactive(fs, mem, root, instanceEnabled = true,
                                defaultTzMin = 0, nowMs = TueNoonUtcMs,
                                send = sendFn, fluidDecider = decider, log = rtLog)
      check sent[].len == 0
      let st = loadProactiveState(fs, root / "u1").get()
      check st.watchItems.len == 1
      check st.spentTodayUsd == 0.005
      check st.sentFluid == 0

    test "without a decider nothing fluid happens":
      let root = getTempDir() / "donkey_fluid3"
      defer: removeDir(root)
      let fs = setupWatch(root)
      let mem = fakeMemory("proactive = \"on\"\n")
      let (sent, sendFn) = captureSend()
      discard evaluateProactive(fs, mem, root, instanceEnabled = true,
                                defaultTzMin = 0, nowMs = TueNoonUtcMs,
                                send = sendFn, log = rtLog)
      check sent[].len == 0
      check loadProactiveState(fs, root / "u1").get().watchItems.len == 1

    test "an unanswered fluid older than a day is counted ignored once":
      let root = getTempDir() / "donkey_fluid4"
      defer: removeDir(root)
      let fs = setupWatch(root)
      let mem = fakeMemory("proactive = \"on\"\n")
      let (sent, sendFn) = captureSend()
      var st = loadProactiveState(fs, root / "u1").get()
      st.lastFluidAtMs = TueNoonUtcMs - 25 * 3600_000
      st.lastFluidAnswered = false
      st.dayKey = localDayKey(TueNoonUtcMs, 0)
      discard saveProactiveState(fs, root / "u1", st)
      let decider = proc(userId: UserId; watchText: string): FluidDecision
          {.gcsafe, raises: [].} =
        FluidDecision(text: "", costUsd: 0.0)
      discard evaluateProactive(fs, mem, root, instanceEnabled = true,
                                defaultTzMin = 0, nowMs = TueNoonUtcMs,
                                send = sendFn, fluidDecider = decider, log = rtLog)
      let after = loadProactiveState(fs, root / "u1").get()
      check after.ignoredFluid == 1
      check after.lastFluidAnswered
      discard evaluateProactive(fs, mem, root, instanceEnabled = true,
                                defaultTzMin = 0, nowMs = TueNoonUtcMs + 60_000,
                                send = sendFn, fluidDecider = decider, log = rtLog)
      check loadProactiveState(fs, root / "u1").get().ignoredFluid == 1

    test "the cost cap closes the fluid window before any model call":
      let root = getTempDir() / "donkey_fluid6"
      defer: removeDir(root)
      let fs = setupWatch(root)
      var st = loadProactiveState(fs, root / "u1").get()
      st.spentTodayUsd = 0.05   ## o teto padrão (DefaultCostCapUsd)
      st.dayKey = localDayKey(TueNoonUtcMs, 0)
      discard saveProactiveState(fs, root / "u1", st)
      let mem = fakeMemory("proactive = \"on\"\n")
      let (sent, sendFn) = captureSend()
      var calls = 0
      let decider = proc(userId: UserId; watchText: string): FluidDecision
          {.gcsafe, raises: [].} =
        {.cast(gcsafe).}:
          inc calls
        FluidDecision(text: "oi", costUsd: 0.01)
      discard evaluateProactive(fs, mem, root, instanceEnabled = true,
                                defaultTzMin = 0, nowMs = TueNoonUtcMs,
                                send = sendFn, fluidDecider = decider, log = rtLog)
      check calls == 0
      check sent[].len == 0

    test "decision cost estimate is tokens times the configured rate":
      check decisionCostUsd(1000, 2.0) == 0.002
      check decisionCostUsd(0, 2.0) == 0.0
      check decisionCostUsd(500, 0.0) == 0.0

    test "noteUserSpoke marks the pending fluid answered":
      let root = getTempDir() / "donkey_fluid5"
      defer: removeDir(root)
      let fs = setupWatch(root)
      check not noteUserSpoke(fs, root / "u1", TueNoonUtcMs)
      var st = loadProactiveState(fs, root / "u1").get()
      st.lastFluidAtMs = TueNoonUtcMs - 3600_000
      st.lastFluidAnswered = false
      discard saveProactiveState(fs, root / "u1", st)
      check noteUserSpoke(fs, root / "u1", TueNoonUtcMs)
      let after = loadProactiveState(fs, root / "u1").get()
      check after.answeredFluid == 1 and after.lastFluidAnswered
      check not noteUserSpoke(fs, root / "u1", TueNoonUtcMs)

proc runLearningTests*() =
  suite "learning cap (E24.4)":
    test "effective cap moves one step after three in a row":
      var st = ProactiveState()
      check effectiveFluidCap(3, st) == 3
      st.answeredStreak = 3
      check effectiveFluidCap(3, st) == 4
      check effectiveFluidCap(4, st) == 4
      st.answeredStreak = 2
      check effectiveFluidCap(3, st) == 3
      st.answeredStreak = 0
      st.ignoredStreak = 3
      check effectiveFluidCap(3, st) == 2
      check effectiveFluidCap(1, st) == 1
      st.ignoredStreak = 2
      check effectiveFluidCap(2, st) == 2

    test "three ignored fluids in a row lower today's cap below the base":
      let root = getTempDir() / "donkey_fluid_learn"
      defer: removeDir(root)
      removeDir(root)
      createDir(root / "u1" / "memory")
      let fs = newFsAdapter()
      let mem = fakeMemory("proactive = \"on\"\n")
      let (sent, sendFn) = captureSend()
      var calls = 0
      let decider = proc(userId: UserId; watchText: string): FluidDecision
          {.gcsafe, raises: [].} =
        {.cast(gcsafe).}:
          inc calls
        FluidDecision(text: "oi", costUsd: 0.0)
      ## Três fluidas ignoradas em sequência (cada uma: pendente há >24h).
      for i in 0 ..< 3:
        var st = loadProactiveState(fs, root / "u1").get()
        st.lastFluidAtMs = TueNoonUtcMs - 25 * 3600_000
        st.lastFluidAnswered = false
        st.dayKey = localDayKey(TueNoonUtcMs, 0)
        discard saveProactiveState(fs, root / "u1", st)
        discard evaluateProactive(fs, mem, root, instanceEnabled = true,
                                  defaultTzMin = 0, nowMs = TueNoonUtcMs,
                                  send = sendFn, fluidDecider = decider,
                                  log = rtLog)
      let learned = loadProactiveState(fs, root / "u1").get()
      check learned.ignoredFluid == 3
      check learned.ignoredStreak == 3
      ## Com 2 fluidas hoje (abaixo do teto base 3, no teto aprendido 2) o
      ## decisor nem é chamado.
      var st2 = learned
      st2.fluidSentToday = 2
      discard saveProactiveState(fs, root / "u1", st2)
      discard addWatchItem(fs, root / "u1", "algo novo", TueNoonUtcMs)
      discard evaluateProactive(fs, mem, root, instanceEnabled = true,
                                defaultTzMin = 0, nowMs = TueNoonUtcMs + 60_000,
                                send = sendFn, fluidDecider = decider, log = rtLog)
      check calls == 0
      check sent[].len == 0

    test "answered fluids build the streak that raises the cap":
      let root = getTempDir() / "donkey_fluid_learn2"
      defer: removeDir(root)
      removeDir(root)
      createDir(root / "u1" / "memory")
      let fs = newFsAdapter()
      for i in 0 ..< 3:
        var st = loadProactiveState(fs, root / "u1").get()
        st.lastFluidAtMs = TueNoonUtcMs - 3600_000
        st.lastFluidAnswered = false
        discard saveProactiveState(fs, root / "u1", st)
        check noteUserSpoke(fs, root / "u1", TueNoonUtcMs)
      let st = loadProactiveState(fs, root / "u1").get()
      check st.answeredStreak == 3
      check st.ignoredStreak == 0
      check effectiveFluidCap(3, st) == 4

when isMainModule:
  runTests()
  runDueTests()
  runApprovalForgotTests()
  runAgentDoneTests()
  runWatchTests()
  runFluidTests()
  runLearningTests()
