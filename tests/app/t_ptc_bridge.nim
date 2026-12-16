## E38.1/P1–P5: a ponte PTC sonda os arquivos de requisição no workspace,
## aplica token→allowlist→orçamento e despacha pela função injetada. O
## teste de integração roda o stub Python de verdade quando há python3.

import std/[json, os, osproc, strutils, unittest]
import chronos
import donkey/core/pipeops
import donkey/app/ptc_bridge
import donkey/adapters/filesystem/fs_adapter
import donkey/domain/tools/ptc_pure

const Tmp = "/tmp/donkey_ptc_bridge_tests"

proc fakeDispatchFactory(calls: ref int): PtcDispatchFn =
  let c = calls
  result = proc(req: PtcRequest): Future[PtcResponse] {.async.} =
    {.cast(gcsafe).}:
      inc c[]
    if req.tool == "grep":
      return PtcResponse(id: req.id, ok: false, error: "grep falhou")
    return PtcResponse(id: req.id, ok: true,
                       result: "resultado de " & req.tool)

proc freshWs(tag: string): string =
  result = Tmp / tag
  if dirExists(result): removeDir(result)
  createDir(result)

proc writeReqAt(dir, id, token, tool, args: string) =
  createDir(dir)
  writeFile(dir / id & ".json",
            "{\"id\":\"" & id & "\",\"token\":\"" & token &
            "\",\"tool\":\"" & tool & "\",\"args\":" & args & "}")

proc writeReq(ws, id, token, tool, args: string) =
  writeReqAt(ws / ".ptc" / "requests", id, token, tool, args)

proc countRequests(ws: string): int =
  for _ in walkFiles(ws / ".ptc" / "requests" / "*.json"):
    inc result

proc readResp(ws, id: string): PtcResponse =
  let body = readFile(ws / ".ptc" / "responses" / id & ".json")
  parsePtcResponse(body).get()

