## E26.1: o despachante monta os argv do Docker a partir de especificações
## tipadas — o pedido nunca injeta flag: nome/imagem/paths validados,
## esquema estrito (chave desconhecida = erro), endurecimento fixo.

import std/[json, sequtils, strutils, unittest]
import donkey/core/pipeops
import donkey/domain/dispatch_pure
import donkey/domain/tools/code_pure

proc goodRunJson(): JsonNode =
  %*{
    "op": "run",
    "run": {
      "name": "donkey-run-1",
      "image": "alpine:3.20",
      "mounts": [{"source": "/tmp/ws", "target": "/workspace",
                  "read_only": false}],
      "env": {"HOME": "/tmp"},
      "cmd": ["sh", "-c", "echo hi"],
      "timeout_sec": 60,
      "max_output_bytes": 4096,
    },
  }

proc runTests*() =
  suite "dispatch run argv (E26.1)":
    test "hardening is fixed by the builder, defaults applied":
      let req = parseDispatchRequest(goodRunJson()).get()
      let argv = buildRunOnceArgv("docker", req.run)
      check argv[0] == "docker"
      check argv[1] == "run"
      check "--rm" in argv
      check "--name" in argv and "donkey-run-1" in argv
      check "--network=none" in argv
      check "--read-only" in argv
      check "--cap-drop=ALL" in argv
      check argv.anyIt(it.startsWith("--security-opt"))
      check "--pids-limit=128" in argv
      check "--memory=512m" in argv
      check argv.anyIt(it.startsWith("--mount=type=bind,source=/tmp/ws,target=/workspace"))
      check "HOME=/tmp" in argv
      check argv[^3 .. ^1] == @["sh", "-c", "echo hi"]
      check "alpine:3.20" in argv

    test "injection attempts are rejected at parse":
      var bad = goodRunJson()
      bad["run"]["name"] = %"--privileged"
      check parseDispatchRequest(bad).isErr

      bad = goodRunJson()
      bad["run"]["image"] = %"alpine --privileged"
      check parseDispatchRequest(bad).isErr

      bad = goodRunJson()
      bad["run"]["mounts"][0]["source"] = %"relative/path"
      check parseDispatchRequest(bad).isErr

      bad = goodRunJson()
      bad["run"]["env"] = %*{"LD_PRELOAD": "/tmp/x.so"}
      check parseDispatchRequest(bad).isErr

      bad = goodRunJson()
      bad["run"]["extra_flag"] = %true
      check parseDispatchRequest(bad).isErr

      bad = goodRunJson()
      bad["op"] = %"bogus"
      check parseDispatchRequest(bad).isErr

      ## `exec` sem o objeto do comando é recusado, não derruba (o CI do
      ## #370 pegou um SIGSEGV aqui antes desta guarda).
      check parseDispatchRequest(%*{"op": "exec"}).isErr
      check parseDispatchRequest(%*{"op": "run"}).isErr
      check parseDispatchRequest(%*{"op": "browser_start"}).isErr

    test "browser argv: detached, loopback publish, fixed hardening":
      let req = parseDispatchRequest(%*{
        "op": "browser_start",
        "browser": {
          "name": "donkey-browser-1",
          "image": "img/browser:1",
          "host_port": 19322,
          "container_port": 9222,
          "args": ["serve", "--host", "0.0.0.0", "--port", "9222"],
          "host_gateway": true,
        },
      }).get()
      let argv = buildBrowserArgv("docker", req.browser)
      check argv[0] == "docker"
      check "-d" in argv
      check "--publish" in argv
      check "127.0.0.1:19322:9222" in argv
      check "--add-host=host.docker.internal:host-gateway" in argv
      check "--cap-drop=ALL" in argv
      check "--read-only" in argv
      var envLeaks = false
      for a in argv:
        if a == "-e" or a.startsWith("--env"):
          envLeaks = true
      check not envLeaks
      check argv[^6] == "img/browser:1"

    test "stop and inspect argv are fixed":
      check buildBrowserStopArgv("podman", "donkey-browser-1") ==
        @["podman", "rm", "-f", "donkey-browser-1"]
      let insp = buildInspectArgv("docker", "x1")
      check insp[0] == "docker"
      check insp[1] == "inspect"
      check "x1" in insp
      check buildBrowserStopArgv("docker", "--privileged").len == 0

proc runCodeSpecTests*() =
  suite "execute_code through the dispatcher (E26.2)":
    test "the spec carries the sandbox hardening, not the caller's":
      let spec = codeRunSpec("python:3.12-alpine", "/tmp/ws", 1000, 1000,
                             clPython, "print(1)", "donkey-code-1", 30, 4096)
      let argv = buildRunOnceArgv("docker", spec)
      check "--network=none" in argv
      check "--read-only" in argv
      check "--cap-drop=ALL" in argv
      check "--user" in argv and "1000:1000" in argv
      check "--workdir" in argv and "/workspace" in argv
      check argv.anyIt(it.startsWith("--mount=type=bind,source=/tmp/ws,target=/workspace"))
      check "PYTHONUNBUFFERED=1" in argv
      check argv[^5 .. ^1] == @["python3", "-I", "-B", "-c", "print(1)"]

    test "the dispatcher path matches the direct path (no hardening drift)":
      ## PR-Agent no #367: os limites do despachante não podem divergir do
      ## argv do caminho direto. Este teste amarra os dois ao mesmo pedido.
      let direct = buildOciCodeArgv("docker", "python:3.12-alpine", "/tmp/ws",
                                    1000, 1000, clPython, "print(1)",
                                    "donkey-code-3")
      let dispatched = buildRunOnceArgv("docker",
        codeRunSpec("python:3.12-alpine", "/tmp/ws", 1000, 1000, clPython,
                    "print(1)", "donkey-code-3", 30, 4096))
      for flag in ["--network=none", "--read-only", "--cap-drop=ALL",
                   "--memory=512m", "--pids-limit=128", "--init"]:
        check flag in direct
        check flag in dispatched
      ## O comando final é o mesmo intérprete com o mesmo código.
      check direct[^5 .. ^1] == dispatched[^5 .. ^1]
      ## O workspace é o mesmo destino.
      check direct.anyIt("/tmp/ws:/workspace" in it)
      check dispatched.anyIt("/tmp/ws,target=/workspace" in it)

    test "the spec survives its own JSON round-trip":
      let spec = codeRunSpec("python:3.12-alpine", "/tmp/ws", -1, -1,
                             clShell, "echo hi", "donkey-code-2", 10, 1024)
      let reparsed = parseDispatchRequest(runOnceRequestJson(spec)).get()
      check reparsed.run.name == "donkey-code-2"
      check reparsed.run.image == "python:3.12-alpine"
      check reparsed.run.cmd == @["sh", "-c", "echo hi"]
      check reparsed.run.mounts.len == 1
      check reparsed.run.user == ""

when isMainModule:
  runTests()
  runCodeSpecTests()
