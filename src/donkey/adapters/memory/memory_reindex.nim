## Reindexação: o grafo é reconstruído do texto (RFC 0003, Etapa 2).
##
## O ledger é a fonte; o índice é descartável. Reindexar apaga os nós de
## memória do usuário e os recria na ordem do registro, com id determinístico
## (`mem:<uuid>:<seq>`) e aresta temporal entre consecutivos. Rodar de novo
## devolve o mesmo resultado: não há duplicata porque não há id aleatório.
##
## As embeddings são o único custo: cada memória é re-embeddada. `dryRun`
## conta sem tocar no grafo.

import std/strutils
import ../../core/pipeops
import ../../ports/fs
import ../../ports/embedding
import ../../ports/multigraph_store
import ../../domain/memory/memory_record_pure
import ../../domain/memory/provenance_pure

const MemoryNodeType = "memory"

type ReindexReport* = object
  records*: int   ## registros no ledger
  deleted*: int   ## nós de memória apagados do índice
  written*: int   ## nós escritos agora

func memoryNodeId*(userId: string; seq: int64): string =
  ## Determinístico: o mesmo registro sempre cai no mesmo nó.
  "mem:" & userId & ":" & $seq

proc readLedger(fs: FsRuntimePort; path: string): Result[seq[MemoryRecord], string] =
  if fs.entryKind(path) != fekFile:
    return err("no memory ledger at " & path)
  let content = ? fs.readFile(path)
  var records: seq[MemoryRecord]
  for line in content.splitLines():
    if line.strip().len == 0:
      continue
    let rec = ? decodeMemoryRecord(line)
    records.add rec
  ok(records)

proc reindexFromLedger*(graph: MultigraphStorePort; embedFn: EmbedFn;
                        userId: string; path: string; fs: FsRuntimePort;
                        dryRun = false; embedBatch: EmbedBatchFn = nil;
                        batchSize = 64): Result[ReindexReport, string] =
  ## Lê o ledger **inteiro** antes de tocar no grafo: um registro ilegível
  ## falha a reindexação com o índice intacto, em vez de deixar metade dele.
  let records = ? readLedger(fs, path)
  var report = ReindexReport(records: records.len)
  if dryRun:
    return ok(report)
  let existing = ? graph.listNodesLimited(userId, MemoryNodeType, 100_000, 1)
  for node in existing:
    if graph.deleteNode(node.id):
      inc report.deleted
  ## Embeddings em bloco: 104 memórias custavam 104 chamadas (11m27s em
  ## produção). O lote é por tamanho fixo, e cada bloco que volte com menos
  ## vetores que textos cai p'ra uma chamada por texto — nunca se grava vetor
  ## trocado.
  var vectors: seq[seq[float32]] = @[]
  if embedBatch != nil and batchSize > 0:
    var i = 0
    while i < records.len:
      let chunk = records[i ..< min(i + batchSize, records.len)]
      var texts: seq[string] = @[]
      for rec in chunk:
        texts.add rec.text
      let got = embedBatch(texts)
      if got.len == texts.len:
        for v in got: vectors.add v
      else:
        for t in texts: vectors.add embedFn(t)
      i += chunk.len
  else:
    for rec in records:
      vectors.add embedFn(rec.text)
  var prevId = ""
  for idx, rec in records:
    let nodeId = memoryNodeId(userId, rec.seq)
    let node = MagmaNode(
      id: nodeId,
      userId: userId,
      nodeType: MemoryNodeType,
      content: rec.text,
      embedding: vectors[idx],
      timestamp: rec.tsMs div 1000,
      meta: originToMeta(
        if rec.origin.strip().len == 0: MemoryOrigin(source: msLegacy)
        else: parseOriginLabel(rec.origin)),
    )
    ? graph.upsertNode(node)
    if prevId.len > 0:
      graph.linkTemporal(prevId, nodeId)
    prevId = nodeId
    inc report.written
  ok(report)


proc pruneEntities*(graph: MultigraphStorePort; userId: string;
                    dryRun = false): Result[int, string] =
  ## Apaga os nós de entidade do usuário. Nada no código atual os cria (a
  ## extração por padrões de frase saiu) nem os lê: o recall e o contexto
  ## filtram `memory`. São fósseis do índice antigo, e ficam órfãos depois de
  ## um reindex, porque as arestas que os ligavam morreram com os ids velhos.
  let nodes = ? graph.listNodesLimited(userId, "entity", 100_000, 1)
  if dryRun:
    return ok(nodes.len)
  var deleted = 0
  for node in nodes:
    if graph.deleteNode(node.id):
      inc deleted
  ok(deleted)
