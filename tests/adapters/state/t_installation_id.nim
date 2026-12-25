## First-use namespace publication must converge under contention, and the
## persisted namespace must not collapse distinct conversation identities.
import std/[atomics, os, tempfiles, unittest]
import donkey/adapters/state/installation_id

const WorkerCount = 12

type RaceArg = tuple[root: string, index: int]
var ready: Atomic[int]
var go: Atomic[bool]

proc firstUse(arg: RaceArg) {.thread.} =
  discard ready.fetchAdd(1)
  while not go.load():
    sleep(1)
  let value = opencodeSessionIdAt(arg.root, "", "same-conversation")
  writeFile(arg.root / ("out-" & $arg.index), value)

proc runTests*() =
  suite "OpenCode gateway session namespace":
    test "simultaneous first writers observe one complete persisted namespace":
      let root = createTempDir("donkey-session-race-", "")
      defer: removeDir(root)
      ready.store(0)
      go.store(false)
      var workers: array[WorkerCount, Thread[RaceArg]]
      for i in 0 ..< WorkerCount:
        createThread(workers[i], firstUse, (root: root, index: i))
      while ready.load() != WorkerCount:
        sleep(1)
      go.store(true)
      joinThreads(workers)
      let expected = opencodeSessionIdAt(root, "", "same-conversation")
      require expected.len > 0
      for i in 0 ..< WorkerCount:
        check readFile(root / ("out-" & $i)) == expected
      check opencodeSessionIdAt(root, "", "other-conversation") != expected

    test "warm namespace serves new conversations without touching disk":
      let root = createTempDir("donkey-session-cache-", "")
      defer: removeDir(root)
      let first = opencodeSessionIdAt(root, "", "one")
      require first.len > 0
      require fileExists(root / OpenCodeSessionFile)
      ## If the resolver hits the filesystem again it would recreate the
      ## missing namespace, changing affinity for the same conversation.
      removeFile(root / OpenCodeSessionFile)
      check opencodeSessionIdAt(root, "", "one") == first
      let second = opencodeSessionIdAt(root, "", "two")
      check second.len > 0
      check second != first
      check not fileExists(root / OpenCodeSessionFile)
      ## An explicit pin always takes precedence over the warm cache.
      check opencodeSessionIdAt(root, "pinned", "one") != first
      check opencodeSessionIdAt(root, "", "one") == first

    test "namespace cache is scoped to the root and failures remain retryable":
      let root = createTempDir("donkey-session-cache-root-", "")
      defer: removeDir(root)
      let a = root / "a"
      let b = root / "b"
      let first = opencodeSessionIdAt(a, "", "one")
      let second = opencodeSessionIdAt(b, "", "one")
      require first.len > 0
      require second.len > 0
      check first != second
      check opencodeSessionIdAt(a, "", "one") == first
      let blocked = root / "blocked"
      writeFile(blocked, "not a directory")
      check opencodeSessionIdAt(blocked, "", "one").len == 0
      removeFile(blocked)
      check opencodeSessionIdAt(blocked, "", "one").len > 0
      check fileExists(blocked / OpenCodeSessionFile)

when isMainModule:
  runTests()
