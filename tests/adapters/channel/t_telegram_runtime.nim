import std/[json, os, sequtils, strutils, tables, unittest]
import results
import donkey/core/commands/command_routing
import donkey/core/commands/command_outcome
import donkey/core/log
import donkey/core/outbound/outbound
import donkey/adapters/channel/telegram
import donkey/adapters/channel/telegram_runtime
import donkey/adapters/channel/model_catalog_ui
import donkey/adapters/channel/common_runtime
import donkey/ports/http
import donkey/app/session_manager
import donkey/adapters/memory/md_file
import donkey/domain/agent_message
import donkey/domain/message
import donkey/ports/provider
import donkey/core/providers/smart_routing
import donkey/app/credential_runtime

proc runTests*() =
  suite "telegram_runtime":
    test "/doctor keeps the service's status marks, one per line":
      let report = "🩺 Donkey Doctor\n\n✅ Provider: OK (12ms)\n" &
                   "❌ Provider: timeout\n🔧 Tools loaded: 3\n"
      let text = telegramReplyText(CommandReply(topic: rtDoctor, text: report))
      check "✅ Provider: OK (12ms)" in text
      check "❌ Provider: timeout" in text
      check "✅ ✅" notin text and "❌ ✅" notin text and "❌ ❌" notin text
      check "🔧 🔧" notin text
      check text.count("🩺") == 1


    test "parseTelegramPrefs returns defaults when empty":
      let prefs = parseTelegramPrefs("")
      check prefs.provider == "zai-coding"
      check prefs.model == ""
      check prefs.thinking == "off"

    test "parseTelegramPrefs reads provider model and thinking":
      let prefs = parseTelegramPrefs("""
provider = "gemini"
model = "gemini-2.5-pro"
thinking = "high"
""")
      check prefs.provider == "gemini"
      check prefs.model == "gemini-2.5-pro"
      check prefs.thinking == "high"

    test "parseCallbackData parses model set":
      let callback = parseCallbackData("models:set:openrouter:openai/gpt-4o")
      check callback.kind == cbkModelsSet
      check callback.provider == "openrouter"
      check callback.model == "openai/gpt-4o"

    test "parseCallbackData parses thinking set":
      let callback = parseCallbackData("think:set:medium")
      check callback.kind == cbkThinkSet
      check callback.value == "medium"

    test "parseCallbackData parses core callbacks":
      check parseCallbackData("personality:tone:warm").kind == cbkPersonality
      check parseCallbackData("name:Ada").kind == cbkName

    test "parseCommandText parses continue":
      let cmd = parseCommandText("/continue abc123")
      check cmd.kind == cmdContinue
      check cmd.value == "abc123"

    test "parseCommandText parses reset":
      check parseCommandText("/reset").kind == cmdReset

    test "parseCommandText parses skill":
      let cmd = parseCommandText("/skill search browser")
      check cmd.kind == cmdSkill
      check cmd.value == "search browser"

    test "handleTelegramTaskCommand delegates to ensure callback when provided":
      var sm: SessionManager
      sm.init()
      var tgAdapter = TelegramAdapter(
        resolver: newIdentityResolver(getTempDir() / "donkey_tg_runtime_resolver_test"),
      )
      let covered = [
        (cmdDebug, tkDebugToggle, "/debug"),
        (cmdReset, tkReset, "/reset"),
        (cmdNew, tkNew, "/new"),
        (cmdCompact, tkCompact, "/compact"),
        (cmdStop, tkStop, "/stop"),
        (cmdRestart, tkRestart, "/restart"),
        (cmdBind, tkBind, "/bind"),
      ]
      for (kind, expectedTask, text) in covered:
        var msgSeq = 0
        var called = false
        var seenTask = tkUserMsg
        var seenUserId = ""
        var seenPayload = ""
        let msg = InboundMessage(
          userId: UserId("u-tg-" & $kind),
          channel: ckTelegram,
          channelId: "42",
          text: text,
        )
        let ensureTaskSession =
          proc(seenMsg: InboundMessage; taskKind: TaskKind; payload: string) {.gcsafe.} =
            {.cast(gcsafe).}:
              called = true
              seenTask = taskKind
              seenUserId = $seenMsg.userId
              seenPayload = payload
        let logger = newLogger("test.tg_task")
        check handleTelegramTaskCommand(
          sm, msg, newCommandDecision(kind), tgAdapter, msgSeq, logger, ensureTaskSession)
        check called
        check seenTask == expectedTask
        check seenUserId == $msg.userId
        check seenPayload == ""
        check msgSeq == 0

    test "handleTelegramUiCallback delegates reset callback to ensure callback when provided":
      var sm: SessionManager
      sm.init()
      var tgAdapter = TelegramAdapter(
        resolver: newIdentityResolver(getTempDir() / "donkey_tg_runtime_resolver_reset_callback_test"),
      )
      var presentationState = initPresentationState()
      let tmpDir = getTempDir() / "donkey_tg_runtime_reset_callback"
      let memory = MdFileAdapter(paddocksDir: tmpDir)
      defer:
        if dirExists(tmpDir):
          removeDir(tmpDir)
      var msgSeq = 0
      var called = false
      var seenTask = tkUserMsg
      let msg = InboundMessage(
        userId: UserId("u-tg-reset-callback"),
        channel: ckTelegram,
        channelId: "42",
        callbackId: "cb-reset",
        text: "/callback reset",
      )
      let completeBuilder =
        proc(preferencesMd: string): CompleteFn {.gcsafe.} = nil
      let modelCatalogLoader: ModelCatalogLoader =
        proc(providerName: string): Result[ModelCatalogResult, string] {.gcsafe.} =
          ok(ModelCatalogResult())
      let logger = newLogger("test.telegram")
      let ensureTaskSession =
        proc(seenMsg: InboundMessage; taskKind: TaskKind; payload: string) {.gcsafe.} =
          {.cast(gcsafe).}:
            called = true
            seenTask = taskKind
            check $seenMsg.userId == $msg.userId
            check payload == ""
      check handleTelegramUiCallback(
        msg, parseCallbackData("reset"), sm, tgAdapter, presentationState, memory,
        completeBuilder, modelCatalogLoader, 0, 0, msgSeq, 0, logger, ensureTaskSession)
      check called
      check seenTask == tkReset
      check msgSeq == 0

    test "handleTelegramUiCallback routes reasoning callback through local toggle":
      var sm: SessionManager
      sm.init()
      var tgAdapter = TelegramAdapter(
        resolver: newIdentityResolver(getTempDir() / "donkey_tg_runtime_resolver_reasoning_callback_test"),
      )
      var presentationState = initPresentationState()
      let tmpDir = getTempDir() / "donkey_tg_runtime_reasoning_callback"
      let memory = MdFileAdapter(paddocksDir: tmpDir)
      let userId = UserId("u-tg-reasoning-callback")
      defer:
        if dirExists(tmpDir):
          removeDir(tmpDir)
      memory.savePreferences(userId, "reasoning = \"off\"")
      var msgSeq = 0
      let msg = InboundMessage(
        userId: userId,
        channel: ckTelegram,
        channelId: "42",
        callbackId: "cb-reasoning",
        text: "/callback reasoning",
      )
      let completeBuilder =
        proc(preferencesMd: string): CompleteFn {.gcsafe.} = nil
      let modelCatalogLoader: ModelCatalogLoader =
        proc(providerName: string): Result[ModelCatalogResult, string] {.gcsafe.} =
          ok(ModelCatalogResult())
      let logger = newLogger("test.telegram")
      check handleTelegramUiCallback(
        msg, parseCallbackData("reasoning"), sm, tgAdapter, presentationState, memory,
        completeBuilder, modelCatalogLoader, 0, 0, msgSeq, 0, logger)
      check memory.loadContext(userId).preferencesMd.contains("reasoning = \"on\"")

    test "handleTelegramUiCommand handles deferred config commands without falling back":
      var tgAdapter = TelegramAdapter(
        resolver: newIdentityResolver(getTempDir() / "donkey_tg_runtime_resolver_deferred_ui_test"),
      )
      var presentationState = initPresentationState()
      let tmpDir = getTempDir() / "donkey_tg_runtime_deferred_ui"
      let memory = MdFileAdapter(paddocksDir: tmpDir)
      defer:
        if dirExists(tmpDir):
          removeDir(tmpDir)
      let logger = newLogger("test.telegram")
      let modelCatalogLoader: ModelCatalogLoader =
        proc(providerName: string): Result[ModelCatalogResult, string] {.gcsafe.} =
          ok(ModelCatalogResult())
      let commands = [cmdVerbose, cmdExec, cmdQueue, cmdUsage, cmdTts]
      for kind in commands:
        let msg = InboundMessage(
          userId: UserId("u-tg-deferred-" & $kind),
          channel: ckTelegram,
          channelId: "42",
          text: "/" & $kind,
        )
        check handleTelegramUiCommand(
          msg, newCommandDecision(kind), tgAdapter, presentationState, memory,
          modelCatalogLoader, 0, 0, logger)

    test "buildProviderButtons marks the provider it is given":
      ## The buttons take the selection as data: they read no preferences.
      let buttons = buildProviderButtons("gemini")
      check buttons.len > 0
      check buttons.anyIt(it.anyIt(it[0].startsWith("✓ gemini")))

    test "buildProviderButtons only shows the providers it is given":
      let buttons = buildProviderButtons("gemini", only = @["gemini"])
      check buttons.len == 1
      check buttons[0].len == 1
      check buttons[0][0][1] == "models:provider:gemini"

    test "providerCatalogIsLive caches the live answer":
      let state = new(int)
      let loader: ModelCatalogLoader =
        proc(providerName: string): Result[ModelCatalogResult, string] {.gcsafe.} =
          if state[] > 0:
            return err("the loader must not be called twice")
          inc state[]
          ok(ModelCatalogResult(source: mcsLive))
      check providerCatalogIsLive(loader, "cache-test-provider")
      check providerCatalogIsLive(loader, "cache-test-provider")
      check state[] == 1

    test "providerCatalogIsLive rejects a fallback catalog":
      let loader: ModelCatalogLoader =
        proc(providerName: string): Result[ModelCatalogResult, string] {.gcsafe.} =
          ok(ModelCatalogResult(source: mcsFallback))
      check not providerCatalogIsLive(loader, "fallback-test-provider")

    test "modelProviderButtons keeps only keyed providers with a live catalog":
      resetLiveCatalogCacheForTest()
      let live: ModelCatalogLoader =
        proc(providerName: string): Result[ModelCatalogResult, string] {.gcsafe.} =
          ok(ModelCatalogResult(source: mcsLive))
      let buttons = modelProviderButtons("gemini", live,
                                         providerAvailability(@["gemini"]))
      check buttons.len == 1
      check buttons[0].len == 1
      check buttons[0][0][1] == "models:provider:gemini"

    test "modelProviderButtons hides a provider without a key or a live catalog":
      resetLiveCatalogCacheForTest()
      let fallback: ModelCatalogLoader =
        proc(providerName: string): Result[ModelCatalogResult, string] {.gcsafe.} =
          ok(ModelCatalogResult(source: mcsFallback))
      check modelProviderButtons("gemini", fallback,
                                 providerAvailability(@["gemini"])).len == 0
      let live: ModelCatalogLoader =
        proc(providerName: string): Result[ModelCatalogResult, string] {.gcsafe.} =
          ok(ModelCatalogResult(source: mcsLive))
      check modelProviderButtons("gemini", live, providerAvailability(@[])).len == 0

    test "models:back rebuilds the provider keyboard with the same filter":
      resetLiveCatalogCacheForTest()
      setCredentialForTest("GEMINI_API_KEY", "test-key")
      defer: setCredentialForTest("GEMINI_API_KEY", "")
      var sm: SessionManager
      sm.init()
      var captured = ""
      let apiHttp = HttpRuntimePort(
        post: proc(url, body: string; headers: seq[HttpHeader] = @[]):
                Result[HttpResponse, string] {.gcsafe.} =
          captured = body
          ok(HttpResponse(status: 200,
                          body: """{"ok":true,"result":{"message_id":1}}""")))
      var tgAdapter = TelegramAdapter(
        resolver: newIdentityResolver(getTempDir() / "donkey_tg_back_resolver"),
        apiHttp: apiHttp,
        chatIds: {"u-tg-back": "42"}.toTable,
      )
      var presentationState = initPresentationState()
      setUiMsgId(presentationState, ckTelegram, UserId("u-tg-back"),
                 UiSlotModels, "77")
      let tmpDir = getTempDir() / "donkey_tg_back_models"
      let memory = MdFileAdapter(paddocksDir: tmpDir)
      defer:
        if dirExists(tmpDir):
          removeDir(tmpDir)
      let msg = InboundMessage(
        userId: UserId("u-tg-back"), channel: ckTelegram, channelId: "42",
        callbackId: "cb-back", text: "/callback models:back")
      let completeBuilder =
        proc(preferencesMd: string): CompleteFn {.gcsafe.} = nil
      let loader: ModelCatalogLoader =
        proc(providerName: string): Result[ModelCatalogResult, string] {.gcsafe.} =
          ok(ModelCatalogResult(source: mcsLive))
      var msgSeq = 0
      check handleTelegramUiCallback(
        msg, parseCallbackData("models:back"), sm, tgAdapter, presentationState,
        memory, completeBuilder, loader, 0, 0, msgSeq, 0,
        newLogger("test.telegram"))
      ## Only the provider with a key (and a live catalog) is offered.
      var callbacks: seq[string]
      for row in parseJson(captured)["reply_markup"]["inline_keyboard"]:
        for button in row:
          callbacks.add button["callback_data"].getStr()
      check callbacks == @["models:provider:gemini"]

    test "modelProviderView explains an empty provider list":
      ## An empty keyboard would leave the person stuck with no buttons.
      resetLiveCatalogCacheForTest()
      let live: ModelCatalogLoader =
        proc(providerName: string): Result[ModelCatalogResult, string] {.gcsafe.} =
          ok(ModelCatalogResult(source: mcsLive))
      let view = modelProviderView("", live, providerAvailability(@[]))
      check view.buttons.len == 0
      check view.text == NoProviderText

    test "buildThinkButtons marks the level it is given":
      let buttons = buildThinkButtons("medium")
      check buttons.len == 1
      check buttons[0].anyIt(it[0] == "✓ medium")

    test "handleTelegramCoreCommand handles /skill locally":
      var sm: SessionManager
      sm.init()
      var tgAdapter = TelegramAdapter(
        resolver: newIdentityResolver(getTempDir() / "donkey_tg_runtime_resolver_skill_test"),
      )
      var presentationState = initPresentationState()
      let tmpDir = getTempDir() / "donkey_tg_runtime_skill"
      let memory = MdFileAdapter(paddocksDir: tmpDir)
      defer:
        if dirExists(tmpDir):
          removeDir(tmpDir)
      let msg = InboundMessage(
        userId: UserId("u-tg-skill"),
        channel: ckTelegram,
        channelId: "42",
        text: "/skill",
      )
      let completeBuilder =
        proc(preferencesMd: string): CompleteFn {.gcsafe.} = nil
      var msgSeq = 0
      let logger = newLogger("test.tg_core")
      check handleTelegramCoreCommand(
        sm, msg, newCommandDecision(cmdSkill), tgAdapter, presentationState, memory,
        completeBuilder, 0, 0, msgSeq, logger)

    test "buildTelegramStatusText includes provider and thinking":
      let tmpDir = getTempDir() / "donkey_tg_runtime_status"
      let memory = MdFileAdapter(paddocksDir: tmpDir)
      let userId = UserId("u-tg-status")
      defer:
        if dirExists(tmpDir):
          removeDir(tmpDir)
      memory.savePreferences(userId, """
provider = "anthropic"
model = "claude-opus"
thinking = "low"
""")
      let text = buildTelegramStatusText(memory, userId, 7, 2, 0).get
      check text.contains("anthropic / claude-opus")
      check text.contains("Thinking: low")

    test "saveTelegramPreference upserts key":
      let tmpDir = getTempDir() / "donkey_tg_runtime_save"
      let memory = MdFileAdapter(paddocksDir: tmpDir)
      let userId = UserId("u-tg-save")
      defer:
        if dirExists(tmpDir):
          removeDir(tmpDir)
      memory.savePreferences(userId, "provider = \"zai-coding\"")
      saveTelegramPreference(memory, userId, "provider", "gemini")
      let prefs = memory.loadContext(userId).preferencesMd
      check prefs.contains("provider = \"gemini\"")

when isMainModule:
  runTests()
