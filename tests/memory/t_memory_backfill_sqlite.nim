## Backfill: o que já está no grafo vira registro de texto (RFC 0003, E1→E2).
##
## Sem ele o ledger nasce vazio e as memórias antigas ficam só no índice — e
## a Etapa 2 (texto como fonte) começaria mentindo.

when defined(withSqlite):
  import std/[os, strutils, unittest]
  import donkey/core/pipeops
  import donkey/core/types
  import donkey/adapters/filesystem/fs_adapter
  import donkey/adapters/memory/magma_memory_adapter
  import donkey/adapters/memory/memory_ledger
  import donkey/domain/memory/provenance_pure

  proc fakeEmbedFn(text: string): seq[float32] {.gcsafe.} =
    result = @[0.0'f32, 0.0'f32, 0.0'f32, 0.0'f32]

  suite "backfill do grafo para o ledger":
    let dbPath = getTempDir() / "donkey_backfill_sqlite.db"
    let ledger = getTempDir() / "donkey_backfill_records.jsonl"
    let fs = newFsAdapter()

    setup:
      for p in [dbPath, ledger]:
        if fileExists(p): removeFile(p)

    teardown:
      for p in [dbPath, ledger]:
        if fileExists(p): removeFile(p)

    test "exporta as memórias existentes com origem e ordem":
      let a = newSqliteMagmaMemoryAdapter(dbPath, fakeEmbedFn)
      let uid = UserId("u-backfill")
      a.appendMemory(uid, "primeira memoria", turnOrigin("s1"))
      a.appendMemory(uid, "segunda memoria")
      a.appendMemory(uid, "terceira memoria", turnOrigin("s1"))

      let exported = exportMemoriesToLedger(a.graph, $uid, ledger, fs)
      check exported.isOk
      check exported.get() == 3
      check verifyMemoryChain(fs, ledger).get() == 3

      let content = readFile(ledger)
      check content.contains("primeira memoria")
      check content.contains("turn:s1")
      ## cronológico: a primeira memória escrita é o registro 1
      check content.contains("\"seq\":1")
      check content.contains("\"seq\":3")
      let first = content.splitLines()[0]
      check first.contains("primeira memoria")
      check first.contains("\"seq\":1")

    test "rodar de novo não duplica":
      let a = newSqliteMagmaMemoryAdapter(dbPath, fakeEmbedFn)
      let uid = UserId("u-backfill2")
      a.appendMemory(uid, "unica memoria")
      check exportMemoriesToLedger(a.graph, $uid, ledger, fs).get() == 1
      check exportMemoriesToLedger(a.graph, $uid, ledger, fs).get() == 0
      check verifyMemoryChain(fs, ledger).get() == 1

    test "memória acrescentada depois entra na próxima execução":
      let a = newSqliteMagmaMemoryAdapter(dbPath, fakeEmbedFn)
      let uid = UserId("u-backfill3")
      a.appendMemory(uid, "antes")
      discard exportMemoriesToLedger(a.graph, $uid, ledger, fs)
      a.appendMemory(uid, "depois")
      check exportMemoriesToLedger(a.graph, $uid, ledger, fs).get() == 1
      check verifyMemoryChain(fs, ledger).get() == 2
      check readFile(ledger).contains("depois")
