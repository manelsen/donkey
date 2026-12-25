## Parity tests for buildProviderSpec and availability after the descriptor table.
##
## Every case below is the behaviour the hardcoded `case` had before US-001.

import std/[os, strutils, unittest]
import donkey/adapters/state/installation_id
import donkey/app/credential_runtime
import donkey/app/session_bootstrap
import donkey/core/pipeops
import donkey/core/providers/smart_routing
import donkey/domain/providers/descriptors
import donkey/ports/provider

const SingleKeys = [
  "OPENROUTER_API_KEY", "OPENAI_API_KEY", "DEEPSEEK_API_KEY",
  "GROQ_API_KEY", "OPENCODE_API_KEY", "OPENCODE_GO_API_KEY", "ZEN_API_KEY",
  "ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ZAI_ANTHROPIC_API_KEY",
  "ZAI_CODING_API_KEY", "ZAI_API_KEY", "ZHIPU_API_KEY", "GEMINI_API_KEY",
  "MINIMAX_API_KEY", "OLLAMA_BASE_URL",
]

proc clearEnv() =
  resetCredentialPools()
  for name in SingleKeys:
    setCredentialForTest(name, "")
    setCredentialForTest(poolEnvName(name), "")

proc specFor(name: string; model = ""): ProviderSpec =
  resetCredentialPools()
  buildProviderSpec(ProviderPrefs(providerName: name, modelName: model))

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

    test "the opencode session id is stable, persisted and carries no key":
      ## The gateway routes by this id and rejects the request without it.
      ## It must survive a restart and must not be a function of the
      ## credential: a digest of the key would be a fingerprint to verify
      ## guesses against, and rotating the key would move the route.
      let root = getTempDir() / "donkey-opencode-session-spec"
      removeDir(root)
      defer:
        removeDir(root)
        clearEnv()
      clearEnv()
      useOpenCodeSessionResolver(opencodeSessionIdAt)
      setCredentialForTest("DONKEY_HOME", root)
      setCredentialForTest("OPENCODE_API_KEY", "key-a")

      let first = specFor("opencode-go")
      check first.sessionId.startsWith("donkey-")
      check not first.sessionId.contains("key-a")
      ## persisted: the next turn (or a restart) reads the same id back
      check readFile(root / OpenCodeSessionFile).strip() == first.sessionId
      ## another credential is the same installation: same id
      setCredentialForTest("OPENCODE_API_KEY", "key-b")
      check specFor("opencode-go").sessionId == first.sessionId
      ## the operator can pin it instead of using the generated one
      setCredentialForTest("OPENCODE_SESSION_ID", "pinned-42")
      check specFor("opencode-go").sessionId == "pinned-42"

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
