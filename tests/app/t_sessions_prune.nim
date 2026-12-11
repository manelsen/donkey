## Poda de transcrições antigas (RFC 0003, E36.1).
##
## Comando manual, sem política automática: o operador diz a idade mínima e
## vê o que sairia antes de sair. O diretório de sessões cresce com o uso e
## nada o poda — 8,3 MB nesta instalação, com um arquivo de 5,9 MB.

import std/[os, sequtils, strutils, times, unittest]
import donkey/core/pipeops
import donkey/adapters/filesystem/fs_adapter
import donkey/app/sessions_prune

proc runTests*() =
  let fs = newFsAdapter()
  let root = getTempDir() / ("donkey_sessions_prune_" & $getCurrentProcessId())
  defer: removeDir(root)
  let dir = root / "sessions"
  let now = 1_800_000_000'i64  # segundos Unix, como `FsEntry.mtime`

  proc seed(): void =
    removeDir(root)
    createDir(dir)
    for (id, daysAgo) in [("aaa", 200), ("bbb", 120), ("ccc", 5)]:
      writeFile(dir / (id & ".jsonl"), "{\"role\":\"user\",\"text\":\"x\"}\n")
      setLastModificationTime(dir / (id & ".jsonl"),
                              fromUnix(now - daysAgo * 86_400))

  suite "poda de sessões":
    test "lista e apaga só as mais velhas que o limite":
      seed()
      let dry = pruneSessions(fs, dir, now, olderThanDays = 90, dryRun = true)
      check dry.isOk
      check dry.get().candidates.len == 2
      check fileExists(dir / "aaa.jsonl") and fileExists(dir / "bbb.jsonl")

      let real = pruneSessions(fs, dir, now, olderThanDays = 90)
      check real.isOk
      check real.get().deleted == 2
      check not fileExists(dir / "aaa.jsonl")
      check not fileExists(dir / "bbb.jsonl")
      check fileExists(dir / "ccc.jsonl")

    test "nunca apaga a sessão mais nova, mesmo acima do limite":
      seed()
      let r = pruneSessions(fs, dir, now, olderThanDays = 1)
      check r.isOk
      check fileExists(dir / "ccc.jsonl")
      check not fileExists(dir / "aaa.jsonl")

    test "limite zero ou negativo é recusado":
      seed()
      check pruneSessions(fs, dir, now, olderThanDays = 0).isErr
      check pruneSessions(fs, dir, now, olderThanDays = -1).isErr
      check fileExists(dir / "aaa.jsonl")

    test "diretório sem sessões não é erro":
      removeDir(root)
      let r = pruneSessions(fs, dir, now, olderThanDays = 90)
      check r.isOk
      check r.get().deleted == 0

    test "só mexe em .jsonl":
      seed()
      writeFile(dir / "notas.txt", "nao sou sessao")
      setLastModificationTime(dir / "notas.txt", fromUnix(now - 400 * 86_400))
      discard pruneSessions(fs, dir, now, olderThanDays = 90)
      check fileExists(dir / "notas.txt")

when isMainModule:
  runTests()
