## Parity tests for buildProviderSpec and availability after the descriptor table.
##
## Every case below is the behaviour the hardcoded `case` had before US-001.

import std/[atomics, options, os, strutils, tempfiles, unittest]
import chronos
import donkey/adapters/state/installation_id
import donkey/app/credential_runtime
import donkey/app/session_bootstrap
import donkey/core/pipeops
import donkey/core/types
import donkey/core/providers/smart_routing
import donkey/domain/providers/descriptors
import donkey/domain/message
import donkey/ports/provider
import donkey/ports/memory

const SingleKeys = [
  "OPENROUTER_API_KEY", "OPENAI_API_KEY", "DEEPSEEK_API_KEY",
  "GROQ_API_KEY", "OPENCODE_API_KEY", "OPENCODE_GO_API_KEY", "ZEN_API_KEY",
  "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ZAI_ANTHROPIC_API_KEY",
  "ZAI_CODING_API_KEY", "ZAI_API_KEY", "ZHIPU_API_KEY", "GEMINI_API_KEY",
  "MINIMAX_API_KEY", "OLLAMA_BASE_URL",
]

proc clearEnv() =
  resetCredentialPools()
  setCredentialForTest("DONKEY_HOME", "")
  setCredentialForTest("OPENCODE_SESSION_ID", "")
  useOpenCodeSessionResolver(nil)
  for name in SingleKeys:
    setCredentialForTest(name, "")
    setCredentialForTest(poolEnvName(name), "")

proc specFor(name: string; model = ""; conversationId = ""): ProviderSpec =
  resetCredentialPools()
  buildProviderSpec(ProviderPrefs(providerName: name, modelName: model), conversationId)

proc affinityBuilder(spec: ProviderSpec): ProviderBundle {.gcsafe, nimcall.} =
  ProviderBundle(completeFn: proc(req: CompletionRequest):
      Result[CompletionResponse, string] {.gcsafe, raises: [].} =
    ok(CompletionResponse(text: spec.sessionId)))

proc routeReportingBuilder(spec: ProviderSpec): ProviderBundle {.gcsafe, nimcall.} =
  ProviderBundle(completeFn: proc(req: CompletionRequest):
      Result[CompletionResponse, string] {.gcsafe, raises: [].} =
    ok(CompletionResponse(text: spec.providerName & "/" & spec.modelName,
                          inputTokens: 100, outputTokens: 20)))

proc failingRouteBuilder(spec: ProviderSpec): ProviderBundle {.gcsafe, nimcall.} =
  ProviderBundle(completeFn: proc(req: CompletionRequest):
      Result[CompletionResponse, string] {.gcsafe, raises: [].} =
    err("selected route failed"))

var gProviderCalls: Atomic[int]  ## async completions run on a worker thread

proc countingFailingBuilder(spec: ProviderSpec): ProviderBundle {.gcsafe, nimcall.} =
  let route = spec.providerName & "/" & spec.modelName
  ProviderBundle(completeFn: proc(req: CompletionRequest):
      Result[CompletionResponse, string] {.gcsafe, raises: [].} =
    gProviderCalls.atomicInc
    err(route & " failed"))

