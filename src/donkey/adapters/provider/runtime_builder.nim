## Concrete provider runtime builder for session bootstrap wiring.
##
## Identity comes from the descriptor table: endpoint, default model and
## aliases. Only deviations that are not endpoints stay here: the zai/zai-coding
## Anthropic fallback, Zen's multi-protocol routing, the Groq/OpenCode/Zen
## provider labels, and the model prefix those gateways accept.

import std/[net, options, os, strutils]
import ../../domain/message
import ../../domain/providers/compat
import ../../domain/providers/descriptors
import ../../domain/providers/profile_nvidia
import ../../domain/providers/profile_alibaba
import ../../domain/providers/profile_fireworks
import ../../domain/providers/profile_mistral
import ../../domain/providers/profile_gateways
import ../../domain/providers/profile_azure
import ./bedrock
import ../../core/pipeops
import ../../ports/http
import ../../ports/provider
import zhipu
import openrouter
import anthropic
import gemini
import minimax
import ollama
import openai
import deepseek
import compat_adapter

func chatCompletionsEndpoint(base: string): string =
  ## `NVIDIA_BASE_URL=http://localhost:8000/v1` → `.../v1/chat/completions`.
  ## An already-complete endpoint is left alone.
  var value = base.strip
  while value.endsWith("/"):
    value.setLen(value.len - 1)
  if value.endsWith("/chat/completions"): value
  else: value & "/chat/completions"

func overrideEndpointSafe(url: string): bool =
  ## A `baseUrlEnv` override carries the provider key on every call: plain
  ## http is only acceptable on loopback (local NIM), never to a remote host.
  ## Userinfo is rejected for both schemes: `https://api.nvidia.com@evil/v1`
  ## would otherwise pass the https shortcut and send the key to `evil`.
  let lower = url.strip().toLowerAscii()
  let schemeEnd = lower.find("://")
  if schemeEnd <= 0:
    return false
  var authority = lower[schemeEnd + 3 .. ^1]
  ## RFC 3986: the authority ends at the first `/`, `?` or `#`. Cutting only at
  ## `/` dragged a query into the authority, and an `@` there rejected a
  ## legitimate override.
  var endIdx = authority.len
  for delim in ['/', '?', '#']:
    let at = authority.find(delim)
    if at >= 0 and at < endIdx:
      endIdx = at
  authority = authority[0 ..< endIdx]
  if '@' in authority:
    return false
  if lower.startsWith("https://"):
    return true
  if not lower.startsWith("http://"):
    return false
  var host = authority
  let colon = host.rfind(':')
  if colon >= 0: host = host[0 ..< colon]
  host = host.strip(chars = {'[', ']'})
  if host == "localhost":
    return true
  try:
    let ip = parseIpAddress(host)
    if ip.family == IPv4:
      return ip.address_v4[0] == 127'u8
    $ip == "::1"
  except ValueError:
    false


proc providerEndpointFor*(id: string; baseUrl = ""): string {.gcsafe.} =
  ## Wire URL for a provider. `baseUrl`, the value of the descriptor's
  ## `baseUrlEnv` (docs: `NVIDIA_BASE_URL`, `DASHSCOPE_BASE_URL`) carried in
  ## the spec, wins over the table when the descriptor has one; unknown ids
  ## fall back to zai-coding, matching `buildProviderSpec`.
  let descriptor = descriptorOr(id)
  let override =
    if descriptor.baseUrlEnv.len > 0: baseUrl.strip()
    else: ""
  if override.len == 0 or not overrideEndpointSafe(override):
    ## An unsafe override is ignored rather than used: falling back to the
    ## provider's real endpoint is the safe failure, and the key never travels
    ## over cleartext to a remote host.
    return descriptor.baseUrl
  case descriptor.transport
  of ptOpenAiChat: chatCompletionsEndpoint(override)
  else: override

func providerDefaultModelFor*(id: string): string =
  ## Default model id for a provider, from the descriptor table.
  descriptorOr(id).defaultModel

