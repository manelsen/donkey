## E27.1: o ciclo de vida do computador por pessoa, exercitado contra um
## despachante de verdade com Docker falso (script que registra argv) —
## nada toca um Docker real.

import std/[json, os, strutils, unittest]
import donkey/core/pipeops
import donkey/domain/computer_pure
import donkey/domain/dispatch_pure
import donkey/app/computer_runtime
import donkey/app/metrics
import donkey/adapters/tools/dispatch_server
import donkey/adapters/tools/dispatch_client
import donkey/ports/dispatch

type ServerArgs = tuple[path: string, runtime: string]

proc serverThread(args: ServerArgs) {.thread.} =
  discard serveDispatchLoop(args.path, args.runtime)

proc waitForSocket(path: string): bool =
  for _ in 0 ..< 200:
    try:
      discard getFileInfo(path)
      return true
    except CatchableError:
      sleep(25)
  false

proc writeFakeRuntime(root: string): string =
  let fake = root / "docker"
  ## Estado de mentira do runtime: running.txt guarda os containers de
  ## pé, called.txt cada `run` (com o argv), removed.txt cada `rm`.
  writeFile(fake, """#!/bin/sh
dir="$(dirname "$0")"
echo "$@" >> "$dir/argv.log"
case "$1" in
  inspect)
    name="$4"
    if grep -qx "$name" "$dir/running.txt" 2>/dev/null; then echo true
    else echo false; fi ;;
  run)
    prev=""
    for a in "$@"; do
      if [ "$prev" = "--name" ]; then
        echo "$a" >> "$dir/called.txt"
        echo "$a" >> "$dir/running.txt"
      fi
      prev="$a"
    done
    echo container-id ;;
  rm)
    echo "$3" >> "$dir/removed.txt"
    grep -vx "$3" "$dir/running.txt" > "$dir/running.tmp" 2>/dev/null
    mv "$dir/running.tmp" "$dir/running.txt" 2>/dev/null ;;
esac
exit 0
""")
  setFilePermissions(fake, {fpUserRead, fpUserWrite, fpUserExec})
  fake

