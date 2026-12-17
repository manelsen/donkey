import donkey/domain/a2a/a2a_client_pure
import std/[json, os, sequtils, strutils, unittest]
import chronos
import donkey/adapters/memory/md_file
import donkey/ports/memory
import donkey/adapters/provider/runtime_builder
import donkey/core/pipeops
import donkey/app/session_bootstrap
import donkey/app/session_history
from donkey/app/prompt_building import decodeUserPayload, mergeUserPayloads
import donkey/adapters/filesystem/fs_adapter
import donkey/ports/fs
import donkey/app/credential_runtime
import donkey/core/providers/smart_routing
import donkey/domain/more_tools
import donkey/domain/media/inbound_pure
import donkey/domain/message
import donkey/domain/personality
when defined(withPostgres):
  import db_connector/db_postgres
  import donkey/adapters/memory/magma_graph
  import donkey/adapters/memory/magma_memory_adapter

proc e34RuntimeBuilder(spec: ProviderSpec): ProviderBundle {.gcsafe, nimcall.} =
  ## Reports the spec the async path built through the completion error.
  ProviderBundle(completeFn: proc(req: CompletionRequest):
      Result[CompletionResponse, string] {.gcsafe, raises: [].} =
    err(spec.providerName & "/" & spec.modelName))

