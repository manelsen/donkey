## Characterization for the descriptor-backed factory helpers in
## runtime_builder. They must return exactly the metadata the descriptor table
## already declares, so the builder and the catalog stop repeating it.

import std/[json, os, strutils, unittest]
import donkey/adapters/provider/runtime_builder
import donkey/core/pipeops
import donkey/domain/message
import donkey/domain/providers/descriptors
import donkey/domain/providers/profile_gateways
import donkey/ports/http
import donkey/ports/provider

type
  Capture = ref object
    url:     string
    body:    string
    headers: seq[HttpHeader]

proc recordingPort(cap: Capture): HttpRuntimePort =
  ## Answers every compat request so the factory's choice of branch is
  ## observable: URL and credential are captured, no socket is opened.
  HttpRuntimePort(
    postNoRedirect: proc (url, body: string; headers: seq[HttpHeader] = @[]):
                     Result[HttpResponse, string] {.gcsafe.} =
      cap.url = url
      cap.body = body
      cap.headers = headers
      let reply = if parseJson(body){"stream"}.getBool(false):
                    "data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\ndata: [DONE]\n\n"
                  else: """{"choices":[{"message":{"content":"ok"}}]}"""
      ok(HttpResponse(status: 200, body: reply))
  )

func headerValue(headers: seq[HttpHeader]; name: string): string =
  for header in headers:
    if header.name.toLowerAscii() == name.toLowerAscii():
      return header.value
  ""

const EndpointCases = [
  ("openrouter",   "https://openrouter.ai/api/v1/chat/completions"),
  ("openai",       "https://api.openai.com/v1/chat/completions"),
  ("deepseek",     "https://api.deepseek.com/v1/chat/completions"),
  ("ollama",       "http://localhost:11434"),
  ("groq",         "https://api.groq.com/openai/v1/chat/completions"),
  ("opencode-go",  "https://opencode.ai/zen/go/v1/chat/completions"),
  ("subq",         "https://api.subq.ai/v1/chat/completions"),
  ("martllm",      "https://api.martllm.com/v1/chat/completions"),
  ("freeai",       "https://www.freeai.com/api/v1/chat/completions"),
  ("zen",          "https://opencode.ai/zen/v1/chat/completions"),
  ("anthropic",    "https://api.anthropic.com/v1/messages"),
  ("zai-anthropic", "https://api.z.ai/api/anthropic"),
  ("gemini",       "https://generativelanguage.googleapis.com/v1beta/models"),
  ("minimax",      "https://api.minimax.io/v1/chat/completions"),
  ("zai",          "https://api.z.ai/api/paas/v4/chat/completions"),
  ("zai-coding",   "https://api.z.ai/api/coding/paas/v4/chat/completions"),
  ("nvidia",       "https://integrate.api.nvidia.com/v1/chat/completions"),
  ("alibaba",      "https://dashscope-intl.aliyuncs.com/compatible-mode/v1/chat/completions"),
]

const DefaultModelCases = [
  ("openrouter",   "openai/gpt-6.1-sol"),
  ("openai",       "gpt-6.2-sol"),
  ("deepseek",     "deepseek-flash"),
  ("ollama",       "llama3.3"),
  ("groq",         "openai/gpt-oss-120b"),
  ("opencode-go",  "opencode/deepseek-4.1-flash"),
  ("subq",         "subq-savant-latest"),
  ("martllm",      "deepseek/deepseek-v4-flash"),
  ("freeai",       "auto"),
  ("zen",          "zen/deepseek-4.1-flash"),
  ("anthropic",    "claude-sonnet-5-5"),
  ("zai-anthropic", "glm-4.7"),
  ("gemini",       "gemini-4-hydrogen"),
  ("minimax",      "MiniMax-M3.1-Flash"),
  ("zai",          "glm-4.7"),
  ("zai-coding",   "glm-4.7"),
  ("nvidia",       "nvidia/nemotron-3.5-super-vl-120b-a12b"),
  ("alibaba",      "qwen3.8-max"),
]

