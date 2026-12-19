## One memory backend: no PostgreSQL is left in the source. The doctor is the
## only file that may name it, in the warning about a leftover DONKEY_PG_DSN.

import std/[os, strutils, unittest]

const
  AllowedFile = "src/donkey/app/doctor.nim"
  Forbidden = ["withpostgres", "db_postgres", "libpq", "pgvector", "postgres"]

proc offenders(root: string): seq[string] =
  for path in walkDirRec(root / "src", yieldFilter = {pcFile}):
    if not path.endsWith(".nim"):
      continue
    let rel = path.relativePath(root)
    if rel == AllowedFile:
      continue
    var lineNo = 0
    for line in readFile(path).splitLines():
      inc lineNo
      let lower = line.toLowerAscii()
      for word in Forbidden:
        if word in lower:
          result.add(rel & ":" & $lineNo & ": " & line.strip())

proc runTests*() =
  suite "no PostgreSQL backend":
    test "the source names PostgreSQL only in the doctor's removal warning":
      let root = currentSourcePath().parentDir.parentDir.parentDir
      let found = offenders(root)
      for line in found:
        checkpoint(line)
      check found.len == 0

when isMainModule:
  runTests()
