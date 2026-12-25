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

when isMainModule:
  runTests()