proc makeFn*[A](a: A): CompleteFn =
  ## The adapter's `complete` as a `CompleteFn`: anything it raises becomes
  ## an `err` here, so no caller of the function needs a handler.
  result = proc(req: CompletionRequest): Result[CompletionResponse, string]
               {.gcsafe, raises: [].} =
    try: a.complete(req)
    except Exception as e: err(e.msg)  ## effect boundary: callee raises are unannotated

proc fallbackOnError*(primary: CompleteFn; fallback: CompleteFn): CompleteFn =
  result = proc(req: CompletionRequest): Result[CompletionResponse, string]
               {.gcsafe, raises: [].} =
    let primaryResp = primary(req)
    if primaryResp.isOk or fallback == nil:
      return primaryResp
    fallback(req)

func stripProviderPrefix(model: string): string =
  if model.startsWith("opencode/"): model["opencode/".len .. ^1]
  elif model.startsWith("opencode-go/"): model["opencode-go/".len .. ^1]
  elif model.startsWith("zen/"): model["zen/".len .. ^1]
  elif model.startsWith("opencode-zen/"): model["opencode-zen/".len .. ^1]
  else: model

# ── Compat profiles ───────────────────────────────────────────────────────────
# The endpoint comes from the spec (`baseUrl`), so the bundle built on the
# worker never reads the environment.

proc nvidiaProfileAt(endpoint: string): CompatProfileFn =
  result = proc(): CompatProfile {.gcsafe.} = nvidiaCompatProfileAt(endpoint)

proc alibabaProfileAt(endpoint, model: string): CompatProfileFn =
  ## Per model: preserve_thinking depends on it (profile_alibaba).
  result = proc(): CompatProfile {.gcsafe.} = alibabaCompatProfileFor(endpoint, model)

proc mistralProfileAt(endpoint: string): CompatProfileFn =
  result = proc(): CompatProfile {.gcsafe.} = mistralCompatProfileAt(endpoint)

proc subqProfileAt(endpoint: string): CompatProfileFn =
  result = proc(): CompatProfile {.gcsafe.} = subqCompatProfileAt(endpoint)

proc martllmProfileAt(endpoint: string): CompatProfileFn =
  result = proc(): CompatProfile {.gcsafe.} = martllmCompatProfileAt(endpoint)

proc freeaiProfileAt(endpoint: string): CompatProfileFn =
  result = proc(): CompatProfile {.gcsafe.} = freeaiCompatProfileAt(endpoint)

proc opencodeGoProfileAt(endpoint, sessionId: string): CompatProfileFn =
  result = proc(): CompatProfile {.gcsafe.} =
    opencodeGoCompatProfileAt(endpoint, sessionId)

proc zenProfileAt(endpoint, sessionId: string): CompatProfileFn =
  result = proc(): CompatProfile {.gcsafe.} =
    zenCompatProfileAt(endpoint, sessionId)

proc azureProfileAt(endpoint: string): CompatProfileFn =
  result = proc(): CompatProfile {.gcsafe.} = azureCompatProfileAt(endpoint)

proc failingBundle(reason: string): ProviderBundle =
  ## A provider that cannot be called (configuration missing): every call
  ## says why, and nothing is sent.
  let fail = proc(req: CompletionRequest): Result[CompletionResponse, string] {.gcsafe.} =
    err(reason)
  ProviderBundle(
    completeFn: fail,
    streamFn: proc(req: CompletionRequest; onToken: proc(tok: string) {.gcsafe.}
                  ): Result[CompletionResponse, string] {.gcsafe.} =
      err(reason))

proc fireworksProfileForModel(model: string): CompatProfileFn =
  ## The off switch is per model, so the profile is built for the model the
  ## bundle will send instead of for the default one. A closure: the model is
  ## captured, and only the resulting proc pointer crosses into the adapter.
  result = proc(): CompatProfile {.gcsafe.} =
    fireworksCompatProfileAt(providerEndpointFor("fireworks"),
                             fireworksReasoningOffExtrasFor(model))