proc runTests*() =
  suite "descriptor factory":

    test "providerEndpointFor returns the descriptor base URL for every provider":
      for (id, expected) in EndpointCases:
        check providerEndpointFor(id) == expected

    test "providerEndpointFor resolves aliases canonically":
      check providerEndpointFor("opencode") == providerEndpointFor("opencode-go")
      check providerEndpointFor("opencode") ==
        "https://opencode.ai/zen/go/v1/chat/completions"
      check providerEndpointFor("opencode-zen") == providerEndpointFor("zen")
      check providerEndpointFor("opencode-zen") ==
        "https://opencode.ai/zen/v1/chat/completions"

    test "providerEndpointFor falls back to zai-coding for unknown ids":
      check providerEndpointFor("does-not-exist") ==
        providerEndpointFor("zai-coding")
      check providerEndpointFor("") == providerEndpointFor("zai-coding")

    test "providerDefaultModelFor returns the descriptor default model":
      for (id, expected) in DefaultModelCases:
        check providerDefaultModelFor(id) == expected

    test "providerDefaultModelFor falls back to zai-coding for unknown ids":
      check providerDefaultModelFor("") == "glm-4.7"
      check providerDefaultModelFor("does-not-exist") ==
        providerDefaultModelFor("zai-coding")

    test "factory stays in sync with the descriptor table":
      for descriptor in providerDescriptors():
        check providerEndpointFor(descriptor.id) == descriptor.baseUrl
        check providerDefaultModelFor(descriptor.id) == descriptor.defaultModel
        for alias in descriptor.aliases:
          check providerEndpointFor(alias) == descriptor.baseUrl
          check providerDefaultModelFor(alias) == descriptor.defaultModel

    test "providerEndpointFor consumes the baseUrlEnv value when it is set":
      ## `NVIDIA_BASE_URL=http://localhost:8000/v1` (as documented for local NIM)
      ## must resolve to the chat/completions path; an already-complete endpoint
      ## is used as-is.
      check providerEndpointFor("nvidia", "http://localhost:8000/v1/") ==
            "http://localhost:8000/v1/chat/completions"
      check providerEndpointFor("nvidia", "http://localhost:8000/v1/chat/completions") ==
            "http://localhost:8000/v1/chat/completions"

      check providerEndpointFor("alibaba", "https://dashscope.example/v1") ==
            "https://dashscope.example/v1/chat/completions"

    test "every chat-completions descriptor has its own streaming branch":
      ## Deleting the `of "nvidia"` (or `of "alibaba"`) branch makes the bundle
      ## fall through to Zhipu, whose streamFn is nil. zai/zai-coding and minimax
      ## are excluded on purpose: their runtime branches chain to non-streaming
      ## adapters.
      for descriptor in providerDescriptors():
        if descriptor.transport == ptOpenAiChat and
           descriptor.id notin ["zai", "zai-coding", "minimax"]:
          let bundle = buildProviderBundle(
            ProviderSpec(providerName: descriptor.id, apiKey: "test-key", sessionId: "test-session"))
          check bundle.completeFn != nil
          check bundle.streamFn != nil
    test "the opencode gateways send the session header from the spec":
      ## Without `x-opencode-session` the gateway answers 400 MissingSessionID
      ## in under a second — the route never reaches a model and the turn falls
      ## through to another provider. The id itself is resolved by the app
      ## layer (`opencodeGatewaySession`), never from the credential, so the
      ## builder carries it from the spec.
      for id in ["opencode-go", "zen"]:
        var cap = Capture()
        let bundle = buildProviderBundle(
          ProviderSpec(providerName: id, apiKey: "key-a", sessionId: "sess-42"),
          http = recordingPort(cap))
        require bundle.completeFn(CompletionRequest()).isOk
        check cap.url == descriptorOr(id).baseUrl
        check headerValue(cap.headers, OpenCodeSessionHeader) == "sess-42"
        check headerValue(cap.headers, "User-Agent").startsWith("donkey/")
        check headerValue(cap.headers, "Authorization") == "Bearer key-a"
        let streamed = bundle.streamFn(CompletionRequest(), proc(tok: string) {.gcsafe.} = discard)
        require streamed.isOk
        check streamed.get().text == "ok"
        check parseJson(cap.body)["stream"].getBool
        check headerValue(cap.headers, OpenCodeSessionHeader) == "sess-42"
        check headerValue(cap.headers, "User-Agent").startsWith("donkey/")

      ## Missing identity must be a local explicit error; the fake returns
      ## success for every HTTP call, so this also proves no request was sent.
      for id in ["opencode-go", "zen"]:
        var empty = Capture()
        let withoutId = buildProviderBundle(
          ProviderSpec(providerName: id, apiKey: "key-a"),
          http = recordingPort(empty))
        let completed = withoutId.completeFn(CompletionRequest())
        require completed.isErr
        check completed.error.contains("session identity unavailable")
        let streamed = withoutId.streamFn(CompletionRequest(), proc(tok: string) {.gcsafe.} = discard)
        require streamed.isErr
        check empty.url.len == 0
        check empty.headers.len == 0

    test "opencode models reach the wire without the vendor prefix":
      var cap = Capture()
      let bundle = buildProviderBundle(
        ProviderSpec(providerName: "opencode-go",
                     modelName: "opencode/deepseek-4.1-flash",
                     apiKey: "k", sessionId: "sess-42"),
        http = recordingPort(cap))
      require bundle.completeFn(CompletionRequest()).isOk
      check parseJson(cap.body)["model"].getStr == "deepseek-4.1-flash"

    test "a cleartext remote override is ignored, not used":
      check providerEndpointFor("nvidia", "http://evil.example/v1") == descriptorOr("nvidia").baseUrl
      check providerEndpointFor("nvidia", "http://127.0.0.1:8000/v1/").startsWith("http://127.0.0.1:8000/v1")
      check providerEndpointFor("nvidia", "https://nim.example/v1/") ==
        "https://nim.example/v1/chat/completions"

    test "every compat bundle posts to its own descriptor endpoint":
      ## The injected port makes the builder's branch choice black-box: a bundle
      ## wired to another provider's profile posts to that other endpoint.
      for id in ["nvidia", "alibaba", "fireworks"]:
        var cap = Capture()
        let bundle = buildProviderBundle(
          ProviderSpec(providerName: id, apiKey: "key-" & id),
          http = recordingPort(cap))
        let res = bundle.completeFn(CompletionRequest())
        require res.isOk
        check cap.url == providerEndpointFor(id)
        check cap.url == descriptorOr(id).baseUrl
        check headerValue(cap.headers, "Authorization") == "Bearer key-" & id
        check cap.body.len > 0

    test "the spec's base URL reaches the request of a compat bundle":
      ## `baseUrl` is read on the loop and travels in the spec, so the bundle
      ## built on a worker uses it without reading the environment.
      var cap = Capture()
      let bundle = buildProviderBundle(
        ProviderSpec(providerName: "nvidia", apiKey: "k",
                     baseUrl: "https://nim.example/v1/"),
        http = recordingPort(cap))
      require bundle.completeFn(CompletionRequest()).isOk
      check cap.url == "https://nim.example/v1/chat/completions"

    test "a userinfo override is ignored, not sent over cleartext":
      ## `localhost:pass@remote.example` hides the real host in the userinfo.
      check providerEndpointFor("nvidia", "http://localhost:pass@remote.example/v1") == descriptorOr("nvidia").baseUrl

    test "a userinfo override is rejected for https too":
      check providerEndpointFor("nvidia", "https://api.nvidia.com@evil.example/v1") == descriptorOr("nvidia").baseUrl

    test "an @ inside the query does not look like userinfo":
      ## The authority is `gateway.example`: the override is accepted (whatever
      ## the resulting URL shape), not silently replaced by the hosted endpoint.
      check providerEndpointFor("nvidia", "https://gateway.example/v1?key=a@b") != descriptorOr("nvidia").baseUrl

when isMainModule:
  runTests()
