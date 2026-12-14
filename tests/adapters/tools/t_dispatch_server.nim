## E26.1: the dispatcher over a Unix socket with a FAKE runtime CLI
## (a script that records its argv and answers canned output — the
## Supernova rule: dispatcher tests never touch a real Docker).

import std/[json, os, strutils, unittest]
import donkey/core/pipeops
import donkey/domain/dispatch_pure
import donkey/adapters/tools/dispatch_server
import donkey/adapters/tools/dispatch_client

type ServerArgs = tuple[path: string, runtime: string]

proc serverThread(args: ServerArgs) {.thread.} =
  discard serveDispatchLoop(args.path, args.runtime)

proc waitForSocket(path: string): bool =
  ## fileExists é falso para sockets: stat direto.
  for _ in 0 ..< 200:
    try:
      discard getFileInfo(path)
      return true
    except CatchableError:
      sleep(25)
  false

proc runTests*() =
  suite "dispatcher server with fake runtime (E26.1)":
    test "runOnce, browser lifecycle and rejection over the socket":
      let root = getTempDir() / "donkey_dispatch_test"
      removeDir(root)
      createDir(root)
      defer: removeDir(root)
      ## O achado: no smoke real o argv não chegou ao runtime, mas saída
      ## faked (exit 0 / fake-ok) apareceu — o caminho tinha um argv
      ## divergente do montado. Com o fake em lugar absoluto e o argv
      ## fixado no fork/exec, isto vira teste de contrato.
      let fakeRuntime = root / "docker"
      writeFile(fakeRuntime, """#!/bin/sh
echo "$@" >> "$(dirname "$0")/argv.log"
case "$1" in
  inspect) echo true ;;
  rm) exit 0 ;;
  run)
    for a in "$@"; do
      if [ "$a" = "-d" ]; then echo fakecontainerid; exit 0; fi
    done
    echo fake-output
    exit 7 ;;
esac
""")
      setFilePermissions(fakeRuntime, {fpUserRead, fpUserWrite, fpUserExec})
      let sockPath = root / "dispatch.sock"
      var th: Thread[ServerArgs]
      createThread(th, serverThread, (sockPath, fakeRuntime))
      check waitForSocket(sockPath)
      let port = newDispatchClient(sockPath).toPort()

      let outcome = port.runOnce(RunOnceSpec(
        name: "donkey-run-1", image: "alpine:3.20",
        mounts: @[MountSpec(source: "/tmp/ws", target: "/workspace")],
        cmd: @["sh", "-c", "echo hi"], timeoutSec: 10)).get()
      check outcome.exitCode == 7
      check "fake-output" in outcome.output
      let argvLog = readFile(root / "argv.log")
      check "--cap-drop=ALL" in argvLog
      check "--network=none" in argvLog
      check "/tmp/ws" in argvLog

      let browserId = port.browserStart(BrowserSpec(
        name: "donkey-browser-1", image: "img/browser:1",
        hostPort: 19322, containerPort: 9222,
        args: @["serve"])).get()
      check browserId == "fakecontainerid"
      check port.inspect("donkey-browser-1").get()
      check port.browserStop("donkey-browser-1").isOk

      # Um pedido com campo desconhecido é recusado pelo servidor.
      let client = newDispatchClient(sockPath)
      let raw = client.call(%*{"op": "run", "run": {"name": "x",
        "image": "alpine", "cmd": ["true"], "bogus": 1}}, 5000)
      check raw.isErr
      check "unknown field" in raw.error

when isMainModule:
  runTests()