proc runTests*() =
  suite "ptc bridge (E38.1)":
    test "a valid request is dispatched and answered in a response file":
      let ws = freshWs("ok")
      let fs = newFsAdapter()
      let calls = new int
      let bridge = newPtcBridge("tok", @["web_search"], fakeDispatchFactory(calls))
      check preparePtcWorkspace(fs, ws, "tok").isOk
      writeReq(ws, "r1", "tok", "web_search", """{"query":"oi"}""")
      check (waitFor bridge.ptcPollOnce(fs, ws / ".ptc")) == 1
      check calls[] == 1
      check readResp(ws, "r1").ok
      check readResp(ws, "r1").result == "resultado de web_search"

    test "bad token, wrong tool and spent budget are refused without dispatch":
      let ws = freshWs("refusals")
      let fs = newFsAdapter()
      let calls = new int
      let bridge = newPtcBridge("tok", @["web_search"], fakeDispatchFactory(calls),
                                maxCalls = 1)
      discard preparePtcWorkspace(fs, ws, "tok")
      writeReq(ws, "bad", "errado", "web_search", "{}")
      writeReq(ws, "wrong", "tok", "bash", "{}")
      writeReq(ws, "good", "tok", "web_search", "{}")
      writeReq(ws, "over", "tok", "web_search", "{}")
      discard waitFor bridge.ptcPollOnce(fs, ws / ".ptc")
      check calls[] == 1  ## só o "good" despachou; recusas não consomem
      check readResp(ws, "bad").ok == false
      check "token" in readResp(ws, "bad").error
      check "bash" in readResp(ws, "wrong").error
      check readResp(ws, "good").ok
      check not readResp(ws, "over").ok

    test "a dispatch error lands in the log and the summary":
      let ws = freshWs("errlog")
      let fs = newFsAdapter()
      let calls = new int
      let bridge = newPtcBridge("tok", @["grep"], fakeDispatchFactory(calls))
      discard preparePtcWorkspace(fs, ws, "tok")
      writeReq(ws, "r1", "tok", "grep", """{"pattern":"x"}""")
      discard waitFor bridge.ptcPollOnce(fs, ws / ".ptc")
      let resp = readResp(ws, "r1")
      check not resp.ok
      check "grep falhou" in resp.error
      check "grep" in ptcErrorSummary(bridge.log)
      check "grep falhou" in ptcErrorSummary(bridge.log)

    test "integration: a real Python script calls tools through the bridge":
      if findExe("python3").len == 0:
        echo "skip: python3 indisponível"
        return
      let ws = freshWs("py")
      let fs = newFsAdapter()
      let calls = new int
      let bridge = newPtcBridge("tok", @["read_file"], fakeDispatchFactory(calls))
      check preparePtcWorkspace(fs, ws, "tok").isOk
      writeFile(ws / "nota.txt", "conteúdo secreto do teste")
      let script = """
import sys
sys.path.insert(0, '.ptc')
from donkey_tools import tools
print(tools.read_file(path='nota.txt'))
"""
      writeFile(ws / "script.py", script)
      let poll = ptcPollLoop(bridge, fs, ws / ".ptc")
      let child = startProcess("python3", args = @["script.py"],
                              workingDir = ws,
                              options = {poUsePath, poStdErrToStdOut})
      var exited = false
      var spins = 0
      while not exited and spins < 600:
        exited = child.peekExitCode() != -1
        if not exited:
          waitFor sleepAsync(milliseconds(50))
          inc spins
      check exited
      bridge.stopped = true
      discard waitFor poll.withTimeout(milliseconds(3000))
      check calls[] == 1

    test "the poll loop waits for a workspace that is not prepared yet":
      let ws = freshWs("late-workspace")
      let fs = newFsAdapter()
      let calls = new int
      let bridge = newPtcBridge("tok", @["web_search"], fakeDispatchFactory(calls))
      ## Start polling before `.ptc` exists: absence is not tampering.
      let poll = ptcPollLoop(bridge, fs, ws / ".ptc")
      waitFor sleepAsync(milliseconds(200))
      check not bridge.stopped
      check preparePtcWorkspace(fs, ws, "tok").isOk
      writeReq(ws, "r1", "tok", "web_search", "{}")
      var spins = 0
      while calls[] == 0 and spins < 300:
        waitFor sleepAsync(milliseconds(10))
        inc spins
      bridge.stopped = true
      discard waitFor poll.withTimeout(milliseconds(3000))
      check calls[] == 1

    test "stopping the poll loop waits for an in-flight dispatch":
      let ws = freshWs("drain")
      let fs = newFsAdapter()
      let calls = new int
      let slow: PtcDispatchFn = proc(req: PtcRequest): Future[PtcResponse] {.async.} =
        await sleepAsync(milliseconds(250))
        {.cast(gcsafe).}:
          inc calls[]
        return PtcResponse(id: req.id, ok: true, result: "lento")
      let bridge = newPtcBridge("tok", @["web_search"], slow)
      check preparePtcWorkspace(fs, ws, "tok").isOk
      writeReq(ws, "r1", "tok", "web_search", "{}")
      let poll = ptcPollLoop(bridge, fs, ws / ".ptc")
      var spins = 0
      while not bridge.polling and spins < 200:
        waitFor sleepAsync(milliseconds(10))
        inc spins
      check bridge.polling
      bridge.stopped = true
      discard waitFor poll.withTimeout(milliseconds(3000))
      check calls[] == 1
      check readResp(ws, "r1").ok
      check readResp(ws, "r1").result == "lento"

    test "state persists across one-shot runs, outside the cleaned rpc dir":
      if findExe("python3").len == 0:
        echo "skip: python3 indisponível"
        return
      let ws = freshWs("state")
      let fs = newFsAdapter()
      let calls = new int
      let bridge = newPtcBridge("tok", @["read_file"], fakeDispatchFactory(calls))
      check preparePtcWorkspace(fs, ws, "tok").isOk
      proc runScript(name, body: string): string =
        ## Via arquivo, não pipe: ler depois do waitForExit travaria se o
        ## filho enchesse o buffer do pipe antes de sair (review no #384).
        writeFile(ws / name, body)
        let child = startProcess("/bin/sh", args = @["-c",
          "python3 " & name & " > out.txt 2>&1"], workingDir = ws,
          options = {poUsePath})
        let code = child.waitForExit(15000)
        check code == 0
        child.close()
        result = readFile(ws / "out.txt")
      let first = runScript("s1.py", """
import sys
sys.path.insert(0, '.ptc')
from donkey_tools import tools
tools.state['total'] = 41
print('ok')
""")
      check first.strip() == "ok"
      let second = runScript("s2.py", """
import sys
sys.path.insert(0, '.ptc')
from donkey_tools import tools
tools.state['total'] = tools.state.get('total', 0) + 1
print(tools.state['total'])
""")
      check second.strip() == "42"
      cleanupPtcWorkspace(fs, ws / ".ptc")
      check fileExists(ws / ".ptc-state" / "state.json")
      check not dirExists(ws / ".ptc")

    test "the stub recreates a missing .ptc-state dir on save":
      if findExe("python3").len == 0:
        echo "skip: python3 indisponível"
        return
      let ws = freshWs("state-missing")
      let fs = newFsAdapter()
      check preparePtcWorkspace(fs, ws, "tok").isOk
      removeDir(ws / ".ptc-state")
      writeFile(ws / "s.py", """
import sys
sys.path.insert(0, '.ptc')
from donkey_tools import tools
tools.state['total'] = 7
print('ok')
""")
      let child = startProcess("/bin/sh", args = @["-c",
        "python3 s.py > out.txt 2>&1"], workingDir = ws, options = {poUsePath})
      let code = child.waitForExit(15000)
      child.close()
      check code == 0
      check readFile(ws / "out.txt").strip() == "ok"
      check fileExists(ws / ".ptc-state" / "state.json")

    test "a symlinked .ptc, requests or responses directory is refused":
      ## O script do sandbox escreve no workspace: se um desses caminhos virar
      ## symlink, a varredura seguiria para fora do workspace. lstat recusa.
      for name in ["ptc", "requests", "responses"]:
        let ws = freshWs("symlink-" & name)
        let fs = newFsAdapter()
        let calls = new int
        let bridge = newPtcBridge("tok", @["web_search"], fakeDispatchFactory(calls))
        check preparePtcWorkspace(fs, ws, "tok").isOk
        let outside = ws / "fora"
        createDir(outside / "requests")
        createDir(outside / "responses")
        case name
        of "ptc":
          removeDir(ws / ".ptc")
          createSymlink(outside, ws / ".ptc")
        of "requests":
          removeDir(ws / ".ptc" / "requests")
          createSymlink(outside / "requests", ws / ".ptc" / "requests")
        else:
          removeDir(ws / ".ptc" / "responses")
          createSymlink(outside / "responses", ws / ".ptc" / "responses")
        writeReqAt(ws / ".ptc" / "requests", "r1", "tok", "web_search", "{}")
        check (waitFor bridge.ptcPollOnce(fs, ws / ".ptc")) == 0
        check calls[] == 0
        check not fileExists(outside / "responses" / "r1.json")
        check fileExists(ws / ".ptc" / "requests" / "r1.json")

    test "a predictable .tmp symlink in responses cannot redirect the answer":
      ## O temporário previsível <id>.json.tmp deixava o script symlinká-lo
      ## para um arquivo fora do workspace: a resposta era escrita no alvo.
      let ws = freshWs("tmp-symlink")
      let fs = newFsAdapter()
      let calls = new int
      let bridge = newPtcBridge("tok", @["web_search"], fakeDispatchFactory(calls))
      check preparePtcWorkspace(fs, ws, "tok").isOk
      let victim = ws / "vitima.txt"
      writeFile(victim, "original")
      createSymlink(victim, ws / ".ptc" / "responses" / "r1.json.tmp")
      writeReq(ws, "r1", "tok", "web_search", "{}")
      check (waitFor bridge.ptcPollOnce(fs, ws / ".ptc")) == 1
      check readFile(victim) == "original"
      check readResp(ws, "r1").ok

    test "an oversized request is refused and removed, never dispatched":
      let ws = freshWs("oversized")
      let fs = newFsAdapter()
      let calls = new int
      let bridge = newPtcBridge("tok", @["web_search"], fakeDispatchFactory(calls))
      check preparePtcWorkspace(fs, ws, "tok").isOk
      ## JSON válido e gigante: sem teto ele seria lido inteiro e despachado.
      writeReq(ws, "big", "tok", "web_search",
               "{\"query\":\"" & repeat('x', 1_100_000) & "\"}")
      check (waitFor bridge.ptcPollOnce(fs, ws / ".ptc")) == 1
      check calls[] == 0
      check not fileExists(ws / ".ptc" / "requests" / "big.json")
      let resp = readResp(ws, "big")
      check not resp.ok
      check "recusada" in resp.error or "excede" in resp.error

    test "one scan processes a bounded number of requests":
      let ws = freshWs("many")
      let fs = newFsAdapter()
      let calls = new int
      let bridge = newPtcBridge("tok", @["web_search"], fakeDispatchFactory(calls),
                                maxCalls = 1000)
      check preparePtcWorkspace(fs, ws, "tok").isOk
      for i in 0 ..< 200:
        writeReq(ws, "r" & $i, "tok", "web_search", "{}")
      let first = waitFor bridge.ptcPollOnce(fs, ws / ".ptc")
      check first > 0
      check first < 200            ## um lote por varredura, não a fila inteira
      check calls[] == first
      check countRequests(ws) == 200 - first
      let second = waitFor bridge.ptcPollOnce(fs, ws / ".ptc")
      check second > 0
      check countRequests(ws) == 200 - first - second

when isMainModule:
  runTests()
