## EmbeddingPort — concept for text embedding adapters.
##
## Returns a dense float32 vector suitable for pgvector storage.
## Dimension depends on the model (qwen3-embedding: 4096).

import ../core/pipeops

type
  EmbedFn* = proc(text: string): seq[float32] {.gcsafe.}
  ## Um vetor por texto, na mesma ordem. Lista menor que a entrada (ou vazia)
  ## significa falha do lote: quem chama cai p'ra uma chamada por texto.
  EmbedBatchFn* = proc(texts: seq[string]): seq[seq[float32]] {.gcsafe.}
  ## Closure form — same pattern as CompleteFn. Embeddings never fail
  ## in the interface (caller receives empty slice on error).

  EmbeddingPort* = concept e
    e.embed(string) is seq[float32]