proc runTests*() =
  suite "session_bootstrap":

    test "parseProviderPrefs returns defaults when empty":
      let prefs = parseProviderPrefs("")
      check prefs.providerName == "zai-coding"
      check prefs.modelName == ""

    test "parseProviderPrefs reads provider and model from toml":
      let prefs = parseProviderPrefs("""
provider = "gemini"
model = "gemini-2.5-pro"
""")
      check prefs.providerName == "gemini"
      check prefs.modelName == "gemini-2.5-pro"

    test "availableProviderNames reports only configured providers":
      let names = availableProviderNames(ProviderAvailability(
        openrouter: true,
        gemini: true,
        zaiCoding: true,
        ollama: true,
      ))
      check names == @["openrouter", "gemini", "zai-coding", "ollama"]

    test "availableProviderNames is empty without credentials":
      check availableProviderNames(ProviderAvailability()).len == 0

    test "buildProviderSpec applies openrouter defaults":
      let spec = buildProviderSpec(ProviderPrefs(providerName: "openrouter", modelName: ""))
      check spec.providerName == "openrouter"
      check spec.modelName == "openai/gpt-6.1-sol"

    test "buildProviderSpec supports openai defaults":
      let spec = buildProviderSpec(ProviderPrefs(providerName: "openai", modelName: ""))
      check spec.providerName == "openai"
      check spec.modelName == "gpt-6.2-sol"

    test "buildProviderSpec supports deepseek defaults":
      let spec = buildProviderSpec(ProviderPrefs(providerName: "deepseek", modelName: ""))
      check spec.providerName == "deepseek"
      check spec.modelName == "deepseek-flash"

    test "buildProviderSpec supports ollama defaults":
      let spec = buildProviderSpec(ProviderPrefs(providerName: "ollama", modelName: ""))
      check spec.providerName == "ollama"
      check spec.modelName == "llama3.3"

    test "buildProviderSpec supports groq defaults":
      let spec = buildProviderSpec(ProviderPrefs(providerName: "groq", modelName: ""))
      check spec.providerName == "groq"
      check spec.modelName == "openai/gpt-oss-120b"

    test "buildProviderSpec supports opencode-go defaults":
      let spec = buildProviderSpec(ProviderPrefs(providerName: "opencode-go", modelName: ""))
      check spec.providerName == "opencode-go"
      check spec.modelName == OpenCodeGoDefaultModel

    test "buildProviderSpec supports zen defaults":
      let spec = buildProviderSpec(ProviderPrefs(providerName: "zen", modelName: ""))
      check spec.providerName == "zen"
      check spec.modelName == ZenDefaultModel

    test "buildProviderSpec supports zai-anthropic defaults":
      let spec = buildProviderSpec(ProviderPrefs(providerName: "zai-anthropic", modelName: ""))
      check spec.providerName == "zai-anthropic"
      check spec.modelName == "glm-4.7"

    test "buildProviderSpec falls back to zai-coding defaults":
      let spec = buildProviderSpec(ProviderPrefs(providerName: "weird", modelName: ""))
      check spec.providerName == "zai-coding"
      check spec.modelName == "glm-4.7"

    test "providerLabelFromPrefs returns provider/model label":
      let label = providerLabelFromPrefs("""
provider = "anthropic"
model = "claude-opus"
""")
      check label == "anthropic/claude-opus"

    test "providerLabelFromPrefs returns auto when prefs do not pin provider":
      check providerLabelFromPrefs("thinking = \"medium\"") == "auto"

    test "providerLabelFromPrefs uses installation defaults when prefs are empty":
      let label = providerLabelFromPrefs(
        "", ProviderDefaults(providerName: "minimax", modelName: "MiniMax-M3"))
      check label == "minimax/MiniMax-M3"

    test "applyProviderDefaults leaves explicit user prefs untouched":
      let effective = applyProviderDefaults("""
provider = "gemini"
thinking = "medium"
""", ProviderDefaults(providerName: "zai-coding", modelName: "glm-4.7"))
      check effective.contains("provider = \"gemini\"")
      check not effective.contains("provider = \"zai-coding\"")

    test "encodeSessionPayload keeps plain text when no media":
      let msg = InboundMessage(userId: UserId("u1"), text: "hello")
      check encodeSessionPayload(msg) == "hello"

    test "the bot a message came through travels in the payload":
      let msg = InboundMessage(userId: UserId("u1"), text: "oi", bot: "suporte")
      let payload = encodeSessionPayload(msg)
      check decodeUserPayload(payload).bot == "suporte"
      check decodeUserPayload(payload).text == "oi"
      check decodeUserPayload(encodeSessionPayload(InboundMessage(text: "oi"))).bot == ""

    test "a saved document travels in the payload for the essential step (E18.3)":
      let msg = InboundMessage(userId: UserId("u1"), text: "[Documento recebido]",
                               mediaKind: imkDocument,
                               mediaFileName: "attachments/boleto.pdf",
                               mediaMimeType: "application/pdf")
      let decoded = decodeUserPayload(encodeSessionPayload(msg))
      check decoded.docPath == "attachments/boleto.pdf"
      check decoded.docMime == "application/pdf"
      let plain = decodeUserPayload(encodeSessionPayload(
        InboundMessage(userId: UserId("u1"), text: "oi")))
      check plain.docPath.len == 0

    test "a saved video travels in the payload for the reader frames (E18.4)":
      let msg = InboundMessage(userId: UserId("u1"), text: "[Vídeo recebido]",
                               mediaKind: imkVideo,
                               mediaFileName: "attachments/clip.mp4",
                               mediaMimeType: "video/mp4")
      let decoded = decodeUserPayload(encodeSessionPayload(msg))
      check decoded.videoPath == "attachments/clip.mp4"
      check decoded.videoMime == "video/mp4"

    test "merged messages answer through the last bot written to":
      let a = encodeSessionPayload(InboundMessage(text: "um", bot: "suporte"))
      let b = encodeSessionPayload(InboundMessage(text: "dois", bot: "vendas"))
      let merged = decodeUserPayload(mergeUserPayloads([a, b]))
      check merged.text == "um\n\ndois"
      check merged.bot == "vendas"
      check decodeUserPayload(mergeUserPayloads([a, "plain"])).bot == "suporte"

    test "encodeSessionPayload encodes media payload as json":
      let msg = InboundMessage(userId: UserId("u1"), text: "hello", mediaUrl: "https://x/y.png")
      let payload = parseJson(encodeSessionPayload(msg))
      check payload["text"].getStr() == "hello"
      check payload["mediaUrl"].getStr() == "https://x/y.png"

    test "encodeSessionPayload includes recent context when present":
      let msg = InboundMessage(userId: UserId("u1"), text: "hello")
      let payload = parseJson(encodeSessionPayload(msg, "User: oi"))
      check payload["text"].getStr() == "hello"
      check payload["recentContext"].getStr() == "User: oi"

    test "sessionReplyTo only returns telegram channel id":
      let tgMsg = InboundMessage(userId: UserId("u1"), channel: ckTelegram, channelId: "123")
      let dcMsg = InboundMessage(userId: UserId("u1"), channel: ckDiscord, channelId: "abc")
      check sessionReplyTo(tgMsg) == "123"
      check sessionReplyTo(dcMsg) == "channel:abc"

    test "buildSessionTaskMsg preserves encoded payload":
      let msg = InboundMessage(userId: UserId("u1"), channel: ckTelegram, channelId: "42",
                               text: "hi", mediaUrl: "https://x/z.png")
      let task = buildSessionTaskMsg(msg, "m1")
      let payload = parseJson(task.payload)
      check task.id == "m1"
      check payload["text"].getStr() == "hi"
      check payload["mediaUrl"].getStr() == "https://x/z.png"
      check task.replyTo == "42"

    test "loadRecentContext reads latest user and assistant messages":
      let tmpDir = getTempDir() / "donkey_recent_context"
      let memory = MdFileAdapter(paddocksDir: tmpDir)
      let userId = UserId("u-recent")
      defer:
        if dirExists(tmpDir):
          removeDir(tmpDir)
      var history = newHistory()
      history.addUser("primeira")
      history.addAssistant("resposta 1")
      history.addToolResult("t1", "bash", "pwd")
      history.addUser("segunda")
      history.addAssistant("resposta 2")
      memory.saveSession(userId, "100", history)
      var history2 = newHistory()
      history2.addUser("terceira")
      history2.addAssistant("resposta 3")
      memory.saveSession(userId, "200", history2)
      let recent = loadRecentContext(memory.toRuntimePort(), newFsAdapter(), userId)
      check "User: resposta" notin recent
      check recent.contains("User: resposta 3") == false
      check recent.contains("User: terceira")
      check recent.contains("Assistant: resposta 3")
      check recent.contains("User: segunda")
      check recent.contains("Assistant: resposta 2")

    test "loadRecentContext keeps a media tool marker":
      let tmpDir = getTempDir() / "donkey_recent_media"
      let memory = MdFileAdapter(paddocksDir: tmpDir)
      let userId = UserId("u-recent-media")
      defer:
        if dirExists(tmpDir):
          removeDir(tmpDir)
      var history = newHistory()
      history.addUser("manda o radar")
      history.addAssistantWithToolCalls("", @[ToolCallRequest(
        id: "t1", name: "send_file", inputJson: "{}")])
      history.addToolResult("t1", "send_file", "File sent: attachments/radar.pdf")
      memory.saveSession(userId, "100", history)
      let recent = loadRecentContext(memory.toRuntimePort(), newFsAdapter(), userId)
      check recent.contains("Assistant: [sent a file: attachments/radar.pdf]")

    test "loadRecentContext lê a cauda do transcript, não o arquivo inteiro":
      type Counter = ref object
        wholeReads: int
      let tmpDir = getTempDir() / "donkey_recent_tail"
      let memory = MdFileAdapter(paddocksDir: tmpDir)
      let userId = UserId("u-tail")
      defer:
        if dirExists(tmpDir):
          removeDir(tmpDir)
      var history = newHistory()
      for i in 0 ..< 400:
        history.addUser("pergunta " & $i & " " & repeat('x', 200))
        history.addAssistant("resposta " & $i & " " & repeat('y', 200))
      memory.saveSession(userId, "300", history)
      let real = newFsAdapter()
      let counter = Counter()
      let fs = FsRuntimePort(
        listDir: real.listDir,
        fileSize: real.fileSize,
        readTail: real.readTail,
        readFile: proc(path: string): Result[string, string] {.gcsafe, raises: [].} =
          inc counter.wholeReads
          real.readFile(path))
      let recent = loadRecentContext(memory.toRuntimePort(), fs, userId)
      check counter.wholeReads == 0
      check recent.contains("User: pergunta 399")
      check recent.contains("Assistant: resposta 399")

    test "loadRecentContext cresce o orçamento da cauda quando a linha é gigante":
      ## A última mensagem sozinha passa de 64 KB: a cauda dobra de tamanho
      ## até caber, sem nunca ler o arquivo inteiro.
      type Counter = ref object
        wholeReads: int
      let tmpDir = getTempDir() / "donkey_recent_grow"
      let memory = MdFileAdapter(paddocksDir: tmpDir)
      let userId = UserId("u-grow")
      defer:
        if dirExists(tmpDir):
          removeDir(tmpDir)
      var history = newHistory()
      history.addUser("primeira")
      history.addAssistant("resposta 1")
      history.addToolResult("t1", "bash", "pwd")
      history.addUser("segunda")
      history.addAssistant("resposta 2")
      history.addUser("uma linha gigante " & repeat('z', 200_000))
      history.addAssistant("resposta 3")
      memory.saveSession(userId, "400", history)
      let real = newFsAdapter()
      let counter = Counter()
      let fs = FsRuntimePort(
        listDir: real.listDir,
        fileSize: real.fileSize,
        readTail: real.readTail,
        readFile: proc(path: string): Result[string, string] {.gcsafe, raises: [].} =
          inc counter.wholeReads
          real.readFile(path))
      let recent = loadRecentContext(memory.toRuntimePort(), fs, userId)
      check counter.wholeReads == 0
      check recent.contains("Assistant: resposta 3")
      check recent.contains("User: segunda")

    test "loadRecentContext sem readTail no port lê o arquivo inteiro":
      type Counter = ref object
        wholeReads: int
      let tmpDir = getTempDir() / "donkey_recent_fallback"
      let memory = MdFileAdapter(paddocksDir: tmpDir)
      let userId = UserId("u-fallback")
      defer:
        if dirExists(tmpDir):
          removeDir(tmpDir)
      var history = newHistory()
      history.addUser("primeira")
      history.addAssistant("resposta 1")
      memory.saveSession(userId, "400", history)
      let real = newFsAdapter()
      let counter = Counter()
      let fs = FsRuntimePort(
        listDir: real.listDir,
        fileSize: real.fileSize,
        readFile: proc(path: string): Result[string, string] {.gcsafe, raises: [].} =
          inc counter.wholeReads
          real.readFile(path))
      let recent = loadRecentContext(memory.toRuntimePort(), fs, userId)
      check counter.wholeReads == 1
      check recent.contains("Assistant: resposta 1")

    test "loadSessionHistory restores the latest messages in order":
      let tmpDir = getTempDir() / "donkey_restored_history"
      let memory = MdFileAdapter(paddocksDir: tmpDir)
      let userId = UserId("u-restore")
      defer:
        if dirExists(tmpDir):
          removeDir(tmpDir)
      var history = newHistory()
      var lastSeq = 0'i64
      for i in 0 ..< 10:
        history.addUser("pergunta " & $i)
        history.addAssistant("resposta " & $i)
      numberMessages(history, lastSeq)
      memory.saveSession(userId, "100", history)
      let restored = loadSessionHistory(memory.toRuntimePort(), newFsAdapter(),
                                        userId, limit = 4)
      check restored.history.len == 4
      check restored.history[0].text == "pergunta 8"
      check restored.history[1].text == "resposta 8"
      check restored.history[2].text == "pergunta 9"
      check restored.history[3].text == "resposta 9"
      check restored.history[3].seq > restored.history[0].seq
      check restored.lastSeq >= restored.history[3].seq
      ## The session the history came from: the rebuilt runtime continues it.
      check restored.sessionId == "100"

    test "loadSessionHistory orders session ids numerically":
      let tmpDir = getTempDir() / "donkey_restored_numeric"
      let memory = MdFileAdapter(paddocksDir: tmpDir)
      let userId = UserId("u-restore-numeric")
      defer:
        if dirExists(tmpDir):
          removeDir(tmpDir)
      var older = newHistory()
      older.addUser("antigo")
      older.addAssistant("velho")
      memory.saveSession(userId, "9", older)
      var newer = newHistory()
      newer.addUser("novo")
      newer.addAssistant("recente")
      memory.saveSession(userId, "10", newer)
      let restored = loadSessionHistory(memory.toRuntimePort(), newFsAdapter(),
                                        userId)
      check restored.history.len == 2
      check restored.history[^1].text == "recente"

    test "loadSessionHistory reads the transcript tail, not the whole file":
      type Counter = ref object
        wholeReads: int
      let tmpDir = getTempDir() / "donkey_restored_tail"
      let memory = MdFileAdapter(paddocksDir: tmpDir)
      let userId = UserId("u-restore-tail")
      defer:
        if dirExists(tmpDir):
          removeDir(tmpDir)
      var history = newHistory()
      for i in 0 ..< 400:
        history.addUser("pergunta " & $i & " " & repeat('x', 200))
        history.addAssistant("resposta " & $i & " " & repeat('y', 200))
      memory.saveSession(userId, "300", history)
      let real = newFsAdapter()
      let counter = Counter()
      let fs = FsRuntimePort(
        listDir: real.listDir,
        fileSize: real.fileSize,
        readTail: real.readTail,
        readFile: proc(path: string): Result[string, string] {.gcsafe, raises: [].} =
          inc counter.wholeReads
          real.readFile(path))
      let restored = loadSessionHistory(memory.toRuntimePort(), fs, userId, limit = 8)
      check counter.wholeReads == 0
      check restored.history.len == 8
      check restored.history[^1].text.startsWith("resposta 399")

    test "loadSessionHistory keeps a remote imageUrl":
      let tmpDir = getTempDir() / "donkey_restored_image"
      let memory = MdFileAdapter(paddocksDir: tmpDir)
      let userId = UserId("u-restore-image")
      defer:
        if dirExists(tmpDir):
          removeDir(tmpDir)
      var history = newHistory()
      history.addUserWithImage("olha isso", "https://example.com/foto.png")
      history.addAssistant("bonita")
      memory.saveSession(userId, "500", history)
      let restored = loadSessionHistory(memory.toRuntimePort(), newFsAdapter(), userId)
      check restored.history.len == 2
      check restored.history[0].imageUrl == "https://example.com/foto.png"

    test "loadSessionHistory is empty when the person has no transcript":
      let tmpDir = getTempDir() / "donkey_restored_none"
      let memory = MdFileAdapter(paddocksDir: tmpDir)
      defer:
        if dirExists(tmpDir):
          removeDir(tmpDir)
      let restored = loadSessionHistory(memory.toRuntimePort(), newFsAdapter(),
                                        UserId("u-no-transcript"))
      check restored.history.len == 0
      check restored.lastSeq == 0

    test "loadSessionContext reads prefs and paddock":
      let tmpDir = getTempDir() / "donkey_session_bootstrap_ctx"
      let memory = MdFileAdapter(paddocksDir: tmpDir)
      let userId = UserId("u-session-bootstrap")
      defer:
        if dirExists(tmpDir):
          removeDir(tmpDir)
      memory.savePreferences(userId, """
provider = "gemini"
model = "gemini-2.5-flash"
""")
      let ctx = loadSessionContext(memory.toRuntimePort(), userId)
      check ctx.preferencesMd.contains("provider = \"gemini\"")
      check ctx.paddockDir == memory.paddockDir(userId)
      check ctx.providerLabel == "gemini/gemini-2.5-flash"

    test "loadSessionContext applies provider defaults when prefs are empty":
      let tmpDir = getTempDir() / "donkey_session_bootstrap_ctx_defaults"
      let memory = MdFileAdapter(paddocksDir: tmpDir)
      let userId = UserId("u-session-bootstrap-defaults")
      defer:
        if dirExists(tmpDir):
          removeDir(tmpDir)
      let ctx = loadSessionContext(
        memory.toRuntimePort(), userId,
        ProviderDefaults(providerName: "zai-coding", modelName: "glm-4.7"))
      check ctx.providerLabel == "zai-coding/glm-4.7"

    test "withNativeTools appends native tool descriptions":
      let base = startSessionToolBundle(@[], @[])
      let bundled = withNativeTools(base)
      check bundled.tools.len >= nativeSessionTools().len
      check bundled.tools.anyIt(it.name == BashToolName)
      for legacyName in [
        FindToolName,
        GrepToolName,
        SedToolName,
        WcToolName,
        HeadToolName,
        TailToolName,
        SortToolName,
        CpToolName,
        MvToolName,
        RmToolName,
        MkdirToolName,
      ]:
        check not bundled.tools.anyIt(it.name == legacyName)
      for name in [
        FsListToolName,
        FsReadToolName,
        FsWriteToolName,
        TextSearchToolName,
        TextReadToolName,
        TextReplaceToolName,
        JsonQueryToolName,
        TableQueryToolName,
        HttpFetchToolName,
        ArchiveExtractToolName,
        ArchiveCreateToolName,
        ExecuteCodeToolName,
        SessionSearchToolName,
        SpawnSubagentToolName,
        AwaitSubagentToolName,
        ListSubagentsToolName,
        CancelSubagentToolName,
      ]:
        check bundled.tools.anyIt(it.name == name)

    test "nativeSessionTools only exposes web_search when Tavily is configured":
      defer: setCredentialForTest("TAVILY_API_KEY", "")
      setCredentialForTest("TAVILY_API_KEY", "")
      check not nativeSessionTools().anyIt(it.name == WebSearchToolName)

      setCredentialForTest("TAVILY_API_KEY", "test-tavily-key")
      check nativeSessionTools().anyIt(it.name == WebSearchToolName)

    test "no tool grants a permission; revoke_permission is the only one (E21.3 sweep)":
      let names = nativeSessionTools().mapIt(it.name.toLowerAscii)
      let permissionTools = names.filterIt(it.contains("permission"))
      check permissionTools == @["revoke_permission"]

    test "delegate_to_agent is there only when [[a2a.agents]] lists some (E13.4)":
      defer: useA2aAgents(@[])
      useA2aAgents(@[])
      check not nativeSessionTools().anyIt(it.name == DelegateToolName)
      useA2aAgents(@[A2aAgent(name: "planner", url: "https://p/a2a", tokenEnv: "T", host: "p")])
      let tool = nativeSessionTools().filterIt(it.name == DelegateToolName)
      check tool.len == 1 and "planner" in tool[0].schemaJson

    test "E34: loadContext é lido uma vez e o preferencesMd chega aos builders":
      ## loadSessionContext lê o contexto; withSessionCompleteFn reutiliza
      ## plan.preferencesMd em vez de ler o port de novo.
      type LoadCounter = ref object
        loads: int
      let counter = LoadCounter()
      let userId = UserId("u-e34")
      let paddockDir = getTempDir() / "donkey_session_bootstrap_e34"
      let memory = MemoryRuntimePort(
        loadContext: proc(userId: UserId): UserContext {.gcsafe, raises: [].} =
          inc counter.loads
          UserContext(userId: userId, preferencesMd: """
provider = "gemini"
model = "gemini-2.5-flash"
"""),
        paddockDir: proc(userId: UserId): string {.gcsafe, raises: [].} = paddockDir)
      defer: setCredentialForTest("GEMINI_API_KEY", "")
      setCredentialForTest("GEMINI_API_KEY", "test-gemini-key")
      let plan = (loadSessionContext(memory, userId) |> loadSessionBootstrapPlan) |>->
        withSessionCompleteFn(nil, e34RuntimeBuilder, memory, userId,
                              ProviderDefaults(), nil, nil, nil, nil, nil,
                              mediaReader = "")
      check counter.loads == 1
      check plan.preferencesMd.contains("gemini-2.5-flash")
      let req = CompletionRequest(messages: @[ChatMessage(role: "user", text: "oi")])
      let routed = plan.streamRouting.route(req)
      check routed.isSome
      check routed.get.providerName == "gemini"
      check routed.get.modelName == "gemini-2.5-flash"
      let answered = waitFor plan.asyncCompleteFn(req)
      check answered.isErr
      check answered.error == "gemini/gemini-2.5-flash"

    test "loadSessionBootstrapPlan maps context fields":
      let plan = loadSessionBootstrapPlan(SessionContext(
        preferencesMd: "provider = \"zai-coding\"",
        paddockDir: "/tmp/paddock-x",
        providerLabel: "zai-coding",
      ))
      check plan.preferencesMd.contains("provider")
      check plan.paddockDir == "/tmp/paddock-x"
      check plan.providerLabel == "zai-coding"

    test "buildProviderBundle exposes streamFn only for providers that implement it":
      let openrouter = buildProviderBundle("provider = \"openrouter\"", runtime_builder.buildProviderBundle)
      let anthropic = buildProviderBundle("provider = \"anthropic\"", runtime_builder.buildProviderBundle)
      let zaiAnthropic = buildProviderBundle("provider = \"zai-anthropic\"", runtime_builder.buildProviderBundle)
      let openai = buildProviderBundle("provider = \"openai\"", runtime_builder.buildProviderBundle)
      let deepseek = buildProviderBundle("provider = \"deepseek\"", runtime_builder.buildProviderBundle)
      let groq = buildProviderBundle("provider = \"groq\"", runtime_builder.buildProviderBundle)
      let ollama = buildProviderBundle("provider = \"ollama\"", runtime_builder.buildProviderBundle)
      let opencodeGo = buildProviderBundle("provider = \"opencode-go\"", runtime_builder.buildProviderBundle)
      let zen = buildProviderBundle("provider = \"zen\"", runtime_builder.buildProviderBundle)
      let gemini = buildProviderBundle("provider = \"gemini\"", runtime_builder.buildProviderBundle)
      let minimax = buildProviderBundle("provider = \"minimax\"", runtime_builder.buildProviderBundle)
      let zaiCoding = buildProviderBundle("provider = \"zai-coding\"", runtime_builder.buildProviderBundle)
      check openrouter.streamFn != nil
      check anthropic.streamFn != nil
      check zaiAnthropic.streamFn != nil
      check openai.streamFn != nil
      check deepseek.streamFn != nil
      check groq.streamFn != nil
      check ollama.streamFn != nil
      check opencodeGo.streamFn != nil
      check zen.streamFn != nil
      check gemini.streamFn == nil
      check minimax.streamFn == nil
      check zaiCoding.streamFn == nil

  when defined(withPostgres):
    const testDsn = "host=localhost port=5432 dbname=donkey_test"

    proc setupGraph() =
      let g = newMagmaGraph(testDsn)
      g.migrate()

    proc cleanGraph() =
      let g = newMagmaGraph(testDsn)
      let db = g.openDb()
      defer: db.close()
      try:
        db.exec(sql"DELETE FROM magma_edges")
        db.exec(sql"DELETE FROM magma_nodes")
      except CatchableError:
        discard

    proc fakeEmbedFn(text: string): seq[float32] {.gcsafe.} = @[]

    suite "session_bootstrap with multigraph memory":

      test "loadSessionContext prefers multigraph memory when graph has data":
        setupGraph()
        cleanGraph()
        let tmpDir = getTempDir() / "donkey_session_bootstrap_magma_first"
        let userId = UserId("u-session-bootstrap-magma-first")
        if dirExists(tmpDir):
          removeDir(tmpDir)
        createDir(tmpDir)
        createDir(tmpDir / $userId)
        defer:
          if dirExists(tmpDir):
            removeDir(tmpDir)

        writeFile(tmpDir / $userId / "PREFERENCES.md", """
provider = "anthropic"
model = "claude-opus-4-6"
""")

        let memory = MdFileAdapter(paddocksDir: tmpDir, magmaDsn: testDsn)
        let magma = newMagmaMemoryAdapter(testDsn, fakeEmbedFn)
        magma.savePreferences(userId, """
provider = "gemini"
model = "gemini-2.5-pro"
""")
        magma.saveUserMd(userId, "# Graph User")
        magma.appendMemory(userId, "graph memory")

        let ctx = loadSessionContext(memory.toRuntimePort(), userId)
        check ctx.preferencesMd.contains("provider = \"gemini\"")
        check ctx.providerLabel == "gemini/gemini-2.5-pro"

      test "loadSessionContext bootstraps multigraph memory from markdown when graph is empty":
        setupGraph()
        cleanGraph()
        let tmpDir = getTempDir() / "donkey_session_bootstrap_magma_bootstrap"
        let userId = UserId("u-session-bootstrap-magma-bootstrap")
        if dirExists(tmpDir):
          removeDir(tmpDir)
        createDir(tmpDir / $userId)
        defer:
          if dirExists(tmpDir):
            removeDir(tmpDir)

        writeFile(tmpDir / $userId / "USER.md", "# Bootstrap User")
        writeFile(tmpDir / $userId / "PREFERENCES.md", """
provider = "gemini"
model = "gemini-2.5-flash"
""")
        writeFile(tmpDir / $userId / "MEMORY.md", "bootstrap memory A\n\nbootstrap memory B")

        let memory = MdFileAdapter(paddocksDir: tmpDir, magmaDsn: testDsn)
        let ctx = loadSessionContext(memory.toRuntimePort(), userId)
        check ctx.preferencesMd.contains("provider = \"gemini\"")
        check ctx.providerLabel == "gemini/gemini-2.5-flash"

        let magma = newMagmaMemoryAdapter(testDsn, fakeEmbedFn)
        let graphCtx = magma.loadContext(userId)
        check graphCtx.userMd.contains("Bootstrap User")
        check graphCtx.preferencesMd.contains("gemini-2.5-flash")
        check graphCtx.memoryMd.contains("bootstrap memory A")
        check graphCtx.memoryMd.contains("bootstrap memory B")

      test "runtime port writes to multigraph and exports the markdown files":
        setupGraph()
        cleanGraph()
        let tmpDir = getTempDir() / "donkey_session_bootstrap_runtime_graph_only"
        let userId = UserId("u-session-bootstrap-runtime-graph-only")
        if dirExists(tmpDir):
          removeDir(tmpDir)
        defer:
          if dirExists(tmpDir):
            removeDir(tmpDir)

        let memory = MdFileAdapter(paddocksDir: tmpDir, magmaDsn: testDsn)
        let port = memory.toRuntimePort()
        port.saveUserMd(userId, "# Graph User")
        port.savePreferences(userId, """
provider = "gemini"
model = "gemini-2.5-flash"
""")
        check port.appendMemory(userId, "graph-only memory").isOk

        ## The graph is the store; the paddock files are its export.
        check readFile(memory.userMdPath(userId)) == "# Graph User"
        check readFile(memory.preferencesMdPath(userId)).contains("gemini-2.5-flash")
        check readFile(memory.memoryMdPath(userId)).contains("graph-only memory")

        let graphCtx = newMagmaMemoryAdapter(testDsn, fakeEmbedFn).loadContext(userId)
        check graphCtx.userMd == "# Graph User"
        check graphCtx.preferencesMd.contains("gemini-2.5-flash")
        check graphCtx.memoryMd.contains("graph-only memory")

      test "runtime identity and clearMemory use multigraph-backed preferences and memories":
        setupGraph()
        cleanGraph()
        let tmpDir = getTempDir() / "donkey_session_bootstrap_runtime_identity_graph"
        let userId = UserId("u-session-bootstrap-runtime-identity-graph")
        if dirExists(tmpDir):
          removeDir(tmpDir)
        defer:
          if dirExists(tmpDir):
            removeDir(tmpDir)

        let memory = MdFileAdapter(paddocksDir: tmpDir, magmaDsn: testDsn)
        let port = memory.toRuntimePort()
        port.savePreferences(userId, "provider = \"openrouter\"")
        check port.appendMemory(userId, "memory to clear").isOk
        check port.saveAgentIdentity(userId, PersonalityTraits(
          core: "Sou acolhedora e direta.",
          traits: @["calorosa", "voz_economica"],
        ), "Donkey").isOk

        let (name, traits) = port.loadAgentIdentity(userId)
        check name == "Donkey"
        check traits.core == "Sou acolhedora e direta."
        check readFile(memory.preferencesMdPath(userId)).contains("agent_name = \"Donkey\"")

        port.clearMemory(userId)
        let graphCtx = newMagmaMemoryAdapter(testDsn, fakeEmbedFn).loadContext(userId)
        check graphCtx.memoryMd == ""
        check graphCtx.preferencesMd.contains("agent_name = \"Donkey\"")

when isMainModule:
  runTests()