proc missingOpenCodeSession(): ProviderBundle =
  const message = "OpenCode session identity unavailable; request not sent"
  ProviderBundle(
    completeFn: proc(req: CompletionRequest): Result[CompletionResponse, string]
        {.gcsafe, raises: [].} = err(message),
    streamFn: proc(req: CompletionRequest; onToken: proc(tok: string) {.gcsafe.}):
        Result[CompletionResponse, string] {.gcsafe.} = err(message))

proc buildProviderBundle*(spec: ProviderSpec; http: HttpRuntimePort
                         ): ProviderBundle {.gcsafe.} =
  ## `http` is forwarded only to the compat branches (NVIDIA, Alibaba,
  ## Fireworks). An empty port means production: those branches keep
  ## `newHttpClient`, while a test injects a fake port and observes the request
  ## the bundle actually sends instead of reading the builder source.
  let descriptor = descriptorOr(spec.providerName)
  let canonicalId =
    if providerDescriptor(spec.providerName).isSome: descriptor.id
    else: ""  # unknown provider: keep the zhipu-only fallback, no Anthropic retry
  case canonicalId
  of "openrouter":
    let adapter = newOpenRouterAdapter(spec.apiKey, model = spec.modelName)
    ProviderBundle(
      completeFn: makeFn(adapter),
      streamFn:   adapter.makeStreamFn(),
    )
  of "anthropic":
    let adapter = newAnthropicAdapter(spec.apiKey, model = spec.modelName)
    ProviderBundle(
      completeFn: makeFn(adapter),
      streamFn:   adapter.makeStreamFn(),
    )
  of "zai-anthropic":
    let adapter = newAnthropicAdapter(
      spec.apiKey,
      model = spec.modelName,
      baseUrl = providerEndpointFor("zai-anthropic"),
    )
    ProviderBundle(
      completeFn: makeFn(adapter),
      streamFn:   adapter.makeStreamFn(),
    )
  of "gemini":
    ProviderBundle(
      completeFn: makeFn(newGeminiAdapter(spec.apiKey, model = spec.modelName))
    )
  of "minimax":
    ProviderBundle(
      completeFn: makeFn(newMiniMaxAdapter(spec.apiKey, model = spec.modelName))
    )
  of "zai":
    let primary = makeFn(newZaiAdapter(spec.apiKey, model = spec.modelName))
    let compatible = makeFn(newAnthropicAdapter(
      spec.apiKey,
      model = spec.modelName,
      baseUrl = providerEndpointFor("zai-anthropic"),
    ))
    ProviderBundle(
      completeFn: fallbackOnError(primary, compatible)
    )
  of "zai-coding":
    let primary = makeFn(newZaiCodingAdapter(spec.apiKey, model = spec.modelName))
    let compatible = makeFn(newAnthropicAdapter(
      spec.apiKey,
      model = spec.modelName,
      baseUrl = providerEndpointFor("zai-anthropic"),
    ))
    ProviderBundle(
      completeFn: fallbackOnError(primary, compatible)
    )
  of "ollama":
    ## For Ollama, apiKey field is repurposed as baseUrl override.
    ## Empty → descriptor base URL (standard local Ollama).
    let adapter = newOllamaAdapter(
      model = spec.modelName,
      baseUrl = if spec.apiKey.len > 0: spec.apiKey
                else: providerEndpointFor("ollama"))
    ProviderBundle(
      completeFn: makeFn(adapter),
      streamFn:   adapter.makeStreamFn(),
    )
  of "openai":
    let adapter = newOpenAIAdapter(spec.apiKey, model = spec.modelName)
    ProviderBundle(
      completeFn: makeFn(adapter),
      streamFn:   adapter.makeStreamFn(),
    )
  of "deepseek":
    let adapter = newDeepSeekAdapter(spec.apiKey, model = spec.modelName)
    ProviderBundle(
      completeFn: makeFn(adapter),
      streamFn:   adapter.makeStreamFn(),
    )
  of "groq":
    let adapter = newOpenAIAdapter(
      spec.apiKey,
      model = if spec.modelName.len > 0: spec.modelName
              else: providerDefaultModelFor("groq"),
      endpoint = providerEndpointFor("groq"),
      providerName = "Groq",
    )
    ProviderBundle(
      completeFn: makeFn(adapter),
      streamFn:   adapter.makeStreamFn(),
    )
  of "opencode-go":
    if spec.sessionId.len == 0: return missingOpenCodeSession()
    let rawModel = if spec.modelName.len > 0: spec.modelName
                   else: providerDefaultModelFor("opencode-go")
    ## The gateway answers 400 MissingSessionID without `x-opencode-session`,
    ## so the header travels in the profile like every other deviation.
    let adapter = newCompatAdapter(
      spec.apiKey,
      model = stripProviderPrefix(rawModel),
      providerName = "OpenCode Go",
      profileFn = opencodeGoProfileAt(providerEndpointFor("opencode-go", spec.baseUrl),
                                      spec.sessionId),
      http = http,
    )
    ProviderBundle(
      completeFn: makeFn(adapter),
      streamFn:   adapter.makeStreamFn(),
    )
  of "zen":
    if spec.sessionId.len == 0: return missingOpenCodeSession()
    let rawModel = if spec.modelName.len > 0: spec.modelName
                   else: providerDefaultModelFor("zen")
    ## Same gateway family as OpenCode Go: it expects the session header too.
    let adapter = newCompatAdapter(
      spec.apiKey,
      model = stripProviderPrefix(rawModel),
      providerName = "OpenCode Zen",
      profileFn = zenProfileAt(providerEndpointFor("zen", spec.baseUrl),
                               spec.sessionId),
      http = http,
    )
    ProviderBundle(
      completeFn: makeFn(adapter),
      streamFn:   adapter.makeStreamFn(),
    )
  of "nvidia":
    ## NVIDIA NIM speaks the OpenAI dialect; everything provider-specific is
    ## data in `nvidiaCompatProfile`, so there is no NVIDIA adapter file.
    let adapter = newCompatAdapter(
      spec.apiKey,
      model = if spec.modelName.len > 0: spec.modelName
              else: providerDefaultModelFor("nvidia"),
      providerName = "NVIDIA",
      profileFn = nvidiaProfileAt(providerEndpointFor("nvidia", spec.baseUrl)),
      http = http,
    )
    ProviderBundle(
      completeFn: makeFn(adapter),
      streamFn:   adapter.makeStreamFn(),
    )
  of "alibaba":
    ## DashScope speaks the OpenAI dialect under `compatible-mode`; everything
    ## provider-specific is data in `alibabaCompatProfile`, so there is no
    ## Alibaba adapter file.
    let model = if spec.modelName.len > 0: spec.modelName
                else: providerDefaultModelFor("alibaba")
    let adapter = newCompatAdapter(
      spec.apiKey,
      model = model,
      providerName = "Alibaba",
      profileFn = alibabaProfileAt(providerEndpointFor("alibaba", spec.baseUrl), model),
      http = http,
    )
    ProviderBundle(
      completeFn: makeFn(adapter),
      streamFn:   adapter.makeStreamFn(),
    )
  of "azure":
    ## Azure OpenAI's v1 API through the compat adapter: the resource URL
    ## from AZURE_OPENAI_ENDPOINT (carried in the spec), the key in api-key,
    ## the model is the deployment name.
    let endpoint = azureChatEndpoint(spec.baseUrl)
    if endpoint.isErr:
      failingBundle(endpoint.error)
    else:
      let adapter = newCompatAdapter(
        spec.apiKey,
        model = if spec.modelName.len > 0: spec.modelName
                else: providerDefaultModelFor("azure"),
        providerName = "Azure OpenAI",
        profileFn = azureProfileAt(endpoint.get),
        http = http,
      )
      ProviderBundle(
        completeFn: makeFn(adapter),
        streamFn:   adapter.makeStreamFn(),
      )
  of "bedrock":
    ## Converse with a Bedrock API key or SigV4; ConverseStream for streaming.
    let adapter = newBedrockAdapter(
      model = if spec.modelName.len > 0: spec.modelName
              else: providerDefaultModelFor("bedrock"),
      baseUrl = spec.baseUrl,
      bearer = spec.apiKey,
      accessKeyId = spec.awsAccessKeyId,
      secretAccessKey = spec.awsSecretAccessKey,
      sessionToken = spec.awsSessionToken,
      http = http,
    )
    ProviderBundle(completeFn: makeFn(adapter), streamFn: adapter.makeStreamFn())
  of "mistral":
    ## Mistral speaks the OpenAI dialect strictly; the deviations are data in
    ## `mistralCompatProfile`, so there is no Mistral adapter file.
    let adapter = newCompatAdapter(
      spec.apiKey,
      model = if spec.modelName.len > 0: spec.modelName
              else: providerDefaultModelFor("mistral"),
      providerName = "Mistral",
      profileFn = mistralProfileAt(providerEndpointFor("mistral", spec.baseUrl)),
      http = http,
    )
    ProviderBundle(
      completeFn: makeFn(adapter),
      streamFn:   adapter.makeStreamFn(),
    )
  of "martllm", "mart":
    ## MartLLM is an OpenAI-compatible marketplace; the endpoint is the
    ## descriptor's.
    let adapter = newCompatAdapter(
      spec.apiKey,
      model = if spec.modelName.len > 0: spec.modelName
              else: providerDefaultModelFor("martllm"),
      providerName = "MartLLM",
      profileFn = martllmProfileAt(providerEndpointFor("martllm", spec.baseUrl)),
      http = http,
    )
    ProviderBundle(
      completeFn: makeFn(adapter),
      streamFn:   adapter.makeStreamFn(),
    )
  of "freeai", "free-ai":
    let adapter = newCompatAdapter(
      spec.apiKey,
      model = if spec.modelName.len > 0: spec.modelName
              else: providerDefaultModelFor("freeai"),
      providerName = "FreeAI",
      profileFn = freeaiProfileAt(providerEndpointFor("freeai", spec.baseUrl)),
      http = http,
    )
    ProviderBundle(
      completeFn: makeFn(adapter),
      streamFn:   adapter.makeStreamFn(),
    )
  of "subq":
    ## SubQ speaks the OpenAI dialect; the profile is data, so there is no
    ## SubQ adapter file.
    let adapter = newCompatAdapter(
      spec.apiKey,
      model = if spec.modelName.len > 0: spec.modelName
              else: providerDefaultModelFor("subq"),
      providerName = "SubQ",
      profileFn = subqProfileAt(providerEndpointFor("subq", spec.baseUrl)),
      http = http,
    )
    ProviderBundle(
      completeFn: makeFn(adapter),
      streamFn:   adapter.makeStreamFn(),
    )
  of "fireworks":
    ## Fireworks speaks the OpenAI dialect; the attribution headers and the
    ## `reasoning_effort: "none"` off-switch are data in
    ## `fireworksCompatProfile`, so there is no Fireworks adapter file. The
    ## switch is chosen by model: Muse Spark Open rejects "none".
    let model =
      if spec.modelName.len > 0: spec.modelName
      else: providerDefaultModelFor("fireworks")
    let adapter = newCompatAdapter(
      spec.apiKey,
      model = model,
      providerName = "Fireworks",
      profileFn = fireworksProfileForModel(model),
      http = http,
    )
    ProviderBundle(
      completeFn: makeFn(adapter),
      streamFn:   adapter.makeStreamFn(),
    )
  else:
    ProviderBundle(
      completeFn: makeFn(newZhipuAdapter(spec.apiKey, model = spec.modelName))
    )

proc buildProviderBundle*(spec: ProviderSpec): ProviderBundle {.gcsafe.} =
  ## The production entry point. Kept as a real one-argument overload (not a
  ## default parameter) so the proc still converts to `ProviderRuntimeBuilder`
  ## where the builder is passed as a value.
  buildProviderBundle(spec, HttpRuntimePort())
