## The grouped test runner's cache generations (scripts/lib/group_cache.sh):
## a change in the build inputs creates a new directory per group and leaves
## the previous ones behind. An old sibling may still be in use by a concurrent
## run from another checkout, so only generations untouched for days go away.

import std/[os, osproc, strutils, times, unittest]

const Root = currentSourcePath().parentDir.parentDir.parentDir
const Lib = Root / "scripts" / "lib" / "group_cache.sh"
const LockLib = Root / "scripts" / "lib" / "group_lock.sh"

proc sh(script: string): tuple[output: string, exitCode: int] =
  execCmdEx("bash -c " & quoteShell(
    "source " & quoteShell(LockLib) & "\n" &
    "source " & quoteShell(Lib) & "\n" & script))

proc freshRoot(tag: string): string =
  result = getTempDir() / ("donkey_group_cache_" & tag)
  removeDir(result)
  createDir(result)

proc generation(root, name: string): string =
  result = root / name
  createDir(result)
  writeFile(result / "entry.nim", "")

proc profile(c: char): string = repeat(c, 64)

proc age(path, timeAgo: string) =
  let r = execCmdEx("touch -d " & quoteShell(timeAgo) & " " & quoteShell(path))
  doAssert r.exitCode == 0, r.output

proc ageLink(path, timeAgo: string) =
  let r = execCmdEx("touch -h -d " & quoteShell(timeAgo) & " " & quoteShell(path))
  doAssert r.exitCode == 0, r.output

proc prune(root, group, current: string, days = ""): tuple[output: string, exitCode: int] =
  var cmd = "GROUP_CACHE_ROOT=" & quoteShell(root)
  if days.len > 0:
    cmd &= " TEST_GROUP_CACHE_MAX_AGE_DAYS=" & quoteShell(days)
  cmd &= " prune_group_cache " & quoteShell(group) & " " & quoteShell(current)
  sh(cmd)

proc runTests*() =
  suite "group cache generations":
    test "an old sibling generation is pruned, the rest are kept":
      let root = freshRoot("siblings")
      let outside = root.parentDir / ("donkey_group_cache_outside_" & $getCurrentProcessId())
      removeDir(outside)
      createDir(outside)
      let outsideOld = generation(outside, "g1_" & profile('b'))
      age(outsideOld, "3 days ago")
      let current = generation(root, "g1_" & profile('a'))
      let old = generation(root, "g1_" & profile('b'))
      let young = generation(root, "g1_" & profile('c'))
      let other = generation(root, "g2_" & profile('b'))
      let lookalike = generation(root, "g1_extra_" & profile('b'))
      let lock = generation(root, "g1_" & profile('d') & ".lock")
      age(old, "3 days ago")
      age(young, "1 hour ago")
      age(other, "3 days ago")
      age(lookalike, "3 days ago")
      age(lock, "3 days ago")
      let r = prune(root, "g1", current)
      check r.exitCode == 0
      check dirExists(current)
      check not dirExists(old)
      check dirExists(young)
      check dirExists(other)
      check dirExists(lookalike)
      check dirExists(lock)
      check dirExists(outsideOld)
      removeDir(outside)

    test "the default threshold is two days":
      let root = freshRoot("default")
      let current = generation(root, "g1_" & profile('a'))
      let almost = generation(root, "g1_" & profile('b'))
      let past = generation(root, "g1_" & profile('c'))
      age(almost, "36 hours ago")
      age(past, "60 hours ago")
      discard prune(root, "g1", current)
      check dirExists(almost)
      check not dirExists(past)

    test "TEST_GROUP_CACHE_MAX_AGE_DAYS overrides the threshold":
      let root = freshRoot("days")
      let current = generation(root, "g1_" & profile('a'))
      let stale = generation(root, "g1_" & profile('b'))
      let fresh = generation(root, "g1_" & profile('c'))
      age(stale, "2 days ago")
      age(fresh, "12 hours ago")
      discard prune(root, "g1", current, "1")
      check not dirExists(stale)
      check dirExists(fresh)

    test "zero days disables pruning":
      let root = freshRoot("zero")
      let current = generation(root, "g1_" & profile('a'))
      let old = generation(root, "g1_" & profile('b'))
      age(old, "30 days ago")
      discard prune(root, "g1", current, "0")
      check dirExists(old)

    test "an old sibling locked by a live run survives pruning":
      let root = freshRoot("locked")
      let current = generation(root, "g1_" & profile('a'))
      let old = generation(root, "g1_" & profile('b'))
      age(old, "3 days ago")
      let lock = old & ".lock"
      createDir(lock)
      let p = startProcess("sleep", args = ["30"], options = {poUsePath})
      writeFile(lock / "owner", $p.processID & " " & execCmdEx("hostname").output.strip & "\n")
      let r = prune(root, "g1", current)
      p.terminate(); discard p.waitForExit(); p.close()
      check r.exitCode == 0
      check dirExists(old)
      check dirExists(lock)
      removeDir(lock)
      removeDir(root)

    test "an old sibling with no lock is pruned and leaves no lock behind":
      let root = freshRoot("no_lock")
      let current = generation(root, "g1_" & profile('a'))
      let old = generation(root, "g1_" & profile('b'))
      age(old, "3 days ago")
      let r = prune(root, "g1", current)
      check r.exitCode == 0
      check not dirExists(old)
      check not dirExists(old & ".lock")

    test "an old sibling with a stale lock is pruned":
      let root = freshRoot("stale_lock")
      let current = generation(root, "g1_" & profile('a'))
      let old = generation(root, "g1_" & profile('b'))
      age(old, "3 days ago")
      let lock = old & ".lock"
      createDir(lock)
      let dead = execCmdEx("bash -c 'echo $$'").output.strip
      writeFile(lock / "owner", dead & " " & execCmdEx("hostname").output.strip & "\n")
      let r = prune(root, "g1", current)
      check r.exitCode == 0
      check not dirExists(old)
      check not dirExists(lock)

    test "marking a generation used refreshes its age":
      let root = freshRoot("mark")
      let gen = generation(root, "g1_" & profile('a'))
      age(gen, "3 days ago")
      let r = sh("group_cache_mark_used " & quoteShell(gen))
      check r.exitCode == 0
      check (getTime() - getLastModificationTime(gen)).inSeconds < 60

    test "an old symlink generation is kept, and so is its target":
      when defined(posix):
        let root = freshRoot("symlink")
        let outside = root.parentDir / ("donkey_group_cache_target_" & $getCurrentProcessId())
        removeDir(outside)
        createDir(outside)
        let target = outside / "kept"
        createDir(target)
        writeFile(target / "entry.nim", "")
        let current = generation(root, "g1_" & profile('a'))
        let link = root / ("g1_" & profile('b'))
        createSymlink(target, link)
        ageLink(link, "3 days ago")
        let r = prune(root, "g1", current)
        check r.exitCode == 0
        check symlinkExists(link)
        check dirExists(target)
        removeFile(link)
        removeDir(outside)
        removeDir(root)

when isMainModule:
  runTests()
