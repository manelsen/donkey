## profile_gateways.nim — compat profiles for the OpenAI-compatible
## gateways that have no provider-specific deviations yet: SubQ, MartLLM and
## FreeAI.
##
## Data only: the endpoint comes from the descriptor row, the wire quirks are
## the OpenAI defaults, and the transport is
## `adapters/provider/compat_adapter.nim`.
##
## Pure: no I/O, no network.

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
