## O store append-only de memórias (RFC 0003, Etapa 1).
##
## Um registro por memória, com sequência monotônica e hash encadeado: o
## texto passa a ser uma fonte auditável, e o grafo pode ser reconstruído
## a partir dele (Etapa 2).

import std/[os, sequtils, strutils, tables, unittest]
import donkey/core/pipeops
import donkey/core/types
import donkey/adapters/filesystem/fs_adapter
import donkey/adapters/memory/md_file
import donkey/adapters/memory/memory_ledger
import donkey/domain/memory/provenance_pure
import donkey/domain/memory/recall_access_pure

proc runTests*() =
  let fs = newFsAdapter()
  let root = getTempDir() / ("donkey_ledger_" & $getCurrentProcessId())
  defer: removeDir(root)
  let path = ledgerPath(root)

  suite "ledger de memória":
    test "append encadeia sequência e hash":
      removeDir(root)
      let a = appendMemoryRecord(fs, path, 1000, "turn:s1", "primeira")
      check a.isOk
      check a.get().seq == 1
      check a.get().prevSha == ""
      let b = appendMemoryRecord(fs, path, 2000, "turn:s1", "segunda")
      check b.get().seq == 2
      check b.get().prevSha == a.get().sha
      let c = appendMemoryRecord(fs, path, 3000, "ingest:x", "terceira")
      check c.get().seq == 3
      check verifyMemoryChain(fs, path).get() == 3

    test "o arquivo tem uma linha por memória, legível":
      removeDir(root)
      discard appendMemoryRecord(fs, path, 1000, "turn:s1", "linha um")
      discard appendMemoryRecord(fs, path, 2000, "turn:s1", "linha dois")
      let lines = readFile(path).splitLines().filterIt(it.len > 0)
      check lines.len == 2
      check lines[0].contains("\"text\":\"linha um\"")
      check lines[1].contains("\"seq\":2")

    test "adulterar o texto quebra a cadeia":
      removeDir(root)
      discard appendMemoryRecord(fs, path, 1000, "turn:s1", "verdade")
      discard appendMemoryRecord(fs, path, 2000, "turn:s1", "também verdade")
      let original = readFile(path)
      writeFile(path, original.replace("verdade\"", "mentira\""))
      let v = verifyMemoryChain(fs, path)
      check v.isErr
      check v.error.contains("hash")

    test "apagar um registro no meio quebra a sequência":
      removeDir(root)
      discard appendMemoryRecord(fs, path, 1000, "turn:s1", "a")
      discard appendMemoryRecord(fs, path, 2000, "turn:s1", "b")
      discard appendMemoryRecord(fs, path, 3000, "turn:s1", "c")
      let lines = readFile(path).splitLines().filterIt(it.len > 0)
      writeFile(path, lines[0] & "\n" & lines[2] & "\n")
      let v = verifyMemoryChain(fs, path)
      check v.isErr
      check v.error.contains("sequ")

    test "store vazio verifica como zero":
      removeDir(root)
      check verifyMemoryChain(fs, ledgerPath(root)).get() == 0

    test "appendMemory grava o registro com a origem":
      removeDir(root)
      let memory = MdFileAdapter(paddocksDir: root)
      let uid = UserId("u-ledger")
      check memory.appendMemory(uid, "memoria com origem", turnOrigin("s9")).isOk
      check memory.appendMemory(uid, "segunda memoria").isOk
      let ledger = ledgerPath(memory.paddockDir(uid))
      check verifyMemoryChain(fs, ledger).get() == 2
      let content = readFile(ledger)
      check content.contains("turn:s9")

  suite "autoridade do texto (RFC 0003, E2 fechada)":
    test "grafo indisponível não perde a memória: ela fica no texto":
      removeDir(root)
      ## O caminho do SQLite aponta p'ra um diretório: abrir falha e o grafo
      ## fica indisponível, como numa VPS sem o arquivo ou com ele corrompido.
      let memory = MdFileAdapter(paddocksDir: root / "paddock", magmaSqlitePath: root)
      let uid = UserId("u-autoridade")
      check memory.appendMemory(uid, "memoria sem grafo", turnOrigin("s7")).isOk
      let ledger = ledgerPath(memory.paddockDir(uid))
      check verifyMemoryChain(newFsAdapter(), ledger).get() == 1
      check readFile(ledger).contains("turn:s7")
      ## o índice não a tem — reindexar traz
      check memory.loadContext(uid).memoryMd == ""

    test "texto indisponível falha o append: sem registro, sem memória":
      removeDir(root)
      let memory = MdFileAdapter(paddocksDir: root / "paddock2")
      let uid = UserId("u-sem-texto")
      ## um arquivo onde o store espera um diretório: o registro não cabe
      createDir(memory.paddockDir(uid))
      writeFile(memory.paddockDir(uid) / "memory", "nao sou diretorio")
      check memory.appendMemory(uid, "nao deve entrar").isErr

  suite "dedupe (RFC 0003, E4.1)":
    test "texto idêntico não entra duas vezes":
      removeDir(root)
      let first = appendMemoryRecordOnce(fs, path, 1000, "turn:s1", "gosta de Nim")
      check first.get() == true
      let again = appendMemoryRecordOnce(fs, path, 2000, "turn:s2", "gosta de Nim")
      check again.get() == false
      check verifyMemoryChain(fs, path).get() == 1

    test "texto diferente entra, mesmo parecido":
      removeDir(root)
      discard appendMemoryRecordOnce(fs, path, 1000, "turn:s1", "gosta de Nim")
      check appendMemoryRecordOnce(fs, path, 2000, "turn:s1", "gosta de Nim ").get() == false
      check appendMemoryRecordOnce(fs, path, 3000, "turn:s1", "gosta de NIM").get() == true
      check verifyMemoryChain(fs, path).get() == 2

    test "appendMemory pelo adaptador também deduplica":
      removeDir(root)
      let memory = MdFileAdapter(paddocksDir: root)
      let uid = UserId("u-dedupe")
      check memory.appendMemory(uid, "mora em BH").isOk
      check memory.appendMemory(uid, "mora em BH").isOk   ## ok, mas não grava
      check verifyMemoryChain(fs, ledgerPath(memory.paddockDir(uid))).get() == 1

  suite "contadores de recall (RFC 0003, E4.2)":
    test "noteRecall soma hits e guarda o último, uma escrita por turno":
      removeDir(root)
      let memory = MdFileAdapter(paddocksDir: root)
      let uid = UserId("u-access")
      memory.noteRecall(uid, @["mem:u:1", "mem:u:2"])
      memory.noteRecall(uid, @["mem:u:1"])
      let access = memory.loadAccess(uid)
      check access["mem:u:1"].hits == 2
      check access["mem:u:2"].hits == 1
      check access["mem:u:1"].lastHitMs > 0
      check neverAccessed(access, "mem:u:9")
      ## é dado do paddock, no mesmo diretório do ledger
      check fileExists(root / "u-access" / MemoryLedgerDirName / "access.json")

    test "lista vazia não cria arquivo":
      removeDir(root)
      let memory = MdFileAdapter(paddocksDir: root)
      memory.noteRecall(UserId("u-vazio"), @[])
      check not fileExists(root / "u-vazio" / MemoryLedgerDirName / "access.json")

when isMainModule:
  runTests()
