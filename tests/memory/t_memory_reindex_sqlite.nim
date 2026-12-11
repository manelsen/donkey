## Reindexação: o grafo é reconstruído do texto (RFC 0003, Etapa 2).
##
## A invariante I1: apagar e reindexar devolve o mesmo recall. E rodar de novo
## não duplica — o id é determinístico (`mem:<uuid>:<seq>`).

when defined(withSqlite):
  import std/[os, strutils, unittest]
  import donkey/core/pipeops
  import donkey/core/types
  import donkey/adapters/filesystem/fs_adapter
  import donkey/adapters/memory/magma_memory_adapter
  import donkey/adapters/memory/memory_ledger
  import donkey/adapters/memory/memory_reindex
  import donkey/ports/multigraph_store
  import donkey/domain/memory/provenance_pure

  proc fakeEmbedFn(text: string): seq[float32] {.gcsafe.} =
    result = @[1.0'f32, 0.0'f32, 0.0'f32, 0.0'f32]

  suite "reindexação do ledger para o grafo":
    let dbPath = getTempDir() / "donkey_reindex.db"
    let ledger = getTempDir() / "donkey_reindex.jsonl"
    let fs = newFsAdapter()

    setup:
      for p in [dbPath, ledger]:
        if fileExists(p): removeFile(p)

    teardown:
      for p in [dbPath, ledger]:
        if fileExists(p): removeFile(p)

    proc seedLedger(): void =
      discard appendMemoryRecord(fs, ledger, 1_000, "turn:s1", "primeira")
      discard appendMemoryRecord(fs, ledger, 2_000, "turn:s1", "segunda")
      discard appendMemoryRecord(fs, ledger, 3_000, "review", "terceira")

    test "reindexa do zero: três memórias, ids determinísticos":
      seedLedger()
      let a = newSqliteMagmaMemoryAdapter(dbPath, fakeEmbedFn)
      let uid = UserId("u-reindex")
      let r = reindexFromLedger(a.graph, fakeEmbedFn, $uid, ledger, fs)
      check r.isOk
      check r.get().deleted == 0
      check r.get().written == 3
      let nodes = a.graph.listNodesLimited($uid, "memory", 10, 1024).get()
      check nodes.len == 3
      for n in nodes:
        check n.id.startsWith("mem:u-reindex:")
      let ctx = a.loadContext(uid)
      check ctx.memoryMd.contains("primeira")
      check ctx.memoryMd.contains("terceira")

    test "rodar de novo não duplica e devolve o mesmo contexto":
      seedLedger()
      let a = newSqliteMagmaMemoryAdapter(dbPath, fakeEmbedFn)
      let uid = UserId("u-idem")
      discard reindexFromLedger(a.graph, fakeEmbedFn, $uid, ledger, fs)
      let before = a.loadContext(uid).memoryMd
      let again = reindexFromLedger(a.graph, fakeEmbedFn, $uid, ledger, fs)
      check again.get().deleted == 3
      check again.get().written == 3
      check a.graph.listNodesLimited($uid, "memory", 10, 1024).get().len == 3
      check a.loadContext(uid).memoryMd == before

    test "I1: apagar o índice e reindexar devolve o mesmo recall":
      seedLedger()
      let a = newSqliteMagmaMemoryAdapter(dbPath, fakeEmbedFn)
      let uid = UserId("u-i1")
      discard reindexFromLedger(a.graph, fakeEmbedFn, $uid, ledger, fs)
      let antes = a.loadContext(uid).memoryMd
      ## apaga o índice inteiro
      for n in a.graph.listNodesLimited($uid, "memory", 100, 1).get():
        check a.graph.deleteNode(n.id)
      check a.loadContext(uid).memoryMd == ""
      discard reindexFromLedger(a.graph, fakeEmbedFn, $uid, ledger, fs)
      check a.loadContext(uid).memoryMd == antes

    test "dry-run não toca no grafo e conta o que faria":
      seedLedger()
      let a = newSqliteMagmaMemoryAdapter(dbPath, fakeEmbedFn)
      let uid = UserId("u-dry")
      let dry = reindexFromLedger(a.graph, fakeEmbedFn, $uid, ledger, fs, dryRun = true)
      check dry.get().records == 3
      check dry.get().written == 0
      check a.graph.listNodesLimited($uid, "memory", 10, 1024).get().len == 0

    test "poda os nós de entidade sem tocar nas memórias":
      seedLedger()
      let a = newSqliteMagmaMemoryAdapter(dbPath, fakeEmbedFn)
      let uid = UserId("u-prune")
      discard reindexFromLedger(a.graph, fakeEmbedFn, $uid, ledger, fs)
      for i in 0 ..< 2:
        check a.graph.insertNode(MagmaNode(id: "ent:" & $i, userId: $uid,
                                           nodeType: "entity", content: "x"))
      check a.graph.listNodesLimited($uid, "entity", 10, 1).get().len == 2
      check pruneEntities(a.graph, $uid, dryRun = true).get() == 2
      check a.graph.listNodesLimited($uid, "entity", 10, 1).get().len == 2
      check pruneEntities(a.graph, $uid).get() == 2
      check a.graph.listNodesLimited($uid, "entity", 10, 1).get().len == 0
      check a.graph.listNodesLimited($uid, "memory", 10, 1).get().len == 3

    test "registro sem origem vira legacy no índice, não vazio":
      ## As 28 memórias de antes do provenance têm `origin: ""`. No índice
      ## elas ficam marcadas: "sem origem" e "não sei de onde veio" deixam de
      ## ser a mesma coisa que um meta {}.
      seedLedger()
      discard appendMemoryRecord(fs, ledger, 4_000, "", "sem origem")
      let a = newSqliteMagmaMemoryAdapter(dbPath, fakeEmbedFn)
      let uid = UserId("u-legacy")
      discard reindexFromLedger(a.graph, fakeEmbedFn, $uid, ledger, fs)
      let nodes = a.graph.listNodesLimited($uid, "memory", 10, 1024).get()
      var legacy = 0
      var tagged = 0
      for n in nodes:
        let origin = originFromMeta(n.meta)
        if origin.source == msLegacy: inc legacy
        elif origin.source == msTurn: inc tagged
      check legacy == 1
      check tagged == 2

    test "embeddings em lote: uma chamada por bloco, ordem preservada":
      ## 104 memórias custavam 104 chamadas (11m27s em produção). Em lote de
      ## 64 são duas — o custo passa a ser proporcional ao número de blocos.
      seedLedger()
      let a = newSqliteMagmaMemoryAdapter(dbPath, fakeEmbedFn)
      let uid = UserId("u-batch")
      type Counter = ref object
        calls: int
        sizes: seq[int]
      let c = Counter()
      let batch = proc(texts: seq[string]): seq[seq[float32]] {.gcsafe.} =
        {.cast(gcsafe).}:
          inc c.calls
          c.sizes.add texts.len
        for t in texts:
          result.add @[float32(t.len), 0.0'f32, 0.0'f32, 0.0'f32]
      discard reindexFromLedger(a.graph, fakeEmbedFn, $uid, ledger, fs,
                                embedBatch = batch, batchSize = 2)
      check c.calls == 2                 ## 3 registros em blocos de 2
      check c.sizes == @[2, 1]

    test "lote que falha cai p'ra uma chamada por texto":
      seedLedger()
      let a = newSqliteMagmaMemoryAdapter(dbPath, fakeEmbedFn)
      let uid = UserId("u-batch-fail")
      ## devolve menos vetores que textos: o reindex não pode gravar lixo
      let broken = proc(texts: seq[string]): seq[seq[float32]] {.gcsafe.} = @[]
      let r = reindexFromLedger(a.graph, fakeEmbedFn, $uid, ledger, fs,
                                embedBatch = broken, batchSize = 8)
      check r.isOk
      check r.get().written == 3
      check a.graph.listNodesLimited($uid, "memory", 10, 1024).get().len == 3

    test "ledger ilegível não toca no grafo":
      let a = newSqliteMagmaMemoryAdapter(dbPath, fakeEmbedFn)
      writeFile(ledger, "{quebrado\n")
      let r = reindexFromLedger(a.graph, fakeEmbedFn, "u-bad", ledger, fs)
      check r.isErr