proc runTests*() =
  suite "buildProviderSpec parity":

    setup: clearEnv()
    teardown: clearEnv()

    test "each provider keeps its name, default model and key env":
      type SpecCase = tuple[provider, envName, expectedName, expectedModel: string]
      let cases: seq[SpecCase] = @[
        (provider: "openrouter", envName: "OPENROUTER_API_KEY", expectedName: "openrouter", expectedModel: "openai/gpt-6.1-sol"),
        (provider: "openai", envName: "OPENAI_API_KEY", expectedName: "openai", expectedModel: "gpt-6.2-sol"),
        (provider: "deepseek", envName: "DEEPSEEK_API_KEY", expectedName: "deepseek", expectedModel: "deepseek-flash"),
        (provider: "groq", envName: "GROQ_API_KEY", expectedName: "groq", expectedModel: "openai/gpt-oss-120b"),
        (provider: "anthropic", envName: "ANTHROPIC_API_KEY", expectedName: "anthropic", expectedModel: "claude-sonnet-5-5"),
        (provider: "gemini", envName: "GEMINI_API_KEY", expectedName: "gemini", expectedModel: "gemini-4-hydrogen"),
        (provider: "minimax", envName: "MINIMAX_API_KEY", expectedName: "minimax", expectedModel: "MiniMax-M3.1-Flash"),
        (provider: "zai", envName: "ZAI_API_KEY", expectedName: "zai", expectedModel: "glm-4.7"),
        (provider: "zai-coding", envName: "ZAI_CODING_API_KEY", expectedName: "zai-coding", expectedModel: "glm-4.7"),
      ]
      for c in cases:
        setCredentialForTest(c.envName, "key-" & c.provider)
        let spec = specFor(c.provider)
        check spec.providerName == c.expectedName
        check spec.modelName == c.expectedModel
        check spec.apiKey == "key-" & c.provider

    test "an explicit model overrides the descriptor default":
      setCredentialForTest("OPENAI_API_KEY", "k")
      let spec = specFor("openai", model = "gpt-custom")
      check spec.modelName == "gpt-custom"

    test "proactive watches use current /models selection over the auxiliary default":
      var preferences = "provider = \"openai\"\nmodel = \"chat-first\"\n"
      let memory = MemoryRuntimePort(loadContext:
        proc(uid: UserId): UserContext {.gcsafe, raises: [].} =
          UserContext(userId: uid, preferencesMd:
            (if $uid == "selected": preferences else: "")))
      let decide = buildFluidDecider(memory, routeReportingBuilder,
        "openrouter/aux/model", costPer1mUsd = 2.0,
        providerDefaults = ProviderDefaults(providerName: "gemini", modelName: "instance"))
      let chosen = decide(UserId("selected"), "something happened")
      check chosen.text == "openai/chat-first"
      check chosen.costUsd > 0.0
      preferences = "provider = \"deepseek\"\nmodel = \"chat-second\"\n"
      check decide(UserId("selected"), "something happened").text == "deepseek/chat-second"
      check decide(UserId("other"), "something happened").text == "openrouter/aux/model"
      let inherited = buildFluidDecider(memory, routeReportingBuilder, "",
        providerDefaults = ProviderDefaults(providerName: "gemini", modelName: "instance"))
      check inherited(UserId("other"), "something happened").text == "gemini/instance"
      check inherited(UserId("selected"), "something happened").text == "deepseek/chat-second"

    test "a failed selection is the turn's error, with no other provider called":
      setCredentialForTest("DEEPSEEK_API_KEY", "key")
      setCredentialForTest("OPENROUTER_API_KEY", "key")
      let memory = MemoryRuntimePort(loadContext:
        proc(uid: UserId): UserContext {.gcsafe, raises: [].} =
          UserContext(userId: uid, preferencesMd:
            "provider = \"deepseek\"\nmodel = \"chat-model\""))
      let plan = withSessionCompleteFn(countingFailingBuilder, memory,
        UserId("u1"), ProviderDefaults(), nil, nil, nil, nil, nil,
        plan = SessionBootstrapPlan(preferencesMd:
          "provider = \"deepseek\"\nmodel = \"chat-model\""))
      for strict in [false, true]:
        let req = CompletionRequest(providerStrict: strict,
          providerOverride: (if strict: "deepseek" else: ""),
          modelOverride: (if strict: "chat-model" else: ""))
        gProviderCalls.store(0)
        let sync = plan.completeFn(req)
        check sync.isErr and sync.error == "deepseek/chat-model failed"
        check gProviderCalls.load == 1
        gProviderCalls.store(0)
        let asynced = waitFor plan.asyncCompleteFn(req)
        check asynced.isErr and asynced.error == "deepseek/chat-model failed"
        check gProviderCalls.load == 1

    test "opencode IDs are independent per conversation and stable on resume":
      let root = createTempDir("donkey-opencode-session-", "")
      defer: removeDir(root)
      useOpenCodeSessionResolver(opencodeSessionIdAt)
      setCredentialForTest("DONKEY_HOME", root)
      setCredentialForTest("OPENCODE_API_KEY", "key-a")
      let first = specFor("opencode-go", conversationId = "conversation-a")
      let second = specFor("opencode-go", conversationId = "conversation-b")
      check first.sessionId.startsWith("donkey-")
      check second.sessionId.startsWith("donkey-")
      check first.sessionId != second.sessionId
      check not first.sessionId.contains("conversation-a")
      check not first.sessionId["donkey-".len .. ^1].contains("key-a")  ## "donkey-a…" holds "key-a"
      let persisted = readFile(root / OpenCodeSessionFile).strip()
      check persisted.len > 0
      check persisted != first.sessionId
      ## Resume and rotate the credential; identity only depends on the
      ## persisted namespace and the existing conversation ID.
      useOpenCodeSessionResolver(nil)
      useOpenCodeSessionResolver(opencodeSessionIdAt)
      setCredentialForTest("OPENCODE_API_KEY", "key-b")
      check specFor("opencode-go", conversationId = "conversation-a").sessionId == first.sessionId
      check readFile(root / OpenCodeSessionFile).strip() == persisted
      check specFor("zen", conversationId = "conversation-a").sessionId == first.sessionId
      setCredentialForTest("OPENCODE_SESSION_ID", "pinned-42")
      let pinned = specFor("opencode-go", conversationId = "conversation-a").sessionId
      check pinned != "pinned-42"
      check pinned != first.sessionId
      check specFor("opencode-go", conversationId = "conversation-a").sessionId == pinned
      check specFor("opencode-go", conversationId = "conversation-b").sessionId != pinned

    test "actor affinity reaches routed sync, async and streaming specs":
      useOpenCodeSessionResolver(opencodeSessionIdAt)
      setCredentialForTest("OPENCODE_SESSION_ID", "test-install")
      setCredentialForTest("OPENCODE_API_KEY", "key-a")
      let prefs = "provider = \"opencode-go\""
      let bootstrap = SessionBootstrap(
        completeFn: buildCompleteFn(prefs, affinityBuilder),
        asyncCompleteFn: buildAsyncCompleteFn(prefs, affinityBuilder),
        streamRouting: StreamRouting(route: buildStreamRouteFn(prefs),
                                     runtime: affinityBuilder))
      let scopeA = ConversationAffinity(id: "registry-a")
      let a = withConversationAffinity(bootstrap, scopeA)
      let b = withConversationAffinity(bootstrap, ConversationAffinity(id: "registry-b"))
      let resumed = withConversationAffinity(bootstrap, ConversationAffinity(id: "registry-a"))
      let req = CompletionRequest(messages: @[ChatMessage(role: "user", text: "hi")])
      let aId = a.completeFn(req).get.text
      let bId = b.completeFn(req).get.text
      check aId.len > 0
      check bId.len > 0
      check aId != bId
      check resumed.completeFn(req).get.text == aId
      check a.streamRouting.route(req).get.sessionId == aId
      check b.streamRouting.route(req).get.sessionId == bId
      check (waitFor a.asyncCompleteFn(req)).get.text == aId
      check (waitFor b.asyncCompleteFn(req)).get.text == bId
      var child = req
      child.gatewayConversationId = "registry-a/subagent/1"
      check a.completeFn(child).get.text != aId
      check a.completeFn(child).get.text == a.streamRouting.route(child).get.sessionId
      scopeA.id = "registry-new"
      let newId = a.completeFn(req).get.text
      check newId != aId
      check a.streamRouting.route(req).get.sessionId == newId
      check (waitFor a.asyncCompleteFn(req)).get.text == newId

    test "standalone requests never share affinity, even with a namespace pin":
      useOpenCodeSessionResolver(opencodeSessionIdAt)
      setCredentialForTest("OPENCODE_SESSION_ID", "pinned-42")
      let a = specFor("opencode-go").sessionId
      let b = specFor("opencode-go").sessionId
      check a.len > 0
      check b.len > 0
      check a != b

    test "unavailable namespace fails closed":
      let root = createTempDir("donkey-opencode-session-", "")
      defer: removeDir(root)
      let badPath = root / "file-instead-of-dir"
      writeFile(badPath, "not a directory")
      useOpenCodeSessionResolver(opencodeSessionIdAt)
      setCredentialForTest("DONKEY_HOME", badPath)
      check specFor("opencode-go", conversationId = "conversation-a").sessionId.len == 0

    test "opencode and opencode-go resolve to the same provider":
      setCredentialForTest("OPENCODE_API_KEY", "k")
      let spec = specFor("opencode")
      check spec.providerName == "opencode-go"
      check spec.modelName == "opencode/deepseek-4.1-flash"
      check spec.apiKey == "k"

    test "zen alias keeps the zen identity":
      setCredentialForTest("ZEN_API_KEY", "k")
      let spec = specFor("opencode-zen")
      check spec.providerName == "zen"
      check spec.modelName == "zen/deepseek-4.1-flash"
      check spec.apiKey == "k"

    test "ollama uses OLLAMA_BASE_URL as its endpoint":
      setCredentialForTest("OLLAMA_BASE_URL", "http://127.0.0.1:11434")
      let spec = specFor("ollama")
      check spec.providerName == "ollama"
      check spec.modelName == "llama3.3"
      check spec.apiKey == "http://127.0.0.1:11434"

    test "zai-anthropic keeps the documented fallback order":
      setCredentialForTest("ANTHROPIC_AUTH_TOKEN", "from-anthropic-token")
      setCredentialForTest("ZAI_CODING_API_KEY", "from-coding")
      let spec = specFor("zai-anthropic")
      check spec.apiKey == "from-anthropic-token"
      check spec.modelName == "glm-4.7"

    test "zai-anthropic falls through to ZHIPU_API_KEY":
      setCredentialForTest("ZHIPU_API_KEY", "from-zhipu")
      check specFor("zai-anthropic").apiKey == "from-zhipu"

    test "an unknown provider keeps the zai-coding fallback":
      setCredentialForTest("ZAI_CODING_API_KEY", "k")
      let spec = specFor("invented")
      check spec.providerName == "zai-coding"
      check spec.modelName == "glm-4.7"
      check spec.apiKey == "k"

    test "no key configured yields an empty apiKey":
      check specFor("openai").apiKey == ""

    test "the descriptor's base URL override travels in the spec":
      setCredentialForTest("NVIDIA_BASE_URL", "https://nim.example/v1")
      defer: setCredentialForTest("NVIDIA_BASE_URL", "")
      check specFor("nvidia").baseUrl == "https://nim.example/v1"
      check specFor("openai").baseUrl == ""

  suite "provider availability parity":

    setup: clearEnv()
    teardown: clearEnv()

    test "the plural env alone marks a provider available":
      setCredentialForTest("OPENAI_API_KEYS", "a,b")
      check isProviderAvailable(detectProviderAvailability(), "openai")

    test "each provider lights its own field":
      setCredentialForTest("OPENROUTER_API_KEY", "k")
      check isProviderAvailable(detectProviderAvailability(), "openrouter")
      clearEnv()

      setCredentialForTest("OPENCODE_API_KEY", "k")
      let av = detectProviderAvailability()
      check isProviderAvailable(av, "opencode-go")
      check isProviderAvailable(av, "zen")
      clearEnv()

      setCredentialForTest("ZHIPU_API_KEY", "k")
      let zai = detectProviderAvailability()
      check isProviderAvailable(zai, "zai-coding")
      check isProviderAvailable(zai, "zai-anthropic")

    test "an empty environment leaves every provider unavailable":
      let av = detectProviderAvailability()
      check not isProviderAvailable(av, "openrouter")
      check not isProviderAvailable(av, "anthropic")
      check not isProviderAvailable(av, "openai")
      check not isProviderAvailable(av, "deepseek")
      check not isProviderAvailable(av, "zai-anthropic")
      check not isProviderAvailable(av, "gemini")
      check not isProviderAvailable(av, "minimax")
      check not isProviderAvailable(av, "zai")
      check not isProviderAvailable(av, "zai-coding")
      check not isProviderAvailable(av, "groq")
      check not isProviderAvailable(av, "ollama")
      check not isProviderAvailable(av, "opencode-go")
      check not isProviderAvailable(av, "zen")

when isMainModule:
  runTests()
