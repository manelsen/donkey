## OrchestratorAgent async integration tests.
## Updated for the new API:
##   runOrchestrator(inbox, globalOutbox, mem, completeFn, streamFactory, clients, tools, paddockDir)
##   globalOutbox: AsyncQueue[OutboundMessage]  (was AsyncQueue[AgentMessage])
##   streamFactory:     StreamFactory() for all non-streaming tests

import donkey/adapters/filesystem/fs_adapter
import std/[json, options, os, sets, strutils, tables, unittest]
import chronos
import chronos/asyncsync
import donkey/config/environment
import donkey/domain/agent_message
import donkey/domain/message
import donkey/domain/media/inbound_pure
import donkey/app/approval_runtime
import donkey/adapters/state/approval_store
import donkey/core/security/approval
import donkey/domain/personality
import donkey/domain/constellation_data_pure
import donkey/domain/more_tools
import donkey/domain/memory/query_policy_pure
import donkey/core/log
import donkey/core/debounce
import donkey/core/pipeops
import donkey/core/tooling/tool_loop
import donkey/adapters/http/std_http
import donkey/adapters/memory/md_file
import donkey/app/memory_agent
import donkey/app/tool_agent
import donkey/app/orchestrator
import donkey/app/named_agents
import donkey/ports/provider
import donkey/ports/http
import donkey/app/provider_executor
import donkey/app/session_manager
import donkey/app/session_bootstrap
import donkey/app/session_state
import donkey/app/session_history
import donkey/ports/tool
import donkey/ports/turn_journal
import donkey/core/types

# ── helpers ────────────────────────────────────────────────────────────────────

proc makeSessionEntry(): SessionEntry =
  SessionEntry(
    inbox: newAsyncQueue[AgentMessage](),
    askInbox: newAsyncQueue[string](),
    awaitingAsk: false,
    channels: @[],
    toolCatalogSignature: "",
  )

proc stubComplete(req: CompletionRequest): Result[CompletionResponse, string] =
  ok(CompletionResponse(text: "pong", inputTokens: 1, outputTokens: 1))

proc stubCompleteEmpty(req: CompletionRequest): Result[CompletionResponse, string] =
  ok(CompletionResponse(text: "", inputTokens: 1, outputTokens: 1))

var retryStubCalls = 0
var voiceCompleteCalls = 0

proc stubCompleteRetry(req: CompletionRequest): Result[CompletionResponse, string] =
  inc retryStubCalls
  if retryStubCalls == 1:
    ok(CompletionResponse(text: "", inputTokens: 1, outputTokens: 1))
  else:
    ok(CompletionResponse(text: "pong", inputTokens: 1, outputTokens: 1))

proc stubProvider500(req: CompletionRequest): Result[CompletionResponse, string] =
  err("""MiniMax API error 500 Internal Server Error: {"type":"error","error":{"type":"server_error","message":"unknown error, 520 (1000)","http_code":"500"},"request_id":"abc"}""")

proc stubErrorExplainer(req: CompletionRequest): Result[CompletionResponse, string] =
  ok(CompletionResponse(
    text: "Desculpe, o provedor falhou temporariamente. Tente novamente em instantes.",
    inputTokens: 1,
    outputTokens: 1,
  ))

proc stubFreeConvoReady(req: CompletionRequest): Result[CompletionResponse, string] =
  ok(CompletionResponse(
    text: """IDENTITY_READY:
core: Falo casual, explico por etapas e gosto de antecipar o próximo passo.

Beleza, já entendi quem devo ser.""",
    inputTokens: 1,
    outputTokens: 1,
  ))

proc stubNameChoiceReady(req: CompletionRequest): Result[CompletionResponse, string] =
  ok(CompletionResponse(
    text: """NAME_READY:
name: Nex

Gostei. Nex combina comigo.""",
    inputTokens: 1,
    outputTokens: 1,
  ))

proc stubUserProfileReady(req: CompletionRequest): Result[CompletionResponse, string] =
  ok(CompletionResponse(
    text: """USER_PROFILE_READY:
name: Manel Moura
call_me: Void
timezone: UTC-3
language: Português brasileiro
treatment: com franqueza e profundidade
about: criador do Donkey

Entendi bem quem você é.""",
    inputTokens: 1,
    outputTokens: 1,
  ))

proc stubOperationalMemoryFailure(req: CompletionRequest): Result[CompletionResponse, string] =
  ok(CompletionResponse(
    text: "Não consigo acessar a web agora, e as ferramentas estão indisponíveis.",
    inputTokens: 1,
    outputTokens: 1,
  ))

proc longText(prefix: string; targetLen: int): string =
  result = prefix
  while result.len < targetLen:
    result &= " bloco_de_texto"

# ── AsyncQueue round-trip ──────────────────────────────────────────────────────

proc fastDebounce(): Environment =
  environmentOf({"DONKEY_DEBOUNCE_MIN_MS": "10", "DONKEY_DEBOUNCE_SHORT_EXT_MS": "10"})

type JournalSpy = ref object
  events: seq[string]
  records: seq[TurnRecord]

proc spyJournal(spy: JournalSpy): TurnJournalPort =
  TurnJournalPort(
    begin: proc(r: TurnRecord): Result[void, string] {.gcsafe, raises: [].} =
      spy.records.add r
      spy.events.add "begin " & r.id
      ok(),
    markEffect: proc(id, toolName: string): Result[void, string] {.gcsafe, raises: [].} =
      spy.events.add "effect " & toolName
      ok(),
    finish: proc(id: string): Result[void, string] {.gcsafe, raises: [].} =
      spy.events.add "finish " & id
      ok(),
    pending: proc(): Result[seq[TurnRecord], string] {.gcsafe, raises: [].} =
      ok(newSeq[TurnRecord]()))

proc journalTurn(dir, userId: string; completeFn: CompleteFn;
                 msg: AgentMessage; spy: JournalSpy;
                 tools: seq[ToolDescription] = @[]): Future[void] {.async.} =
  ## One turn through a real orchestrator with the spy as its journal.
  let userDir = dir / userId
  createDir(userDir)
  writeFile(userDir / "USER.md", "# Test")
  let mem = MdFileAdapter(paddocksDir: dir)
  let inbox = newAsyncQueue[AgentMessage]()
  let outbox = newAsyncQueue[OutboundMessage]()
  var session = makeSessionEntry()
  session.inbox = inbox
  let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), completeFn,
    newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], tools, userDir,
    newSessionState(), env = fastDebounce(), fs = newFsAdapter(),
    journal = spyJournal(spy))
  await inbox.put(msg)
  if msg.taskKind == tkUserMsg:
    discard await outbox.get()
  else:
    await sleepAsync(chronos.milliseconds(200))
  await inbox.put(newCancelMsg())
  await orchFut

