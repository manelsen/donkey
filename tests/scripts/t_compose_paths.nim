## The compose deployment must keep the state directory at the same absolute
## path inside and outside the container: sandboxed tools ask the host's OCI
## runtime (through the mounted socket) to bind-mount paths as the daemon sees
## them, so a differing source/target path makes the paddock unreachable.

import std/[os, strutils, unittest]

const Root = currentSourcePath().parentDir.parentDir.parentDir

proc readText(path: string): string =
  result = readFile(path).replace("\r\n", "\n")

proc trimmedLines(text: string): seq[string] =
  for line in text.splitLines():
    let stripped = line.strip()
    if stripped.len > 0 and not stripped.startsWith("#"):
      result.add(stripped)

proc runTests*() =
  suite "compose state paths":
    test "the state volume mounts the same path on both sides as DONKEY_HOME":
      let compose = readText(Root / "docker-compose.yml")
      var statePath = ""
      var homeValue = ""
      for line in trimmedLines(compose):
        let entry =
          if line.startsWith("- "): line[2 .. ^1].strip()
          else: line
        if "/.donkey:" in entry and ":" in entry:
          let parts = entry.split(":")
          check parts.len == 2
          check parts[0] == parts[1]
          statePath = parts[0]
        elif entry.startsWith("DONKEY_HOME="):
          homeValue = entry["DONKEY_HOME=".len .. ^1]
      check statePath.len > 0
      check homeValue == statePath
      check "/var/run/docker.sock:/var/run/docker.sock" in compose

    test "the container config does not pin /root/.donkey":
      let config = readText(Root / "deploy" / "donkey.toml.container")
      check "/root/.donkey" notin config

when isMainModule:
  runTests()