proc runTests*() =
  suite "computer runtime with a fake runtime (E27.1)":
    test "first use starts it; the next use reuses it; idle sweep stops it":
      let root = getTempDir() / "donkey_pc_test"
      removeDir(root)
      createDir(root / "state")
      defer: removeDir(root)
      let fake = writeFakeRuntime(root)
      let sockPath = root / "state" / "dispatch.sock"
      var th: Thread[ServerArgs]
      createThread(th, serverThread, (sockPath, fake))
      check waitForSocket(sockPath)
      let port = newDispatchClient(sockPath).toPort()
      let rt = newComputerRuntime(port, idleTimeoutMs = 900_000,
                                  maxRunning = 4, image = "img/workstation:1")

      let first = rt.ensure("alice", "/tmp/alice-paddock", nowMs = 1_000_000)
      check first.isOk
      check first.get().action == caStart
      let calls = readFile(root / "called.txt")
      check "donkey-pc-alice" in calls

      let second = rt.ensure("alice", "/tmp/alice-paddock", nowMs = 1_000_010)
      check second.isOk
      ## Reusar não dispara outro `run`.
      check readFile(root / "called.txt").count("donkey-pc-alice") == 1

      ## Passado o timeout, a varredura para a máquina da pessoa.
      let stopped = rt.sweep(nowMs = 2_000_000)
      check stopped.contains("donkey-pc-alice")

    test "removing a person removes the computer and its volume (C-I7)":
      let root = getTempDir() / "donkey_pc_test2"
      removeDir(root)
      createDir(root / "state")
      defer: removeDir(root)
      let fake = writeFakeRuntime(root)
      let sockPath = root / "state" / "dispatch.sock"
      var th: Thread[ServerArgs]
      createThread(th, serverThread, (sockPath, fake))
      check waitForSocket(sockPath)
      let port = newDispatchClient(sockPath).toPort()
      let rt = newComputerRuntime(port, idleTimeoutMs = 900_000,
                                  maxRunning = 4, image = "img/workstation:1")
      discard rt.ensure("alice", "/tmp/alice-paddock", nowMs = 1_000_000)
      check rt.remove("alice", nowMs = 1_000_100).isOk
      let removed = readFile(root / "removed.txt")
      check "donkey-pc-alice" in removed
      ## C-I7: o volume também sai (o argv do runtime registra o `volume rm`).
      check "volume rm -f donkey-vol-alice" in readFile(root / "argv.log")

    test "at the limit an idle computer yields; a busy fleet makes the use wait":
      let root = getTempDir() / "donkey_pc_test3"
      removeDir(root)
      createDir(root / "state")
      defer: removeDir(root)
      let fake = writeFakeRuntime(root)
      let sockPath = root / "state" / "dispatch.sock"
      var th: Thread[ServerArgs]
      createThread(th, serverThread, (sockPath, fake))
      check waitForSocket(sockPath)
      let port = newDispatchClient(sockPath).toPort()
      let rt = newComputerRuntime(port, idleTimeoutMs = 900_000,
                                  maxRunning = 2, image = "img/workstation:1")
      discard rt.ensure("alice", "/tmp/a", nowMs = 2_000_000)
      discard rt.ensure("bruno", "/tmp/b", nowMs = 2_000_000)
      ## Terceira pessoa com as duas em uso recente: espera, ninguém cai.
      let wait = rt.ensure("carla", "/tmp/c", nowMs = 2_000_100)
      check wait.isErr
      ## Passado o timeout das duas, a mais antiga (alice) cede a vaga.
      let start = rt.ensure("carla", "/tmp/c", nowMs = 3_000_000)
      check start.isOk
      check start.get().action == caStart
      check "donkey-pc-alice" in readFile(root / "removed.txt")

    test "a shell inside the computer persists across calls (E27.2)":
      let root = getTempDir() / "donkey_pc_test4"
      removeDir(root)
      createDir(root / "state")
      defer: removeDir(root)
      let fake = writeFakeRuntime(root)
      let sockPath = root / "state" / "dispatch.sock"
      var th: Thread[ServerArgs]
      createThread(th, serverThread, (sockPath, fake))
      check waitForSocket(sockPath)
      let port = newDispatchClient(sockPath).toPort()
      let rt = newComputerRuntime(port, idleTimeoutMs = 900_000,
                                  maxRunning = 4, image = "img/workstation:1")
      let first = rt.exec("alice", "/tmp/a", @["sh", "-c", "echo oi > f"],
                          nowMs = 1_000_000, timeoutSec = 30,
                          maxOutputBytes = 1024)
      check first.isOk
      ## O exec vai para o container da pessoa (o nome), não para um novo.
      let argv = readFile(root / "argv.log")
      check "exec" in argv
      check "donkey-pc-alice" in argv
      let second = rt.exec("alice", "/tmp/a", @["sh", "-c", "cat f"],
                           nowMs = 1_000_100, timeoutSec = 30,
                           maxOutputBytes = 1024)
      check second.isOk
      ## Um comando que rodou conta como uso: a varredura não para a máquina
      ## no meio de uma sessão de trabalho (PR-Agent no #370).
      check rt.sweep(nowMs = 1_000_200).len == 0

    test "the fleet gauge follows removals and real limits (PR-Agent #371)":
      let root = getTempDir() / "donkey_pc_test5"
      removeDir(root)
      createDir(root / "state")
      defer: removeDir(root)
      let fake = writeFakeRuntime(root)
      let sockPath = root / "state" / "dispatch.sock"
      var th: Thread[ServerArgs]
      createThread(th, serverThread, (sockPath, fake))
      check waitForSocket(sockPath)
      let port = newDispatchClient(sockPath).toPort()
      let rt = newComputerRuntime(port, idleTimeoutMs = 900_000,
                                  maxRunning = 4, image = "img/workstation:1")
      initMetrics()
      discard rt.ensure("alice", "/tmp/a", nowMs = 1_000_000)
      check metricsSnapshot().computersRunning == 1
      check metricsSnapshot().computersMemoryMb == 1536   ## o limite real
      discard rt.remove("alice", nowMs = 1_000_100)
      ## Depois de remover, o gauge não fica velho.
      check metricsSnapshot().computersRunning == 0
      check metricsSnapshot().computersMemoryMb == 0
      ## E uma máquina que volta depois da varredura volta ao gauge.
      discard rt.ensure("alice", "/tmp/a", nowMs = 1_000_200)
      check rt.sweep(nowMs = 2_000_000).contains("donkey-pc-alice")
      check metricsSnapshot().computersRunning == 0
      discard rt.ensure("alice", "/tmp/a", nowMs = 2_000_100)
      check metricsSnapshot().computersRunning == 1
      check metricsSnapshot().computersMemoryMb == 1536

    test "without a dispatcher the computer fails closed":
      let rt = newComputerRuntime(unavailableDispatch(), idleTimeoutMs = 900_000,
                                  maxRunning = 4, image = "img/x:1")
      let res = rt.ensure("alice", "/tmp/x", nowMs = 1_000_000)
      check res.isErr
      check "dispatch" in res.error

when isMainModule:
  runTests()