proc runTests*() =
  # The orchestrator uses the production adaptive debounce window (1.2s plus
  # 600ms for short fragments). These integration tests assert routing, not
  # wall-clock debounce behavior, so every actor here runs with `fastDebounce()`;
  # the dedicated debounce suite passes its own config.
  suite "AsyncQueue round-trip":

    test "put and get a task message":
      proc doTest(): Future[AgentMessage] {.async.} =
        let q = newAsyncQueue[AgentMessage]()
        await q.put(newTaskMsg("1", tkUserMsg, "u1", "hello"))
        return await q.get()
      let got = waitFor doTest()
      check got.kind    == amkTask
      check got.payload == "hello"

    test "cancel message survives queue":
      proc doTest(): Future[AgentMessage] {.async.} =
        let q = newAsyncQueue[AgentMessage]()
        await q.put(newCancelMsg())
        return await q.get()
      let got = waitFor doTest()
      check got.kind == amkCancel

  # ── MemoryAgent ────────────────────────────────────────────────────────────────

  suite "MemoryAgent":

    test "loadCtx task returns USER.md content":
      let tmpDir = getTempDir() / "donkey_test_mem"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[AgentMessage] {.async.} =
        let userDir = dir / "u1"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Alice")
        let mem   = MdFileAdapter(paddocksDir: dir)
        let inbox  = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[AgentMessage]()
        asyncSpawn runMemoryAgent(inbox, outbox, mem.toRuntimePort())
        await inbox.put(newTaskMsg("req1", tkLoadCtx, "u1", ""))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        return reply
      let reply = waitFor doTest(tmpDir)

      check reply.kind == amkResult
      check reply.id   == "req1"
      check reply.text.contains("Alice")

    test "saveMem task persists to MEMORY.md":
      let tmpDir = getTempDir() / "donkey_test_savemem"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[AgentMessage] {.async.} =
        let userDir = dir / "u1"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Alice")
        let mem    = MdFileAdapter(paddocksDir: dir)
        let inbox  = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[AgentMessage]()
        asyncSpawn runMemoryAgent(inbox, outbox, mem.toRuntimePort())
        await inbox.put(newTaskMsg("req2", tkSaveMem, "u1", "Likes Nim."))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        return reply
      let reply = waitFor doTest(tmpDir)

      check reply.kind == amkResult
      check fileExists(tmpDir / "u1" / "MEMORY.md")
      check readFile(tmpDir / "u1" / "MEMORY.md").contains("Likes Nim.")

    test "saveMem answers with an error when the memory is not stored":
      proc doTest(): Future[AgentMessage] {.async.} =
        let port = MemoryRuntimePort(
          appendMemory: proc(userId: UserId; text: string): Result[void, string]
                            {.gcsafe, raises: [].} =
            err("memory graph did not store the entry"),
        )
        let inbox  = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[AgentMessage]()
        asyncSpawn runMemoryAgent(inbox, outbox, port)
        await inbox.put(newTaskMsg("req-fail", tkSaveMem, "u1", "Likes Nim."))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        return reply
      let reply = waitFor doTest()
      check reply.kind == amkError
      check reply.text.contains("did not store")

    test "saveMem and savePrefs answer with an error even when it has no text":
      proc doTest(kind: TaskKind): Future[AgentMessage] {.async.} =
        let port = MemoryRuntimePort(
          appendMemory: proc(userId: UserId; text: string): Result[void, string]
                            {.gcsafe, raises: [].} = err(""),
          savePreferences: proc(userId: UserId; content: string): Result[void, string]
                               {.gcsafe, raises: [].} = err(""),
        )
        let inbox  = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[AgentMessage]()
        asyncSpawn runMemoryAgent(inbox, outbox, port)
        await inbox.put(newTaskMsg("req-empty", kind, "u1", "x"))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        return reply
      for kind in [tkSaveMem, tkSavePrefs]:
        let reply = waitFor doTest(kind)
        check reply.kind == amkError
        check reply.text.len > 0

    test "loadCtx labels the profile and the memory, and leaves the preferences out":
      let tmpDir = getTempDir() / "donkey_test_mem_order"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[AgentMessage] {.async.} =
        let userDir = dir / "u1"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Alice")
        writeFile(userDir / "MEMORY.md", "Investigated retry amplification.")
        writeFile(userDir / "PREFERENCES.md", "language = \"pt-BR\"")
        let mem = MdFileAdapter(paddocksDir: dir)
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[AgentMessage]()
        let searchFn: SearchFn =
          proc(userId: UserId; query: string; limit: int;
               policy: Option[QueryPolicy]): Future[seq[MemoryHit]] {.async.} =
            return @[MemoryHit(content: "Investigated retry amplification.", score: 0.9'f32, kind: "memory")]
        asyncSpawn runMemoryAgent(inbox, outbox, mem.toRuntimePort(), searchFn)
        await inbox.put(newTaskMsg("req3", tkLoadCtx, "u1", "retry spike"))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        return reply

      let reply = waitFor doTest(tmpDir)
      check reply.kind == amkResult
      let profilePos = reply.text.find("### Profile of the person")
      let memoryPos = reply.text.find("Investigated retry amplification.")
      check reply.text.startsWith("### Who is who")
      check "The person writing to you is Alice." in reply.text
      check profilePos > 0
      check reply.text.find("### Recalled memories") > profilePos
      check memoryPos > reply.text.find("### Recalled memories")
      ## The preferences hold the agent's own name and settings as bare
      ## lines; under the person's memory they read as facts about the person.
      check "language = \"pt-BR\"" notin reply.text
      check "Relevant lessons" notin reply.text

    test "loadCtx leaves memory out when recall comes back empty":
      ## An empty recall used to be replaced by the dump of the newest nodes:
      ## unrelated memory in front of every question with no stored answer.
      proc doTest(payload: string): Future[(AgentMessage, int, int)] {.async.} =
        let dumps = new(int)
        let searches = new(int)
        let port = MemoryRuntimePort(
          loadProfile: proc(userId: UserId): UserContext {.gcsafe, raises: [].} =
            UserContext(userId: userId, userMd: "# Alice",
                        memoryMd: "", preferencesMd: "pt-BR"),
          loadContext: proc(userId: UserId): UserContext {.gcsafe, raises: [].} =
            dumps[] += 1
            UserContext(userId: userId, userMd: "# Alice",
                        memoryMd: "dump orcamentado de 16 KB",
                        preferencesMd: "pt-BR"))
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[AgentMessage]()
        let searchFn: SearchFn =
          proc(userId: UserId; query: string; limit: int;
               policy: Option[QueryPolicy]): Future[seq[MemoryHit]] {.async.} =
            searches[] += 1
            return @[]
        asyncSpawn runMemoryAgent(inbox, outbox, port, searchFn)
        await inbox.put(newTaskMsg("req-dump", tkLoadCtx, "u1", payload))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        return (reply, dumps[], searches[])
      let (reply, dumps, searches) = waitFor doTest("pergunta nova")
      check reply.kind == amkResult
      check "dump orcamentado" notin reply.text
      check reply.text.contains("# Alice")
      check dumps == 0
      check searches == 1

      ## A greeting does not even search.
      let (hello, helloDumps, helloSearches) = waitFor doTest("Valeu! 😊")
      check hello.kind == amkResult
      check "dump orcamentado" notin hello.text
      check helloDumps == 0
      check helloSearches == 0

    test "loadCtx keeps the recalled block inside the budget it was given":
      proc doTest(): Future[AgentMessage] {.async.} =
        let port = MemoryRuntimePort(
          loadProfile: proc(userId: UserId): UserContext {.gcsafe, raises: [].} =
            UserContext(userId: userId, userMd: "# Alice"))
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[AgentMessage]()
        let searchFn: SearchFn =
          proc(userId: UserId; query: string; limit: int;
               policy: Option[QueryPolicy]): Future[seq[MemoryHit]] {.async.} =
            var hits: seq[MemoryHit]
            for i in 0 ..< 8:
              hits.add(MemoryHit(content: "nota " & $i & " " & repeat("x", 900),
                                 score: 0.9'f32, kind: "memory"))
            return hits
        asyncSpawn runMemoryAgent(inbox, outbox, port, searchFn,
                                  recallBudget = 2000)
        await inbox.put(newTaskMsg("req-budget", tkLoadCtx, "u1", "nota"))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        return reply
      let reply = waitFor doTest()
      check reply.kind == amkResult
      check "nota 0" in reply.text
      check "nota 7" notin reply.text
      check reply.text.len < 2400

    test "loadCtx with a recall hit does not read the full context":
      proc doTest(): Future[(AgentMessage, int)] {.async.} =
        let fullReads = new(int)
        let port = MemoryRuntimePort(
          loadProfile: proc(userId: UserId): UserContext {.gcsafe, raises: [].} =
            UserContext(userId: userId, userMd: "# Alice",
                        memoryMd: "", preferencesMd: "pt-BR"),
          loadContext: proc(userId: UserId): UserContext {.gcsafe, raises: [].} =
            fullReads[] += 1
            UserContext(userId: userId, memoryMd: "dump que nao devia vir"))
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[AgentMessage]()
        let searchFn: SearchFn =
          proc(userId: UserId; query: string; limit: int;
               policy: Option[QueryPolicy]): Future[seq[MemoryHit]] {.async.} =
            return @[MemoryHit(content: "hit da recall", score: 0.9'f32,
                                kind: "memory")]
        asyncSpawn runMemoryAgent(inbox, outbox, port, searchFn)
        await inbox.put(newTaskMsg("req-hit", tkLoadCtx, "u1", "pergunta"))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        return (reply, fullReads[])
      let (reply, reads) = waitFor doTest()
      check reply.kind == amkResult
      check reply.text.contains("hit da recall")
      check "dump que nao devia vir" notin reply.text
      check reads == 0

    test "loadCtx passes Backtrail's route to recall as its policy":
      ## A recall request carries the route Backtrail gave the message; the
      ## memory agent turns it into recall's policy. No route: no policy, and
      ## recall decides by the words.
      let tmpDir = getTempDir() / "donkey_test_mem_route"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string; route: string): Future[Option[QueryPolicy]] {.async.} =
        createDir(dir / "u1")
        writeFile(dir / "u1" / "USER.md", "# Alice")
        let mem = MdFileAdapter(paddocksDir: dir)
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[AgentMessage]()
        let seen = new Option[QueryPolicy]
        let searchFn: SearchFn =
          proc(userId: UserId; query: string; limit: int;
               policy: Option[QueryPolicy]): Future[seq[MemoryHit]] {.async.} =
            seen[] = policy
            return newSeq[MemoryHit]()
        asyncSpawn runMemoryAgent(inbox, outbox, mem.toRuntimePort(), searchFn)
        var task = newTaskMsg("req-route", tkLoadCtx, "u1", "o que falamos ontem?")
        task.route = route
        await inbox.put(task)
        discard await outbox.get()
        await inbox.put(newCancelMsg())
        return seen[]

      check (waitFor doTest(tmpDir, "recent")) == some(temporalPolicy())
      removeDir(tmpDir)
      check (waitFor doTest(tmpDir, "order")) == some(defaultPolicy())
      removeDir(tmpDir)
      check (waitFor doTest(tmpDir, "")).isNone

    test "loadCtx renders a dialogue hit as an ordered, bordered excerpt":
      let tmpDir = getTempDir() / "donkey_test_mem_excerpt"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[AgentMessage] {.async.} =
        let userDir = dir / "u1"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Alice")
        writeFile(userDir / "PREFERENCES.md", "language = \"pt-BR\"")
        let mem = MdFileAdapter(paddocksDir: dir)
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[AgentMessage]()
        let searchFn: SearchFn =
          proc(userId: UserId; query: string; limit: int;
               policy: Option[QueryPolicy]): Future[seq[MemoryHit]] {.async.} =
            var hit = MemoryHit(
              id: "u1_m3", content: "- **User:** o prazo\n  **Response:** quinta",
              score: 0.9'f32, kind: "memory", timestamp: 200,
              origin: turnOrigin("s1"))
            hit.after = @[MemoryHit(
              id: "u1_m4", content: "- **User:** não, é sexta\n  **Response:** anotado",
              kind: "memory", timestamp: 300, origin: turnOrigin("s1"))]
            return @[hit, MemoryHit(content: "gosta de Nim", score: 0.5'f32, kind: "memory")]
        asyncSpawn runMemoryAgent(inbox, outbox, mem.toRuntimePort(), searchFn)
        await inbox.put(newTaskMsg("req4", tkLoadCtx, "u1", "qual o prazo"))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        return reply

      let reply = waitFor doTest(tmpDir)
      check reply.kind == amkResult
      let open = reply.text.find("<conversation-excerpt session=\"s1\"")
      let wrong = reply.text.find("**Response:** quinta")
      let fix = reply.text.find("não, é sexta")
      let close = reply.text.find("</conversation-excerpt>")
      check open >= 0
      check open < wrong and wrong < fix and fix < close
      check reply.text.contains("- [memory] gosta de Nim")
      check "language = \"pt-BR\"" notin reply.text

  # ── ToolAgent ─────────────────────────────────────────────────────────────────

  suite "ToolAgent":

    test "invokeTool with empty clients returns not-found message":
      proc doTest(): Future[AgentMessage] {.async.} =
        let inbox  = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[AgentMessage]()
        asyncSpawn runToolAgent(inbox, outbox, @[])
        let payload = """{"name":"search","id":"","inputJson":"{}"}"""
        await inbox.put(newTaskMsg("req3", tkInvokeTool, "", payload))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        return reply
      let reply = waitFor doTest()

      check reply.kind == amkError
      check reply.text.contains("not found")

  # ── OrchestratorAgent ─────────────────────────────────────────────────────────

  suite "OrchestratorAgent":

    test "new interrupts an outstanding async tool and accepts the next turn":
      let tmpDir = getTempDir() / "donkey_test_orch_new_during_tool"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[tuple[cancelled: bool, next: OutboundMessage, affinityRotations: int]] {.async.} =
        let user = UserId("u-new-during-tool")
        let userDir = dir / $user
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Browser test user")
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        let started = newAsyncEvent()
        var toolCancelled = false
        var affinityRotations = 0
        let client = ToolRuntimePort(
          invokeAsync: proc(call: ToolCall): Future[Result[ToolResult, string]] {.async.} =
            started.fire()
            try:
              await sleepAsync(seconds(30))
              return ok(ToolResult(callId: call.id, output: "late browser reply"))
            finally:
              toolCancelled = true,
        )
        proc complete(req: CompletionRequest): Result[CompletionResponse, string] {.gcsafe.} =
          if req.messages.len > 0 and req.messages[^1].text.endsWith("browse"):
            return ok(CompletionResponse(toolCalls: @[
              ToolCallRequest(id: "browser", name: "browser_navigate", inputJson: "{}")]))
          stubComplete(req)

        let mem = MdFileAdapter(paddocksDir: dir)
        var session = makeSessionEntry()
        session.inbox = inbox
        var sm: SessionManager
        let actor = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(),
          complete, newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[client],
          @[ToolDescription(name: "browser_navigate")], userDir, newSessionState(), env = fastDebounce(),
          onNewConversation = proc() {.gcsafe, raises: [].} = inc affinityRotations)
        try:
          await inbox.put(newTaskMsg("browse", tkUserMsg, $user, "browse"))
          await started.wait().wait(seconds(3))
          sm.requestTurnInterrupt(user)
          await inbox.put(newTaskMsg("new", tkNew, $user, ""))
          while true:
            let msg = await outbox.get().wait(seconds(2))
            if "Nova conversa iniciada" in msg.text:
              break
          await inbox.put(newTaskMsg("next", tkUserMsg, $user, "ping"))
          let next = await outbox.get().wait(seconds(3))
          return (toolCancelled, next, affinityRotations)
        finally:
          await inbox.put(newCancelMsg())
          await actor.wait(seconds(4))

      let (cancelled, next, affinityRotations) = waitFor doTest(tmpDir)
      check cancelled
      check affinityRotations == 1
      check next.replyKind == rkFinalAnswer
      check next.text == "pong"

    test "/compact turns the old part of the conversation into the model's summary (E8.5)":
      let tmpDir = getTempDir() / "donkey_test_orch_compact"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[(string, string)] {.async.} =
        let user = UserId("u-compact")
        let userDir = dir / $user
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Compact test user")
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        let summarize: AsyncCompleteFn =
          proc(req: CompletionRequest): Future[Result[CompletionResponse, string]] {.async.} =
            if "compacting" in req.system:
              return ok(CompletionResponse(text: "Resumo: falamos de Nim."))
            return ok(CompletionResponse(text: "pong"))
        let mem = MdFileAdapter(paddocksDir: dir)
        var session = makeSessionEntry()
        session.inbox = inbox
        let actor = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(),
          stubComplete, newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[],
          @[], userDir, newSessionState(), env = fastDebounce(), asyncCompleteFn = summarize)
        try:
          for i in 0 ..< 4:
            await inbox.put(newTaskMsg("m" & $i, tkUserMsg, $user, $i & " " & "x".repeat(30_000)))
            while true:
              let got = await outbox.get().wait(seconds(3))
              if got.replyKind == rkFinalAnswer: break
          await inbox.put(newTaskMsg("c", tkCompact, $user, ""))
          var reply = ""
          while true:
            let got = await outbox.get().wait(seconds(3))
            if "ompact" in got.text:
              reply = got.text
              break
          await inbox.put(newTaskMsg("after", tkUserMsg, $user, "e agora?"))
          var seenSummary = ""
          while true:
            let got = await outbox.get().wait(seconds(3))
            if got.replyKind == rkFinalAnswer: break
          return (reply, seenSummary)
        finally:
          await inbox.put(newCancelMsg())
          await actor.wait(seconds(4))

      let (reply, _) = waitFor doTest(tmpDir)
      check reply.startsWith("Conversa compactada:")

    test "@name makes the turn the named agent's: persona, notes, its model":
      let tmpDir = getTempDir() / "donkey_test_orch_named_agent"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)
      var seen {.threadvar.}: seq[CompletionRequest]
      seen = @[]
      proc capture(req: CompletionRequest): Result[CompletionResponse, string] {.gcsafe.} =
        {.cast(gcsafe).}: seen.add(req)
        ok(CompletionResponse(text: "revisado", inputTokens: 1, outputTokens: 1))

      proc doTest(dir: string; text: string): Future[OutboundMessage] {.async.} =
        let userDir = dir / "u-agents"
        createDir(userDir / "agents")
        writeFile(userDir / "USER.md", "# Ana")
        writeFile(userDir / "agents" / "revisor.toml",
          "name = \"revisor\"\ndescription = \"Revisa código com rigor.\"\nprovider = \"anthropic\"\n")
        writeFile(userDir / "agents" / "revisor.notes.md", "- prefere PRs pequenos")
        writeFile(userDir / "agents" / "local.toml",
          "name = \"local\"\ndescription = \"Roda na máquina.\"\nprovider = \"ollama\"\n")
        let mem = MdFileAdapter(paddocksDir: dir)
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), capture,
          newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[], userDir,
          newSessionState(), env = fastDebounce(), fs = newFsAdapter())
        await inbox.put(newTaskMsg("r1", tkUserMsg, "u-agents", text))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        return reply

      discard waitFor doTest(tmpDir, "@revisor olha esse diff")
      check seen.len >= 1
      let req = seen[^1]
      check "revisor" in req.system and "Revisa código com rigor." in req.system
      check "prefere PRs pequenos" in req.system
      check req.providerOverride == "anthropic"
      check not req.providerStrict   ## a cloud provider is a preference
      check req.messages[^1].text.endsWith("@revisor olha esse diff")   ## after the turn context (E8.1)

      seen = @[]
      discard waitFor doTest(tmpDir, "@local resume isso")
      check seen.len >= 1
      check seen[^1].providerOverride == "ollama" and seen[^1].providerStrict   ## finding 2

      seen = @[]
      discard waitFor doTest(tmpDir, "@desconhecido oi")
      check seen.len >= 1
      check "Revisa código" notin seen[^1].system
      check seen[^1].providerOverride == ""

    test "a message through a bot is answered with the bot's instance persona":
      let tmpDir = getTempDir() / "donkey_test_orch_bot_persona"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)
      var seen {.threadvar.}: seq[CompletionRequest]
      seen = @[]
      proc capture(req: CompletionRequest): Result[CompletionResponse, string] {.gcsafe.} =
        {.cast(gcsafe).}: seen.add(req)
        ok(CompletionResponse(text: "ok", inputTokens: 1, outputTokens: 1))

      proc doTest(dir: string; payload: string): Future[void] {.async.} =
        ## {home}/agents holds the operator's personas; paddocks under it.
        let home = dir
        createDir(home / "agents")
        writeFile(home / "agents" / "suporte.toml",
          "name = \"suporte\"\ndescription = \"Atende o suporte da empresa.\"\nprovider = \"groq\"\n")
        let userDir = home / "paddocks" / "u-bot"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Ana")
        let mem = MdFileAdapter(paddocksDir: home / "paddocks")
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), capture,
          newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[], userDir,
          newSessionState(), env = fastDebounce(), fs = newFsAdapter(),
          botPersonas = BotPersonas(home: home, agentOf: {"suporte-tg": "suporte"}.toTable))
        await inbox.put(newTaskMsg("r1", tkUserMsg, "u-bot", payload))
        discard await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut

      waitFor doTest(tmpDir, $(%* {"text": "meu pedido sumiu", "bot": "suporte-tg"}))
      check seen.len >= 1
      check "Atende o suporte da empresa." in seen[^1].system
      check seen[^1].providerOverride == "groq"

      seen = @[]
      waitFor doTest(tmpDir, $(%* {"text": "oi", "bot": "sem-persona"}))
      check "Atende o suporte" notin seen[^1].system
      check seen[^1].providerOverride == ""

    test "userMsg produces a text reply":
      let tmpDir = getTempDir() / "donkey_test_orch"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[OutboundMessage] {.async.} =
        let userDir = dir / "u42"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Bob")
        let mem      = MdFileAdapter(paddocksDir: dir)
        let inbox    = newAsyncQueue[AgentMessage]()
        let outbox   = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubComplete, newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[],
                                   dir / "u42", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req4", tkUserMsg, "u42", "ping"))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        return reply
      let reply = waitFor doTest(tmpDir)

      check reply.text == "pong"

    test "initialHistory seeds the actor before the first turn":
      let tmpDir = getTempDir() / "donkey_test_orch_initial_history"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      type Captured = ref object
        seen: seq[ChatMessage]

      proc doTest(dir: string): Future[seq[ChatMessage]] {.async.} =
        let userDir = dir / "u-history"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Bob")
        let mem      = MdFileAdapter(paddocksDir: dir)
        let inbox    = newAsyncQueue[AgentMessage]()
        let outbox   = newAsyncQueue[OutboundMessage]()
        let captured = Captured()
        proc capture(req: CompletionRequest): Result[CompletionResponse, string] {.gcsafe.} =
          captured.seen = req.messages
          ok(CompletionResponse(text: "pong", inputTokens: 1, outputTokens: 1))
        var session = makeSessionEntry()
        session.inbox = inbox
        var initial = newHistory()
        initial.addUser("restored user")
        initial.addAssistant("restored assistant")
        let orchFut = runOrchestrator(
          inbox, addr session, outbox, mem.toRuntimePort(), capture,
          newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[], userDir,
          newSessionState(), env = fastDebounce(), fs = newFsAdapter(),
          initialHistory = initial)
        await inbox.put(newTaskMsg("req-history", tkUserMsg, "u-history", "nova pergunta"))
        discard await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        return captured.seen

      let seen = waitFor doTest(tmpDir)
      check seen.len >= 3
      check seen[0].text == "restored user"
      check seen[1].text == "restored assistant"
      check seen[^1].text.contains("nova pergunta")

    test "a restored runtime continues the transcript it was restored from":
      ## The rebuilt actor took a new session id, so the first save wrote the
      ## whole restored history to a new file stamped with the time of the
      ## restart: the conversation existed twice, the copy dated today.
      let tmpDir = getTempDir() / "donkey_test_orch_restored_transcript"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[(string, string, seq[string])] {.async.} =
        let userDir = dir / "u-restored"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Bob")
        let mem = MdFileAdapter(paddocksDir: dir)
        var earlier = newHistory()
        var lastSeq = 0'i64
        earlier.addUser("pergunta antiga")
        earlier.addAssistant("resposta antiga")
        numberMessages(earlier, lastSeq)
        mem.saveSession(UserId("u-restored"), "777", earlier)
        let path = userDir / "sessions" / "777.jsonl"
        let before = readFile(path)

        let restored = loadSessionHistory(mem.toRuntimePort(), newFsAdapter(),
                                          UserId("u-restored"))
        let inbox  = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        state.messageSeq = restored.lastSeq
        let orchFut = runOrchestrator(
          inbox, addr session, outbox, mem.toRuntimePort(), stubComplete,
          newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[], userDir,
          state, env = fastDebounce(), fs = newFsAdapter(),
          initialHistory = restored.history,
          initialSessionId = restored.sessionId)
        await inbox.put(newTaskMsg("req-restored", tkUserMsg, "u-restored", "pergunta nova"))
        discard await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        var files: seq[string]
        for kind, file in walkDir(userDir / "sessions"):
          if kind == pcFile: files.add(extractFilename(file))
        return (before, readFile(path), files)

      let (before, after, files) = waitFor doTest(tmpDir)
      check files == @["777.jsonl"]
      ## What was stored is untouched, times included; the new turn follows.
      check after.startsWith(before)
      check after.len > before.len
      check after.count("pergunta antiga") == 1
      check "pergunta nova" in after[before.len .. ^1]

    test "brand-new api user skips onboarding and gets a terminal answer":
      let tmpDir = getTempDir() / "donkey_test_orch_api_new_user"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[OutboundMessage] {.async.} =
        let userDir = dir / "api_alice"
        createDir(userDir)
        let mem      = MdFileAdapter(paddocksDir: dir)
        let inbox    = newAsyncQueue[AgentMessage]()
        let outbox   = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubComplete,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[],
                                   userDir, state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-api-new", tkUserMsg, "api:alice", "ping"))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        return reply

      let reply = waitFor doTest(tmpDir)
      check reply.replyKind == rkFinalAnswer
      check reply.text == "pong"

    test "the task bridge token reaches the outbound terminal":
      let tmpDir = getTempDir() / "donkey_test_orch_bridge_token"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[OutboundMessage] {.async.} =
        let userDir = dir / "api_alice"
        createDir(userDir)
        let mem      = MdFileAdapter(paddocksDir: dir)
        let inbox    = newAsyncQueue[AgentMessage]()
        let outbox   = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubComplete,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[],
                                   userDir, state, env = fastDebounce())
        var task = newTaskMsg("req-api-token", tkUserMsg, "api:alice", "ping")
        task.bridgeToken = 7'u64
        await inbox.put(task)
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        return reply

      let reply = waitFor doTest(tmpDir)
      check reply.replyKind == rkFinalAnswer
      check reply.bridgeToken == 7'u64

    test "a channel turn leaves the outbound token at zero":
      let tmpDir = getTempDir() / "donkey_test_orch_no_token"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[OutboundMessage] {.async.} =
        let userDir = dir / "u-no-token"
        createDir(userDir)
        let mem      = MdFileAdapter(paddocksDir: dir)
        let inbox    = newAsyncQueue[AgentMessage]()
        let outbox   = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubComplete,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[],
                                   userDir, state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-no-token", tkUserMsg, "u-no-token", "ping"))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        return reply

      let reply = waitFor doTest(tmpDir)
      check reply.bridgeToken == 0'u64

    test "brand-new interactive user still enters onboarding":
      let tmpDir = getTempDir() / "donkey_test_orch_interactive_new_user"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[OutboundMessage] {.async.} =
        let userDir = dir / "u-new"
        createDir(userDir)
        let mem      = MdFileAdapter(paddocksDir: dir)
        let inbox    = newAsyncQueue[AgentMessage]()
        let outbox   = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubComplete,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[],
                                   userDir, state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-interactive-new", tkUserMsg, "u-new", "ping"))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        return reply

      let reply = waitFor doTest(tmpDir)
      check reply.replyKind == rkChannel
      check reply.text != "pong"
      check reply.keyboard.len > 0

    test "final response strips thought tags and masks leaked secrets":
      let tmpDir = getTempDir() / "donkey_test_orch_sanitize"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc leakyComplete(req: CompletionRequest): Result[CompletionResponse, string] =
        ok(CompletionResponse(
          text: "<thinking>internal plan</thinking>final key: sk-abcdefghijklmnopqrstuvwxyz1234",
          inputTokens: 1,
          outputTokens: 1,
        ))

      proc doTest(dir: string): Future[OutboundMessage] {.async.} =
        let userDir = dir / "u-sanitize"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Bob")
        let mem      = MdFileAdapter(paddocksDir: dir)
        let inbox    = newAsyncQueue[AgentMessage]()
        let outbox   = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), leakyComplete,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[],
                                   dir / "u-sanitize", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-sanitize", tkUserMsg, "u-sanitize", "ping"))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        return reply

      let reply = waitFor doTest(tmpDir)

      check "<thinking>" notin reply.text
      check "internal plan" notin reply.text
      check "sk-abcdefghijklmnopqrstuvwxyz1234" notin reply.text
      check "[REDACTED]" in reply.text
      check "final key:" in reply.text

    test "final response with only thought tags falls back to ellipsis":
      let tmpDir = getTempDir() / "donkey_test_orch_only_thinking"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc thinkingOnly(req: CompletionRequest): Result[CompletionResponse, string] =
        ok(CompletionResponse(
          text: "<thinking>internal only</thinking>\n",
          inputTokens: 1,
          outputTokens: 1,
        ))

      proc doTest(dir: string): Future[OutboundMessage] {.async.} =
        let userDir = dir / "u-thinking"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Bob")
        let mem      = MdFileAdapter(paddocksDir: dir)
        let inbox    = newAsyncQueue[AgentMessage]()
        let outbox   = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), thinkingOnly,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[],
                                   dir / "u-thinking", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-thinking", tkUserMsg, "u-thinking", "ping"))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        return reply

      let reply = waitFor doTest(tmpDir)
      check reply.text == "..."

    test "heartbeat task is processed as an agent turn":
      let tmpDir = getTempDir() / "donkey_test_orch_heartbeat"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[OutboundMessage] {.async.} =
        let userDir = dir / "u-heartbeat"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Bob")
        let mem      = MdFileAdapter(paddocksDir: dir)
        let inbox    = newAsyncQueue[AgentMessage]()
        let outbox   = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubComplete,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[],
                                   dir / "u-heartbeat", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-hb", tkHeartbeat, "u-heartbeat",
          "Heartbeat automático.\nTarefas pendentes:\n- [ ] Review the logs"))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        return reply

      let reply = waitFor doTest(tmpDir)

      check reply.text == "pong"

    test "a scheduled task is processed as an agent turn":
      ## `tkSchedule` must not be discarded by the actor gate, and it runs with
      ## the same background rules as a heartbeat (no progress chatter).
      let tmpDir = getTempDir() / "donkey_test_orch_schedule"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[OutboundMessage] {.async.} =
        let userDir = dir / "u-schedule"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Bob")
        let mem      = MdFileAdapter(paddocksDir: dir)
        let inbox    = newAsyncQueue[AgentMessage]()
        let outbox   = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubComplete,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[],
                                   dir / "u-schedule", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-sched", tkSchedule, "u-schedule",
          "Resumo diário.\n\n[schedule daily fired at 1700000000000 ms]"))
        ## Bounded: if the actor gate ever drops `tkSchedule` again, the test
        ## must fail here instead of hanging the whole suite.
        let replyFut = outbox.get()
        let arrived = await withTimeout(replyFut, 5.seconds)
        await inbox.put(newCancelMsg())
        await orchFut
        if not arrived:
          raise newException(ValueError, "scheduled task produced no reply")
        return await replyFut

      let reply = waitFor doTest(tmpDir)

      check reply.text == "pong"

    test "a scheduled turn is not captured as a memory; a person's turn is":
      let tmpDir = getTempDir() / "donkey_test_orch_schedule_capture"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir, user: string; kind: TaskKind; text: string): Future[string] {.async.} =
        let userDir = dir / user
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Bob")
        let mem      = MdFileAdapter(paddocksDir: dir)
        let inbox    = newAsyncQueue[AgentMessage]()
        let outbox   = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubComplete,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[],
                                   userDir, state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-cap", kind, user, text))
        let replyFut = outbox.get()
        let arrived = await withTimeout(replyFut, 5.seconds)
        await inbox.put(newCancelMsg())
        await orchFut
        if not arrived:
          raise newException(ValueError, "turn produced no reply")
        let memoryPath = userDir / "MEMORY.md"
        return (if fileExists(memoryPath): readFile(memoryPath) else: "")

      let scheduled = waitFor doTest(tmpDir, "u-sched-cap", tkSchedule,
        "Resumo diário das pendências.\n\n[schedule daily fired at 1700000000000 ms]")
      check "Resumo diário" notin scheduled
      let person = waitFor doTest(tmpDir, "u-person-cap", tkUserMsg,
        "Resumo diário das pendências, por favor.")
      check "Resumo diário" in person

    test "a subagent result is processed as a new agent turn":
      ## `tkSubagentResult` is delivered by the background completion rail and
      ## must pass the same actor gate as a heartbeat or scheduled task.
      let tmpDir = getTempDir() / "donkey_test_orch_subagent_result"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[OutboundMessage] {.async.} =
        let userDir = dir / "u-subagent"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Bob")
        let mem    = MdFileAdapter(paddocksDir: dir)
        let inbox  = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubComplete,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[],
                                   dir / "u-subagent", state, env = fastDebounce())
        await inbox.put(newTaskMsg("subagent-sub-1", tkSubagentResult, "u-subagent",
          "[Subagente sub-1 completed]\n\nresultado final"))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        return reply

      let reply = waitFor doTest(tmpDir)

      check reply.text == "pong"

    test "subagent result during onboarding is surfaced, not dropped":
      ## A background completion is not an onboarding question: with nobody to
      ## answer it as a turn, it must still reach the user instead of vanishing.
      let tmpDir = getTempDir() / "donkey_test_orch_subagent_onboarding"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[(OutboundMessage, int)] {.async.} =
        let userDir = dir / "u-subagent-new"
        createDir(userDir)
        let mem = MdFileAdapter(paddocksDir: dir)
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var providerCalls = 0
        let countingComplete =
          proc(req: CompletionRequest): Result[CompletionResponse, string] {.gcsafe.} =
            {.cast(gcsafe).}: inc providerCalls
            ok(CompletionResponse(text: "pong", inputTokens: 1, outputTokens: 1))
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), countingComplete,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[],
                                   dir / "u-subagent-new", state, env = fastDebounce())
        await inbox.put(newTaskMsg("subagent-sub-2", tkSubagentResult, "u-subagent-new",
          "[Subagente sub-2 completed]\n\nresultado final"))
        let replyFut = outbox.get()
        let arrived = await withTimeout(replyFut, 5.seconds)
        await inbox.put(newCancelMsg())
        await orchFut
        if not arrived:
          raise newException(ValueError, "subagent result was dropped")
        return (await replyFut, providerCalls)

      let (reply, providerCalls) = waitFor doTest(tmpDir)

      check "resultado final" in reply.text
      check providerCalls == 0

    test "heartbeat is ignored while onboarding is still pending":
      let tmpDir = getTempDir() / "donkey_test_orch_heartbeat_onboarding_guard"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[(int, int)] {.async.} =
        let userDir = dir / "u-heartbeat-new"
        createDir(userDir)
        let mem = MdFileAdapter(paddocksDir: dir)
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var providerCalls = 0
        let countingComplete =
          proc(req: CompletionRequest): Result[CompletionResponse, string] {.gcsafe.} =
            {.cast(gcsafe).}: inc providerCalls
            ok(CompletionResponse(text: "pong", inputTokens: 1, outputTokens: 1))
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), countingComplete,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[],
                                   dir / "u-heartbeat-new", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-hb", tkHeartbeat, "u-heartbeat-new",
          "Heartbeat automático.\nTarefas pendentes:\n- [ ] Review the logs"))
        await sleepAsync(chronos.milliseconds(50))
        await inbox.put(newCancelMsg())
        await orchFut
        return (outbox.len, providerCalls)

      let (outboxLen, providerCalls) = waitFor doTest(tmpDir)

      check outboxLen == 0
      check providerCalls == 0

    test "empty LLM text triggers re-prompt — second call returns real answer":
      let tmpDir = getTempDir() / "donkey_test_retry"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)
      retryStubCalls = 0

      proc doTest(dir: string): Future[OutboundMessage] {.async.} =
        let userDir = dir / "u1"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Test")
        let mem    = MdFileAdapter(paddocksDir: dir)
        let inbox  = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubCompleteRetry, newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[],
                                   dir / "u1", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req6", tkUserMsg, "u1", "hello"))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        return reply
      let reply = waitFor doTest(tmpDir)

      check reply.text    == "pong"
      check retryStubCalls == 2

    test "model that always returns empty exhausts retries and replies with error":
      let tmpDir = getTempDir() / "donkey_test_empty"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[OutboundMessage] {.async.} =
        let userDir = dir / "u1"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Test")
        let mem    = MdFileAdapter(paddocksDir: dir)
        let inbox  = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubCompleteEmpty, newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[],
                                   dir / "u1", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req5", tkUserMsg, "u1", "hello"))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        return reply
      let reply = waitFor doTest(tmpDir)

      ## Re-prompting exhausts MaxToolRoundsOrch → error message in reply text.
      check reply.text.contains("exceeded")

    test "session transcript numbers each message once across saves":
      let tmpDir = getTempDir() / "donkey_test_orch_transcript"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[seq[string]] {.async.} =
        let userDir = dir / "u-seq"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Bob")
        let mem      = MdFileAdapter(paddocksDir: dir)
        let inbox    = newAsyncQueue[AgentMessage]()
        let outbox   = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubComplete, newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[],
                                   dir / "u-seq", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-a", tkUserMsg, "u-seq", "ping"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-b", tkUserMsg, "u-seq", "ping"))
        discard await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        var lines: seq[string]
        for kind, path in walkDir(userDir / "sessions"):
          if kind == pcFile and path.endsWith(".jsonl"):
            for raw in readFile(path).splitLines():
              if raw.strip.len > 0:
                lines.add(raw)
        return lines

      let lines = waitFor doTest(tmpDir)
      ## Two identical exchanges: by content the second looks already stored.
      check lines.len == 4
      var numbers: seq[int]
      for raw in lines:
        numbers.add(parseJson(raw){"seq"}.getInt(0))
      check numbers == @[1, 2, 3, 4]

    test "auto memory capture stores long turns without the old 500-char truncation":
      let tmpDir = getTempDir() / "donkey_test_memory_capture_long"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc longComplete(req: CompletionRequest): Result[CompletionResponse, string] =
        ok(CompletionResponse(
          text: longText("Resposta longa:", 900),
          inputTokens: 1,
          outputTokens: 1,
        ))

      proc doTest(dir: string): Future[string] {.async.} =
        let userDir = dir / "u-long-memory"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Test")
        let mem = MdFileAdapter(paddocksDir: dir)
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), longComplete,
          newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[], dir / "u-long-memory", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-long", tkUserMsg, "u-long-memory", longText("Pergunta longa:", 900)))
        discard await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        readFile(userDir / "MEMORY.md")

      let saved = waitFor doTest(tmpDir)
      check saved.contains("Resposta longa:")
      check saved.contains("bloco_de_texto bloco_de_texto bloco_de_texto")
      check not saved.contains("[…truncated]")

    test "auto memory capture skips operational self-reports":
      let tmpDir = getTempDir() / "donkey_test_memory_capture_skip_operational"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[bool] {.async.} =
        let userDir = dir / "u-skip-memory"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Test")
        let mem = MdFileAdapter(paddocksDir: dir)
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubOperationalMemoryFailure,
          newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[], dir / "u-skip-memory", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-skip", tkUserMsg, "u-skip-memory",
          "Pesquise online por Mythos e registre na memória tudo o que descobriu."))
        discard await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        fileExists(userDir / "MEMORY.md")

      let hasMemory = waitFor doTest(tmpDir)
      check not hasMemory

    test "a turn whose provider failed still keeps what the person said":
      let tmpDir = getTempDir() / "donkey_test_memory_capture_failed"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc failing(req: CompletionRequest): Result[CompletionResponse, string] =
        err("HTTP 503 upstream unavailable")

      proc doTest(dir: string): Future[string] {.async.} =
        let userDir = dir / "u-failed-memory"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Test")
        let mem = MdFileAdapter(paddocksDir: dir)
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), failing,
          newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[], dir / "u-failed-memory", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-failed", tkUserMsg, "u-failed-memory",
          "A senha do wifi da casa nova é girassol42."))
        discard await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        if fileExists(userDir / "MEMORY.md"): readFile(userDir / "MEMORY.md") else: ""

      let saved = waitFor doTest(tmpDir)
      check "girassol42" in saved
      check "no reply" in saved

    test "with traces on, a turn leaves one line about it, and nothing it said":
      let tmpDir = getTempDir() / "donkey_test_turn_trace"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc answer(req: CompletionRequest): Result[CompletionResponse, string] =
        ok(CompletionResponse(text: "a resposta secreta", inputTokens: 7, outputTokens: 3))

      proc doTest(dir: string): Future[string] {.async.} =
        ## Paddocks live at {home}/paddocks/{uuid}: traces go under {home}/state.
        let paddocks = dir / "paddocks"
        let userDir = paddocks / "u-trace"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Test")
        let mem = MdFileAdapter(paddocksDir: paddocks)
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let env = environmentOf({"DONKEY_DEBOUNCE_MIN_MS": "10",
                                 "DONKEY_DEBOUNCE_SHORT_EXT_MS": "10",
                                 "DONKEY_TRACES": "on"})
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), answer,
          newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[], userDir, state, env = env,
          fs = newFsAdapter())
        await inbox.put(newTaskMsg("req-trace", tkUserMsg, "u-trace", "uma pergunta privada"))
        discard await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        var lines = ""
        for kind, path in walkDir(dir / "state" / "traces"):
          lines.add readFile(path)
        lines

      let lines = waitFor doTest(tmpDir)
      check lines.strip.splitLines.len == 1
      let j = parseJson(lines.strip)
      check j["user"].getStr == "u-trace"
      check j["outcome"].getStr == "ok"
      check j["tokens"]["input"].getInt == 7
      check "privada" notin lines and "secreta" notin lines

    test "a turn is journalled from its start to its end":
      let tmpDir = getTempDir() / "donkey_test_journal_turn"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)
      let spy = JournalSpy()
      waitFor journalTurn(tmpDir, "u-j1", stubComplete,
        newTaskMsg("req-j1", tkUserMsg, "u-j1", "resume o relatório", ckTelegram, "10:20"), spy)
      check spy.events.len == 2
      check spy.events[0].startsWith("begin ")
      check spy.events[1] == "finish " & spy.records[0].id
      let r = spy.records[0]
      check r.userId == "u-j1" and r.channel == ckTelegram and r.replyTo == "10:20"
      check r.preview == "resume o relatório"
      check r.payload == "resume o relatório"
      check r.resumes == 0 and r.effects.len == 0

    test "a tool with an effect is journalled before it runs; a reading tool is not":
      let tmpDir = getTempDir() / "donkey_test_journal_effect"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)
      proc complete(req: CompletionRequest): Result[CompletionResponse, string] {.gcsafe.} =
        if req.messages.len > 0 and req.messages[^1].role == "user":
          return ok(CompletionResponse(toolCalls: @[
            ToolCallRequest(id: "c1", name: "calc", inputJson: """{"expression":"1+1"}"""),
            ToolCallRequest(id: "c2", name: "send_email", inputJson: "{}")]))
        ok(CompletionResponse(text: "feito"))
      let spy = JournalSpy()
      waitFor journalTurn(tmpDir, "u-j2", complete,
        newTaskMsg("req-j2", tkUserMsg, "u-j2", "manda o email"), spy,
        tools = @[ToolDescription(name: "send_email")])
      check spy.events.len == 3
      check spy.events[1] == "effect send_email"
      check spy.events[2].startsWith("finish ")

    test "a turn the provider failed still ends in the journal":
      let tmpDir = getTempDir() / "donkey_test_journal_failed"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)
      let spy = JournalSpy()
      waitFor journalTurn(tmpDir, "u-j3", stubProvider500,
        newTaskMsg("req-j3", tkUserMsg, "u-j3", "oi"), spy)
      check spy.events.len == 2
      check spy.events[1].startsWith("finish ")

    test "a scheduled turn is not journalled: it fires again":
      let tmpDir = getTempDir() / "donkey_test_journal_schedule"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)
      let spy = JournalSpy()
      waitFor journalTurn(tmpDir, "u-j4", stubComplete,
        newTaskMsg("req-j4", tkSchedule, "u-j4", "lembrete"), spy)
      check spy.events.len == 0

    test "a replayed turn keeps its journal id and counts the replay":
      let tmpDir = getTempDir() / "donkey_test_journal_resumed"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)
      let spy = JournalSpy()
      var msg = newTaskMsg("req-j5", tkUserMsg, "u-j5", "de novo")
      msg.resumeOf = "1800-abc"
      waitFor journalTurn(tmpDir, "u-j5", stubComplete, msg, spy)
      check spy.events == @["begin 1800-abc", "finish 1800-abc"]
      check spy.records[0].resumes == 1

    test "provider errors are explained without leaking raw payloads":
      let tmpDir = getTempDir() / "donkey_test_provider_error_explain"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[OutboundMessage] {.async.} =
        let userDir = dir / "u1"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Test")
        writeFile(userDir / "PREFERENCES.md", "provider = \"minimax\"\nmodel = \"MiniMax-M2\"\n")
        let mem    = MdFileAdapter(paddocksDir: dir)
        let inbox  = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(
          inbox, addr session, outbox, mem.toRuntimePort(),
          stubProvider500, newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[],
          dir / "u1", state, errorExplainFn = stubErrorExplainer, env = fastDebounce())
        await inbox.put(newTaskMsg("req-err", tkUserMsg, "u1", "hello"))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        reply

      let reply = waitFor doTest(tmpDir)
      check reply.text.contains("falhou temporariamente")
      check not reply.text.contains("request_id")
      check not reply.text.contains("server_error")

    test "cancel shuts down orchestrator cleanly":
      let tmpDir = getTempDir() / "donkey_test_cancel"
      removeDir(tmpDir)
      createDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string) {.async.} =
        let inbox  = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        let mem    = MdFileAdapter(paddocksDir: dir)
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let fut    = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubComplete, newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[],
                                     dir / "u1", state, env = fastDebounce())
        await inbox.put(newCancelMsg())
        await fut
      waitFor doTest(tmpDir)
      check true

    test "reset bootstrap clears profile and returns next turn to onboarding":
      let tmpDir = getTempDir() / "donkey_test_reset_bootstrap"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[(OutboundMessage, OutboundMessage, int, seq[string])] {.async.} =
        let userDir = dir / "u-reset"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Bob")
        writeFile(userDir / "PREFERENCES.md", "language = \"pt-BR\"")
        let mem    = MdFileAdapter(paddocksDir: dir)
        let inbox  = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var logMessages: seq[string] = @[]
        let orchLog = newLogger("test.orch", lvlInfo,
          sink = proc(e: LogEntry) {.gcsafe.} =
            if e.level == lvlInfo:
              {.cast(gcsafe).}: logMessages.add(e.message))
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubComplete,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[], dir / "u-reset",
                                   state, log = orchLog, env = fastDebounce())
        await inbox.put(newTaskMsg("req-reset-1", tkUserMsg, "u-reset", "ping"))
        let firstReply = await outbox.get()
        await inbox.put(newTaskMsg("req-reset-2", tkReset, "u-reset", ""))
        let resetReply = await outbox.get()
        await inbox.put(newTaskMsg("req-reset-3", tkUserMsg, "u-reset", "oi"))
        await sleepAsync(chronos.milliseconds(50))
        await inbox.put(newCancelMsg())
        await orchFut
        return (firstReply, resetReply, outbox.len, logMessages)

      let (firstReply, resetReply, pendingOutbox, logMessages) = waitFor doTest(tmpDir)

      check firstReply.text == "pong"
      check resetReply.text.contains("Bootstrap reiniciado")
      check resetReply.text.contains("Como quer definir minha personalidade?")
      check resetReply.keyboard.len > 0
      check pendingOutbox == 0
      check logMessages.anyIt(it.contains("reset bootstrap: started"))
      check logMessages.anyIt(it.contains("reset bootstrap: completed; onboarding ready"))
      check not fileExists(tmpDir / "u-reset" / "USER.md")
      check not fileExists(tmpDir / "u-reset" / "PREFERENCES.md")

    test "reset bootstrap stays in onboarding without calling provider on the next plain text":
      let tmpDir = getTempDir() / "donkey_test_reset_bootstrap_provider_guard"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[(OutboundMessage, int, int)] {.async.} =
        let userDir = dir / "u-reset-guard"
        createDir(userDir)
        writeFile(userDir / "USER.md", "# Bob")
        writeFile(userDir / "PREFERENCES.md", "language = \"pt-BR\"")
        let mem    = MdFileAdapter(paddocksDir: dir)
        let inbox  = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var providerCalls = 0
        let countingComplete =
          proc(req: CompletionRequest): Result[CompletionResponse, string] {.gcsafe.} =
            {.cast(gcsafe).}:
              inc providerCalls
            ok(CompletionResponse(text: "pong", inputTokens: 1, outputTokens: 1))
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), countingComplete,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[], dir / "u-reset-guard", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-reset-1", tkReset, "u-reset-guard", ""))
        let resetReply = await outbox.get()
        await inbox.put(newTaskMsg("req-reset-2", tkUserMsg, "u-reset-guard", "oi"))
        await sleepAsync(chronos.milliseconds(50))
        await inbox.put(newCancelMsg())
        await orchFut
        return (resetReply, outbox.len, providerCalls)

      let (resetReply, pendingOutbox, providerCalls) = waitFor doTest(tmpDir)

      check resetReply.text.contains("Bootstrap reiniciado")
      check resetReply.text.contains("Como quer definir minha personalidade?")
      check pendingOutbox == 0
      check providerCalls == 0

    test "telegram onboarding callback edits the same bootstrap message":
      let tmpDir = getTempDir() / "donkey_test_tg_bootstrap_edits"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[(OutboundMessage, OutboundMessage)] {.async.} =
        let mem = MdFileAdapter(paddocksDir: dir)
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubComplete,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[], dir / "u-tg-bootstrap", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-tg-1", tkUserMsg, "u-tg-bootstrap", "oi", ckTelegram, "101"))
        let wakeupReply = await outbox.get()
        await inbox.put(newTaskMsg("req-tg-2", tkPersonalityChoice, "u-tg-bootstrap",
                                   "personality:mode:guided", ckTelegram, "555"))
        let guidedReply = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        (wakeupReply, guidedReply)

      let (wakeupReply, guidedReply) = waitFor doTest(tmpDir)
      check wakeupReply.keyboard.len > 0
      check wakeupReply.replacementSlot == "bootstrap"
      check guidedReply.text.contains("sortear")
      check guidedReply.keyboard.len > 0
      check guidedReply.replacementSlot == "bootstrap"

    test "heartbeat remains blocked after agent name choice until user profile completes":
      let tmpDir = getTempDir() / "donkey_test_orch_heartbeat_name_guard"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[(int, int, int)] {.async.} =
        let mem = MdFileAdapter(paddocksDir: dir)
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var providerCalls = 0
        let countingComplete =
          proc(req: CompletionRequest): Result[CompletionResponse, string] {.gcsafe.} =
            {.cast(gcsafe).}: inc providerCalls
            ok(CompletionResponse(text: "pong", inputTokens: 1, outputTokens: 1))
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), countingComplete,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[], dir / "u-heartbeat-mid-bootstrap", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-mid-1", tkUserMsg, "u-heartbeat-mid-bootstrap", "oi", ckTelegram, "101"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-mid-2", tkPersonalityChoice, "u-heartbeat-mid-bootstrap", "personality:mode:guided", ckTelegram, "555"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-mid-3", tkPersonalityChoice, "u-heartbeat-mid-bootstrap", "personality:traits:birth:1", ckTelegram, "555"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-mid-6", tkPersonalityChoice, "u-heartbeat-mid-bootstrap", "personality:traits:keep", ckTelegram, "555"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-mid-7", tkUserMsg, "u-heartbeat-mid-bootstrap", "Seu nome será Nex", ckTelegram, "555"))
        let nameReply = await outbox.get()
        let beforeHeartbeat = providerCalls
        await inbox.put(newTaskMsg("req-mid-hb", tkHeartbeat, "u-heartbeat-mid-bootstrap", "review pending"))
        await sleepAsync(chronos.milliseconds(50))
        await inbox.put(newCancelMsg())
        await orchFut
        (beforeHeartbeat, providerCalls, if nameReply.text.contains("me conta um pouco sobre você"): 1 else: 0)

      let (beforeHeartbeat, providerCalls, sawNamePrompt) = waitFor doTest(tmpDir)
      check providerCalls == beforeHeartbeat
      check sawNamePrompt == 1

  suite "payload helpers":

    test "decodeUserPayload keeps plain text unchanged":
      let payload = decodeUserPayload("hello")
      check payload.text == "hello"
      check payload.mediaUrl == ""
      check payload.recentContext == ""

    test "decodeUserPayload extracts JSON envelope":
      let payload = decodeUserPayload("""{"text":"hello","mediaUrl":"https://x/y.png","recentContext":"User: oi"}""")
      check payload.text == "hello"
      check payload.mediaUrl == "https://x/y.png"
      check payload.recentContext == "User: oi"

    test "mergeUserPayloads keeps first recent context and merges text":
      let merged = mergeUserPayloads([
        """{"text":"hello","recentContext":"User: oi"}""",
        "world",
      ])
      let payload = decodeUserPayload(merged)
      check payload.text == "hello\n\nworld"
      check payload.recentContext == "User: oi"

  suite "tool loop helpers":

    test "recentRepeatCount counts trailing matching tool and args only":
      let tc = ToolCallRequest(id: "1", name: "search", inputJson: """{"q":"nim"}""")
      let recent = @[
        ("search", """{"q":"nim"}"""),
        ("search", """{"q":"zig"}"""),
        ("bash", """{"command":"pwd"}"""),
        ("search", """{"q":"nim"}"""),
      ]
      check recentRepeatCount(recent, tc) == 1

    test "withRegisteredToolCall keeps only the last 30 entries":
      var recent: seq[(string, string)] = @[]
      for i in 0 .. 30:
        recent = withRegisteredToolCall(recent, ToolCallRequest(
          id: $i, name: "tool" & $i, inputJson: """{"i":""" & $i & "}"))
      check recent.len == 30
      check recent[0] == ("tool1", """{"i":1}""")
      check recent[^1] == ("tool30", """{"i":30}""")

    test "buildToolProgressText keeps only the last five lines and truncates":
      let toolResult = "l1\nl2\nl3\nl4\nl5\nl6"
      let text = buildToolProgressText("search", 3, toolResult)
      check text.contains("`search`")
      check text.contains("[3]")
      check text.contains("```")
      check not text.contains("l1")
      check text.contains("l2\nl3\nl4\nl5\nl6")

    test "isQuietHeartbeatText recognizes no-op heartbeat summaries":
      check isQuietHeartbeatText("Tudo quiet. Apenas atualizei o timestamp de Last memory review.\n\nSem ação necessária.")
      check isQuietHeartbeatText("Heartbeat 2026-04-23T13:46:12Z — Tudo quiet. Sem alterações.")
      check isQuietHeartbeatText("Heartbeat 2026-04-24T13:20:07Z — HEARTBEAT.md: tudo [x]. Sem tarefas pendentes.\n\n— 🫡")
      check isQuietHeartbeatText("Heartbeat 2026-04-26T14:07:52Z — Checklist limpo, sem ação.\n\n— 🫡")
      check isQuietHeartbeatText("— 🫡")
      check not isQuietHeartbeatText("Há tarefa pendente no HEARTBEAT.md.")

    test "finalizeNormalTurn suppresses quiet heartbeat replies and progress":
      proc doTest() {.async.} =
        let outbox = newAsyncQueue[OutboundMessage]()
        let loopResult = ToolLoopRunResult(
          finalText: "Tudo quiet. Apenas atualizei o timestamp de Last memory review.\n\nSem ação necessária.",
          done: true,
          toolCallCount: 2,
        )
        var warned = new(HashSet[ChannelKind])
        warned[] = initHashSet[ChannelKind]()
        await finalizeNormalTurn(
          outbox, UserId("u1"), ckTelegram, "", "stream-1", StreamFactory(),
          suppressProgress = true, suppressQuietFinal = true,
          showReasoning = false, loopResult = loopResult, warned = warned)
        doAssert not (await withTimeout(outbox.get(), 100.milliseconds))
      waitFor doTest()

    test "finalizeNormalTurn sends voice instead of text when the reader is on (E19.2)":
      proc doTest() {.async.} =
        let outbox = newAsyncQueue[OutboundMessage]()
        let loopResult = ToolLoopRunResult(finalText: "**Pronto** 👍", done: true)
        let voiceReply: VoiceReplyFn = proc(text: string):
            Future[Result[OutboundMessage, string]] {.async.} =
          doAssert text == "Pronto"
          ok(OutboundMessage(userId: UserId("u1"), channel: ckTelegram,
                             mediaUrl: "attachments/voice.opus"))
        var warned = new(HashSet[ChannelKind])
        warned[] = initHashSet[ChannelKind]()
        await finalizeNormalTurn(
          outbox, UserId("u1"), ckTelegram, "", "stream-1", StreamFactory(),
          suppressProgress = true, suppressQuietFinal = false,
          showReasoning = false, loopResult = loopResult,
          voiceReply = voiceReply, warned = warned)
        let sent = await outbox.get()
        doAssert sent.mediaUrl.endsWith(".opus")
        doAssert sent.text.len == 0
      waitFor doTest()

    test "finalizeNormalTurn falls back to text with a one-time notice when voice fails":
      proc doTest(): Future[(string, string)] {.async.} =
        let outbox = newAsyncQueue[OutboundMessage]()
        let loopResult = ToolLoopRunResult(finalText: "resposta", done: true)
        let failing: VoiceReplyFn = proc(text: string):
            Future[Result[OutboundMessage, string]] {.async.} =
          err("channel without voice")
        var warned = new(HashSet[ChannelKind])
        warned[] = initHashSet[ChannelKind]()
        for _ in 1 .. 2:
          await finalizeNormalTurn(
            outbox, UserId("u1"), ckTelegram, "", "stream-1", StreamFactory(),
            suppressProgress = true, suppressQuietFinal = false,
            showReasoning = false, loopResult = loopResult,
            voiceReply = failing, warned = warned)
        let first = await outbox.get()
        let second = await outbox.get()
        return (first.text, second.text)
      let (first, second) = waitFor doTest()
      check "voz" in first and "resposta" in first
      check second == "resposta"

  suite "voice decides approval (E20.3)":
    proc voiceTurn(transcript: string): Future[(string, ApprovalStatus)] {.async.} =
      let dir = getTempDir() / "donkey_orch_voice_decide"
      removeDir(dir)
      createDir(dir / "u1" / "attachments")
      writeFile(dir / "u1" / "USER.md", "# Test")
      writeFile(dir / "u1" / "attachments" / "voice.ogg", "ogg")
      let mem = MdFileAdapter(paddocksDir: dir)
      let store = newApprovalStore(dir / "state" / "approvals.json")
      configureApprovalService(store.toApprovalPort(), @["bash"])
      defer: resetApprovalService()
      let req = store.create("u1", "telegram", "bash", "ls", 60_000, epochMs()).get()
      let fakeHttp = HttpRuntimePort(
        post: proc(url, body: string; headers: seq[HttpHeader] = @[]):
                Result[HttpResponse, string] {.gcsafe, raises: [].} =
          ok(HttpResponse(status: 200, body: $(%* {"text": transcript}))))
      voiceCompleteCalls = 0
      let completeFn: CompleteFn =
        proc(req: CompletionRequest): Result[CompletionResponse, string]
            {.gcsafe, raises: [].} =
          inc voiceCompleteCalls
          ok(CompletionResponse(text: "pong"))
      let inbox = newAsyncQueue[AgentMessage]()
      let outbox = newAsyncQueue[OutboundMessage]()
      var session = makeSessionEntry()
      session.inbox = inbox
      let env = environmentOf({"DONKEY_DEBOUNCE_MIN_MS": "10",
                               "DONKEY_DEBOUNCE_SHORT_EXT_MS": "10",
                               "DONKEY_STT_API_KEY": "k"})
      let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(),
        completeFn, fakeHttp, StreamFactory(), @[], @[], dir / "u1",
        newSessionState(), env = env, fs = newFsAdapter())
      let msg = InboundMessage(userId: UserId("u1"), channel: ckTelegram,
        text: "[nota]", mediaKind: imkVoice,
        mediaFileName: "attachments/voice.ogg", mediaMimeType: "audio/ogg",
        mediaDurationSec: 4)
      await inbox.put(newTaskMsg("m1", tkUserMsg, "u1", encodeSessionPayload(msg)))
      let sent = await outbox.get()
      await inbox.put(newCancelMsg())
      await orchFut
      let finalStatus = store.status(req.id).get()
      removeDir(dir)
      return (sent.text, finalStatus)

    test "transcribed sim decides without a model call":
      let (text, status) = waitFor voiceTurn("sim")
      check voiceCompleteCalls == 0
      check "Aprovado" in text
      check status == apsApproved

    test "transcribed sim with more words does not decide":
      let (text, status) = waitFor voiceTurn("sim, e manda também o relatório")
      check voiceCompleteCalls >= 1
      check status == apsPending
      check text == "pong"

  suite "normal turn helpers":

    test "addUserTurn appends plain text and never trims: compaction bounds the history (E8.5)":
      var history = newHistory()
      for i in 0 .. 19:
        history.addUser("m" & $i)
      let updated = addUserTurn(history, "latest", "")
      check updated.len == 21
      check updated[^1].text == "latest"
      check updated[0].text == "m0"   ## the beginning never moves: append-only, cache-friendly

    test "addUserTurn appends image messages when media exists":
      let updated = addUserTurn(newHistory(), "look", "https://x/y.png")
      check updated.len == 1
      check updated[0].text == "look"
      check updated[0].imageUrl == "https://x/y.png"

    test "buildSystemBase includes tools suffix":
      let systemBase = buildSystemBase(PersonalityTraits(), "", "\n\n## Available tools\n- x")
      check systemBase.contains("Respond in the user's preferred language.")
      check systemBase.contains("## Available tools")

    test "orchToolsSuffix teaches manage_skills for missing capabilities":
      let suffix = orchToolsSuffix(@[
        ToolDescription(
          name: ManageSkillsToolName,
          description: ManageSkillsToolDescription,
          schemaJson: ManageSkillsToolSchema,
        )
      ])
      check suffix.contains("You can install and enable skills")
      check suffix.contains("how skill installation works")
      check suffix.contains("use `manage_skills`")
      check suffix.contains("search/install/enable a skill")
      check suffix.contains("offer to search the registry")
      check suffix.contains("toolset is fixed")
      check suffix.contains("next message")

    test "buildToolLoopDoneText formats summary":
      check buildToolLoopDoneText(3) == "✅ 3 tool call(s)"

  suite "free convo pipeline":

    test "startFreeConvoContext appends user turn and trims history":
      var history = newHistory()
      for i in 0 .. 24:
        history.addUser("old-" & $i)
      let res = startFreeConvoContext(history, OnboardingRuntime(phase: opFreeConvo), "novo")
      check res.isOk
      let ctx = res.get()
      check ctx.history.len <= 20
      check ctx.history[^1].text == "novo"

    test "withFreeConvoRequest injects the onboarding system prompt":
      let ctx = FreeConvoContext(
        history: newHistory(),
        onboarding: OnboardingRuntime(phase: opFreeConvo),
      )
      let res = withFreeConvoRequest(ctx)
      check res.isOk
      check res.get().request.system == FreeConvoSystemPrompt

    test "free convo pipeline parses traits and advances to name choice":
      let res =
        startFreeConvoContext(newHistory(), OnboardingRuntime(phase: opFreeConvo), "quero algo casual") >>=
        withFreeConvoRequest >>=
        completeFreeConvo(stubFreeConvoReady) >>=
        parseFreeConvoReply >>=
        finalizeFreeConvoIdentity(stubComplete)

      check res.isOk
      let ctx = res.get()
      check ctx.parsedTraits.isSome
      check ctx.onboarding.phase == opNameChoice
      check ctx.onboarding.traits.core.startsWith("Falo casual")
      check ctx.visibleText.contains("Beleza")

  suite "guided onboarding pipeline":

    test "guided mode opens the birth with a keyboard":
      let res = startGuidedChoiceContext(OnboardingRuntime(phase: opModeChoice), "mode", "guided")
      check res.isOk
      let ctx = res.get()
      check ctx.onboarding.phase == opGuidedTraits
      check ctx.keyboard.len > 0

    test "guided pipeline samples a self, then reaches name choice":
      let c = embeddedConstellation()
      let born = startGuidedChoiceContext(
        OnboardingRuntime(phase: opGuidedTraits), "traits", "birth:3", c).get()
      check born.onboarding.traits.traits.len > 0
      let kept =
        startGuidedChoiceContext(born.onboarding, "traits", "keep", c) >>=
        finalizeGuidedChoice(stubComplete)
      check kept.isOk
      check kept.get().onboarding.phase == opNameChoice
      check kept.get().onboarding.names.len == 0

  suite "user profile pipeline":

    test "name choice updates identity and opens conversational user profile onboarding":
      let res = startUserProfileContext(
        OnboardingRuntime(
          phase: opNameChoice,
          traits: PersonalityTraits(core: "Falo casual."),
        ),
        IdentityRuntime(),
        "Seu nome será Donkey",
      )
      check res.isOk
      let ctx = res.get()
      check ctx.identity.name == "Donkey"
      check ctx.saveIdentity
      check ctx.onboarding.phase == opUserName
      check ctx.replyText.contains("me conta um pouco sobre você")

    test "language step finalizes profile and prepares USER.md":
      let res = startUserProfileContext(
        OnboardingRuntime(
          phase: opUserLanguage,
          userName: "Micelio",
          timezone: "America/Sao_Paulo",
        ),
        IdentityRuntime(name: "Donkey"),
        "Português",
      )
      check res.isOk
      let ctx = res.get()
      check ctx.onboarding.phase == opDone
      check ctx.saveUserMd
      check ctx.userMd.contains("Micelio")

  suite "control task pipeline":

    test "reset control context clears history and requests persistence":
      var history = newHistory()
      history.addUser("oi")
      let res = startResetControlContext(history, "sess-1")
      check res.isOk
      let ctx = res.get()
      check ctx.history.len == 0
      check ctx.shouldPersist
      check ctx.replyText.contains("reiniciada")

    test "debug control context flips the flag":
      let res = startDebugControlContext(false)
      check res.isOk
      let ctx = res.get()
      check ctx.debugMode
      check ctx.replyText.contains("ON")

    test "onboarding control context parses personality payload":
      let res = startOnboardingControlContext(
        newTaskMsg("1", tkPersonalityChoice, "u1", "personality:mode:guided"),
        OnboardingRuntime(phase: opModeChoice),
        IdentityRuntime(),
      )
      check res.isOk
      let ctx = res.get()
      check ctx.handled
      check ctx.dim == "mode"
      check ctx.value == "guided"

    test "onboarding control context parses chosen name":
      let res = startOnboardingControlContext(
        newTaskMsg("1", tkNameChoice, "u1", "name:Donkey"),
        OnboardingRuntime(phase: opNameChoice),
        IdentityRuntime(),
      )
      check res.isOk
      let ctx = res.get()
      check ctx.handled
      check ctx.name == "Donkey"

  suite "agent name onboarding":

    test "agent name can be settled through short dialogue":
      let tmpDir = getTempDir() / "donkey_test_orch_name_dialogue"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[(OutboundMessage, OutboundMessage, OutboundMessage)] {.async.} =
        let mem = MdFileAdapter(paddocksDir: dir)
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubNameChoiceReady,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[], dir / "u-name-dialogue", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-1", tkUserMsg, "u-name-dialogue", "oi", ckTelegram, "101"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-2", tkPersonalityChoice, "u-name-dialogue", "personality:mode:guided", ckTelegram, "555"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-3", tkPersonalityChoice, "u-name-dialogue", "personality:traits:birth:1", ckTelegram, "555"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-6", tkPersonalityChoice, "u-name-dialogue", "personality:traits:keep", ckTelegram, "555"))
        let askName = await outbox.get()
        await inbox.put(newTaskMsg("req-7", tkUserMsg, "u-name-dialogue", "Não sei se você precisa de um nome.", ckTelegram, "101"))
        let discussReply = await outbox.get()
        let userPrompt = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        (askName, discussReply, userPrompt)

      let (askName, discussReply, userPrompt) = waitFor doTest(tmpDir)
      check askName.text.contains("Qual será meu nome?")
      check askName.replacementSlot == "bootstrap"
      check discussReply.text.contains("Nex")
      check discussReply.replacementSlot == ""
      check userPrompt.text.contains("me conta um pouco sobre você")
      check userPrompt.replacementSlot == ""

    test "user profile onboarding starts with an open conversational prompt":
      let tmpDir = getTempDir() / "donkey_test_orch_user_profile_messages"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[(OutboundMessage, OutboundMessage)] {.async.} =
        let mem = MdFileAdapter(paddocksDir: dir)
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubComplete,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[], dir / "u-profile-msgs", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-1", tkUserMsg, "u-profile-msgs", "oi", ckTelegram, "101"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-2", tkPersonalityChoice, "u-profile-msgs", "personality:mode:guided", ckTelegram, "555"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-3", tkPersonalityChoice, "u-profile-msgs", "personality:traits:birth:1", ckTelegram, "555"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-6", tkPersonalityChoice, "u-profile-msgs", "personality:traits:keep", ckTelegram, "555"))
        let askAgentName = await outbox.get()
        await inbox.put(newTaskMsg("req-7", tkUserMsg, "u-profile-msgs", "Node", ckTelegram, "101"))
        let askProfile = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        (askAgentName, askProfile)

      let (askAgentName, askProfile) = waitFor doTest(tmpDir)
      check askAgentName.text.contains("Qual será meu nome?")
      check askAgentName.replacementSlot == "bootstrap"
      check askProfile.text.contains("me conta um pouco sobre você")
      check askProfile.text.contains("como gostaria de ser chamado")
      check askProfile.replacementSlot == ""

    test "micro-onboarding can conclude user profile conversationally":
      let tmpDir = getTempDir() / "donkey_test_orch_micro_profile"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[(OutboundMessage, OutboundMessage)] {.async.} =
        let mem = MdFileAdapter(paddocksDir: dir)
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubUserProfileReady,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[], dir / "u-micro-profile", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-1", tkUserMsg, "u-micro-profile", "oi", ckTelegram, "101"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-2", tkPersonalityChoice, "u-micro-profile", "personality:mode:guided", ckTelegram, "555"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-3", tkPersonalityChoice, "u-micro-profile", "personality:traits:birth:1", ckTelegram, "555"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-6", tkPersonalityChoice, "u-micro-profile", "personality:traits:keep", ckTelegram, "555"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-7", tkUserMsg, "u-micro-profile", "Node", ckTelegram, "101"))
        let askProfile = await outbox.get()
        await inbox.put(newTaskMsg("req-8", tkUserMsg, "u-micro-profile", "Sou Manel, pode me chamar de Void. Gosto de franqueza. UTC-3. Português brasileiro.", ckTelegram, "101"))
        let visible = await outbox.get()
        let finalReply = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        (visible, finalReply)

      let (visible, finalReply) = waitFor doTest(tmpDir)
      check visible.text.contains("Entendi bem quem você é.")
      check finalReply.text.contains("vou te chamar de Void")

    test "conversational onboarding resumes across restarts before USER.md exists":
      let tmpDir = getTempDir() / "donkey_test_orch_resume_conversational_bootstrap"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc bootIdentityPhase(dir: string) {.async.} =
        let mem = MdFileAdapter(paddocksDir: dir)
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubFreeConvoReady,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[], dir / "u-resume-convo", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-1", tkUserMsg, "u-resume-convo", "oi", ckTelegram, "101"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-2", tkPersonalityChoice, "u-resume-convo", "personality:mode:free", ckTelegram, "555"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-3", tkUserMsg, "u-resume-convo", "Seja curioso e direto.", ckTelegram, "101"))
        discard await outbox.get()
        discard await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut

      proc bootNamePhase(dir: string): Future[OutboundMessage] {.async.} =
        let mem = MdFileAdapter(paddocksDir: dir)
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubComplete,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[], dir / "u-resume-convo", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-4", tkUserMsg, "u-resume-convo", "Nex", ckTelegram, "101"))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        reply

      proc bootProfilePhase(dir: string): Future[OutboundMessage] {.async.} =
        let mem = MdFileAdapter(paddocksDir: dir)
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubUserProfileReady,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[], dir / "u-resume-convo", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-5", tkUserMsg, "u-resume-convo",
          "Sou Manel, pode me chamar de Void. Gosto de franqueza. UTC-3. Português brasileiro.",
          ckTelegram, "101"))
        discard await outbox.get()
        let finalReply = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        finalReply

      waitFor bootIdentityPhase(tmpDir)
      let prefsAfterIdentity = readFile(tmpDir / "u-resume-convo" / "PREFERENCES.md")
      check prefsAfterIdentity.contains("agent_traits = ")
      check prefsAfterIdentity.contains("onboarding_phase = \"opNameChoice\"")
      check not fileExists(tmpDir / "u-resume-convo" / "USER.md")

      let nameReply = waitFor bootNamePhase(tmpDir)
      check nameReply.text.contains("me conta um pouco sobre você")
      check not nameReply.text.contains("Qual será meu nome?")
      let prefsAfterName = readFile(tmpDir / "u-resume-convo" / "PREFERENCES.md")
      check prefsAfterName.contains("agent_name = \"Nex\"")
      check prefsAfterName.contains("onboarding_phase = \"opUserName\"")

      let finalReply = waitFor bootProfilePhase(tmpDir)
      check finalReply.text.contains("vou te chamar de Void")
      check fileExists(tmpDir / "u-resume-convo" / "USER.md")
      let finalPrefs = readFile(tmpDir / "u-resume-convo" / "PREFERENCES.md")
      check not finalPrefs.contains("onboarding_phase")

    test "completed bootstrap does not reopen on the same channel target":
      let tmpDir = getTempDir() / "donkey_test_orch_bootstrap_target_latch"
      removeDir(tmpDir)
      defer: removeDir(tmpDir)

      proc doTest(dir: string): Future[OutboundMessage] {.async.} =
        let mem = MdFileAdapter(paddocksDir: dir)
        let inbox = newAsyncQueue[AgentMessage]()
        let outbox = newAsyncQueue[OutboundMessage]()
        var session = makeSessionEntry()
        session.inbox = inbox
        let state = newSessionState()
        let orchFut = runOrchestrator(inbox, addr session, outbox, mem.toRuntimePort(), stubComplete,
                                   newStdHttpAdapter().toRuntimePort(), StreamFactory(), @[], @[], dir / "u-bootstrap-latch", state, env = fastDebounce())
        await inbox.put(newTaskMsg("req-1", tkUserMsg, "u-bootstrap-latch", "oi", ckTelegram, "101"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-2", tkPersonalityChoice, "u-bootstrap-latch", "personality:mode:guided", ckTelegram, "555"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-3", tkPersonalityChoice, "u-bootstrap-latch", "personality:traits:birth:1", ckTelegram, "555"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-6", tkPersonalityChoice, "u-bootstrap-latch", "personality:traits:keep", ckTelegram, "555"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-7", tkUserMsg, "u-bootstrap-latch", "Node", ckTelegram, "101"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-8", tkUserMsg, "u-bootstrap-latch", "Void", ckTelegram, "101"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-9", tkUserMsg, "u-bootstrap-latch", "UTC-3", ckTelegram, "101"))
        discard await outbox.get()
        await inbox.put(newTaskMsg("req-10", tkUserMsg, "u-bootstrap-latch", "Português", ckTelegram, "101"))
        discard await outbox.get()

        removeFile(dir / "u-bootstrap-latch" / "USER.md")

        await inbox.put(newTaskMsg("req-11", tkUserMsg, "u-bootstrap-latch", "olá de novo", ckTelegram, "101"))
        let reply = await outbox.get()
        await inbox.put(newCancelMsg())
        await orchFut
        reply

      let reply = waitFor doTest(tmpDir)
      check reply.text == "pong"
      check not reply.text.contains("Como quer definir minha personalidade")
      check not reply.text.contains("Qual será meu nome?")

  suite "tool progress preference":

    test "suppress tool progress env values":
      for value in ["1", "true", "YES", "on"]:
        check suppressToolProgressFromEnv(
          environmentOf({"DONKEY_SUPPRESS_TOOL_PROGRESS": value}))
      for value in ["0", "false", "off", ""]:
        check not suppressToolProgressFromEnv(
          environmentOf({"DONKEY_SUPPRESS_TOOL_PROGRESS": value}))
      check not suppressToolProgressFromEnv(Environment())


  suite "adaptive debounce collector":

    proc fastCfg(): DebounceConfig =
      DebounceConfig(minWindowMs: 60, maxWindowMs: 400,
                     perPartExtMs: 40, shortMsgThreshold: 40, shortExtMs: 40)

    test "a short burst extends the window and merges into one turn":
      ## With fastCfg: one short part waits 100 ms; two parts wait 140 ms.
      ## The third fragment arrives 90 ms after the second, inside that window.
      check windowMs(2, 3, fastCfg()) == 140

      proc doTest(): Future[string] {.async.} =
        let inbox = newAsyncQueue[AgentMessage]()
        await inbox.put(newTaskMsg("a", tkUserMsg, "u", "um", ckTelegram, "1"))
        let collectFut = collectWithDebounce(inbox, fastCfg())
        await sleepAsync(chronos.milliseconds(40))
        await inbox.put(newTaskMsg("b", tkUserMsg, "u", "dois", ckTelegram, "1"))
        await sleepAsync(chronos.milliseconds(90))
        await inbox.put(newTaskMsg("c", tkUserMsg, "u", "tres", ckTelegram, "1"))
        let merged = await collectFut
        decodeUserPayload(merged.payload).text

      let text = waitFor doTest()
      check "um" in text
      check "dois" in text
      check "tres" in text

    test "a control task in a burst is preserved as a separate turn":
      proc doTest(): Future[(string, AgentMessageKind, TaskKind)] {.async.} =
        let inbox = newAsyncQueue[AgentMessage]()
        await inbox.put(newTaskMsg("a", tkUserMsg, "u", "antes", ckTelegram, "1"))
        let collectFut = collectWithDebounce(inbox, fastCfg())
        await sleepAsync(chronos.milliseconds(40))
        await inbox.put(newTaskMsg("ctrl", tkCompact, "u", "", ckTelegram, "1"))
        let merged = await collectFut
        let control = await collectWithDebounce(inbox, fastCfg())
        (decodeUserPayload(merged.payload).text, control.kind, control.taskKind)

      let (text, kind, taskKind) = waitFor doTest()
      check text == "antes"
      check kind == amkTask
      check taskKind == tkCompact

    test "a fragment from another turn is preserved as its own turn":
      proc doTest(): Future[(string, uint64, uint64)] {.async.} =
        let inbox = newAsyncQueue[AgentMessage]()
        var first = newTaskMsg("a", tkUserMsg, "u", "um", ckTelegram, "1")
        first.bridgeToken = 7
        var other = newTaskMsg("b", tkUserMsg, "u", "dois", ckTelegram, "1")
        other.bridgeToken = 8
        ## Both are queued before the collection starts, so the test does not
        ## depend on the debounce clock: a collector that ignored the token would
        ## merge them and return "um" + "dois".
        await inbox.put(first)
        await inbox.put(other)
        let merged = await collectWithDebounce(inbox, fastCfg())
        let second = await collectWithDebounce(inbox, fastCfg())
        (decodeUserPayload(merged.payload).text, merged.bridgeToken,
         second.bridgeToken)
      let (text, firstToken, secondToken) = waitFor doTest()
      check text == "um"
      check firstToken == 7
      check secondToken == 8

    test "a fragment after the window becomes a separate turn":
      proc doTest(): Future[(string, string)] {.async.} =
        let inbox = newAsyncQueue[AgentMessage]()
        await inbox.put(newTaskMsg("a", tkUserMsg, "u", "primeiro", ckTelegram, "1"))
        let collectFut = collectWithDebounce(inbox, fastCfg())
        await sleepAsync(chronos.milliseconds(120))
        await inbox.put(newTaskMsg("b", tkUserMsg, "u", "segundo", ckTelegram, "1"))
        let first = await collectFut
        let second = await collectWithDebounce(inbox, fastCfg())
        (decodeUserPayload(first.payload).text, decodeUserPayload(second.payload).text)

      let (first, second) = waitFor doTest()
      check first == "primeiro"
      check second == "segundo"

    test "a queued cancel behind a control task wins over the burst":
      proc doTest(): Future[(AgentMessageKind, TaskKind)] {.async.} =
        let inbox = newAsyncQueue[AgentMessage]()
        await inbox.put(newTaskMsg("a", tkUserMsg, "u", "nao devia rodar", ckTelegram, "1"))
        await inbox.put(newTaskMsg("ctrl", tkCompact, "u", "", ckTelegram, "1"))
        await inbox.put(newCancelMsg())
        let collected = await collectWithDebounce(inbox, fastCfg())
        let control = await collectWithDebounce(inbox, fastCfg())
        (collected.kind, control.taskKind)

      let (kind, taskKind) = waitFor doTest()
      check kind == amkCancel
      check taskKind == tkCompact

    test "cancel wins over buffered fragments":
      proc doTest(): Future[AgentMessageKind] {.async.} =
        let inbox = newAsyncQueue[AgentMessage]()
        await inbox.put(newTaskMsg("a", tkUserMsg, "u", "ola", ckTelegram, "1"))
        await inbox.put(newCancelMsg())
        let msg = await collectWithDebounce(inbox, fastCfg())
        msg.kind

      check (waitFor doTest()) == amkCancel

  suite "typing loop":

    test "TG-010: the typing action is re-armed while the turn is active":
      proc doTest(): Future[int] {.async.} =
        var calls = 0
        let fn: TypingFn = proc(userId: UserId; channel: ChannelKind) {.gcsafe.} =
          {.cast(gcsafe).}: inc calls
        let flag = startTypingLoop(fn, UserId("u"), ckTelegram, intervalMs = 10)
        await sleepAsync(chronos.milliseconds(45))
        stopTypingLoop(flag)
        let after = calls
        await sleepAsync(chronos.milliseconds(30))
        doAssert calls == after   ## stopped
        after

      check (waitFor doTest()) >= 2

  suite "album payloads":

    test "TG-028: a merged album keeps every attachment":
      let merged = mergeUserPayloads([
        """{"text":"","mediaUrl":"a.jpg"}""",
        """{"text":"","mediaUrl":"b.jpg"}""",
        """{"text":"","mediaUrl":"c.jpg"}""",
      ])
      let payload = decodeUserPayload(merged)
      check payload.mediaUrls == @["a.jpg", "b.jpg", "c.jpg"]

    test "TG-028: merged albums keep mediaPaths aligned with mediaUrls":
      let merged = mergeUserPayloads([
        """{"text":"","mediaUrl":"data:image/png;base64,QQ==","mediaPaths":["attachments/a.png"]}""",
        """{"text":"","mediaUrl":"b.jpg","mediaPaths":["attachments/b.png"]}""",
      ])
      let payload = decodeUserPayload(merged)
      check payload.mediaUrls == @["data:image/png;base64,QQ==", "b.jpg"]
      check payload.mediaPaths == @["attachments/a.png", "attachments/b.png"]

    test "TG-028: a legacy payload without mediaPaths disables path claims":
      let merged = mergeUserPayloads([
        """{"text":"veja","mediaUrl":"data:image/png;base64,QQ=="}""",
        """{"text":"","mediaUrl":"b.jpg","mediaPaths":["attachments/b.png"]}""",
      ])
      let payload = decodeUserPayload(merged)
      check payload.mediaUrls.len == 2
      check payload.mediaPaths.len == 0

    test "TG-028: the turn keeps one history entry per image":
      let history = addUserTurnWithImages(newHistory(), "veja", @["a.jpg", "b.jpg"])
      check history.len == 2
      check history[0].imageUrl == "a.jpg"
      check history[0].text == "veja"
      check history[1].imageUrl == "b.jpg"

    test "TG-028: a single image keeps the plain turn":
      let history = addUserTurnWithImages(newHistory(), "veja", @["a.jpg"])
      check history.len == 1
      check history[0].imageUrl == "a.jpg"

    test "TG-028: the attachment cap keeps the current turn":
      var urls: seq[string] = @[]
      for i in 0 ..< 25:
        urls.add("img" & $i & ".jpg")
      let history = addUserTurnWithImages(newHistory(), "veja", urls)
      check history.len == 10
      check history[0].text == "veja"
      check history[0].imageUrl == "img0.jpg"


when isMainModule:
  runTests()
