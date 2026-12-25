## profile_gateways.nim — compat profiles for the OpenAI-compatible
## gateways: SubQ, MartLLM, FreeAI and the OpenCode pair (go and zen).
##
## Data only: the endpoint comes from the descriptor row, the wire quirks are
## the OpenAI defaults, and the transport is
## `adapters/provider/compat_adapter.nim`.
##
## Pure: no I/O, no network.

import ../../core/app_meta
import ./compat
import ./descriptors
import ./openai_pure

func subqCompatProfileAt*(endpoint: string): CompatProfile =
  ## SubQ at an explicit endpoint (tests, a proxy). Text and image input,
  ## tool calls; nothing provider specific has been measured yet.
  CompatProfile(
    id: "subq",
    endpoint: endpoint,
    supportsImages: true,
    quirks: defaultOpenAiQuirks(),
  )

func subqCompatProfile*(): CompatProfile =
  ## Zero-arg, so it matches `CompatProfileFn`; the endpoint is the
  ## descriptor's.
  subqCompatProfileAt(descriptorOr("subq").baseUrl)

func martllmCompatProfileAt*(endpoint: string): CompatProfile =
  ## MartLLM is an OpenAI-compatible marketplace: one wire for every model.
  CompatProfile(
    id: "martllm",
    endpoint: endpoint,
    supportsImages: true,
    quirks: defaultOpenAiQuirks(),
  )

func martllmCompatProfile*(): CompatProfile =
  martllmCompatProfileAt(descriptorOr("martllm").baseUrl)

func freeaiCompatProfileAt*(endpoint: string): CompatProfile =
  ## FreeAI is an OpenAI-compatible coding service.
  CompatProfile(
    id: "freeai",
    endpoint: endpoint,
    supportsImages: true,
    quirks: defaultOpenAiQuirks(),
  )

func freeaiCompatProfile*(): CompatProfile =
  freeaiCompatProfileAt(descriptorOr("freeai").baseUrl)

# ── OpenCode (go and zen) ─────────────────────────────────────────────────────

const OpenCodeSessionHeader* = "x-opencode-session"
  ## The opencode.ai gateway rejects a chat request that does not carry this
  ## header — `400 MissingSessionID`, "cannot be routed efficiently", in well
  ## under a second — so every request must send it. The value is what the
  ## gateway routes and caches against, so it has to stay stable between
  ## requests instead of being regenerated per call. It is *not* a credential
  ## and must not be derived from one (see `opencodeCompatProfileAt`).

func opencodeCompatProfileAt*(profileId, endpoint: string;
                              sessionId: string): CompatProfile =
  ## Both OpenCode gateways speak plain OpenAI chat/completions; the session
  ## header and a client User-Agent are the deviations. Text and image input, tool calls.
  ##
  ## `sessionId` is an opaque conversation id supplied by the caller. It is
  ## deliberately not a function of the API key: a digest of the credential
  ## would be a stable fingerprint an observer could verify guesses against,
  ## and rotating the key would silently change the route. The transport learns
  ## the value once and reuses it.
  result = CompatProfile(
    id: profileId,
    endpoint: endpoint,
    supportsImages: true,
    quirks: defaultOpenAiQuirks(),
  )
  result.extraHeaders.add(("User-Agent", AppSlug & "/" & AppVersion))
  if sessionId.len > 0:
    result.extraHeaders.add((OpenCodeSessionHeader, sessionId))

func opencodeGoCompatProfileAt*(endpoint: string;
                                sessionId: string): CompatProfile =
  ## OpenCode Go at an explicit endpoint (tests, a proxy).
  opencodeCompatProfileAt("opencode-go", endpoint, sessionId)

func zenCompatProfileAt*(endpoint: string; sessionId: string): CompatProfile =
  ## OpenCode Zen at an explicit endpoint (tests, a proxy).
  opencodeCompatProfileAt("zen", endpoint, sessionId)

## No zero-arg `opencodeGoCompatProfile()`/`zenCompatProfile()` here on
## purpose: without the session id the gateway rejects every request, so the
## only way to build these profiles is the `*At` form that carries it.
