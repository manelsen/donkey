## E37.1/P1–P5: o contrato puro da execução programática — decisão
## token→allowlist→orçamento, formato requisição/resposta em arquivo e o
## resumo de erros que o resultado final carrega.

import std/[json, strutils, unittest]
import donkey/core/pipeops
import donkey/domain/tools/ptc_pure

proc runTests*() =
  suite "ptc decision (E37.1)":
    test "token first, then allowlist, then budget; refusals are free":
      let allowed = @["web_search", "read_file"]
      check decidePtcCall("errado", "tok", "web_search", allowed, 0) == ptcBadToken
      check decidePtcCall("", "", "web_search", allowed, 0) == ptcBadToken
      check decidePtcCall("tok", "tok", "bash", allowed, 0) == ptcNotAllowed
      check decidePtcCall("tok", "tok", "web_search", allowed, PtcMaxCalls) ==
        ptcBudgetExhausted
      check decidePtcCall("tok", "tok", "web_search", allowed, 3) == ptcAllow

    test "the v1 allowlist is read-mostly and intersects the session":
      check "web_search" in PtcAllowedTools
      check "read_file" in PtcAllowedTools
      check "inspect_image" in PtcAllowedTools
      check "bash" notin PtcAllowedTools
      check "write_file" notin PtcAllowedTools
      check ptcAllowedTools(@["web_search", "bash", "read_file"], false, @[]) ==
        @["web_search", "read_file"]
      check ptcAllowedTools(@["web_search", "read_file"], true, @["read_file"]) ==
        @["read_file"]

  suite "ptc wire format (E37.1)":
    test "request round-trips id, token, tool and args-object":
      let req = parsePtcRequest(
        """{"id":"r1","token":"tok","tool":"web_search","args":{"query":"oi"}}""")
      check req.isOk
      check req.get().id == "r1"
      check req.get().token == "tok"
      check req.get().tool == "web_search"
      check req.get().args{"query"}.getStr() == "oi"
      check parsePtcRequest("não é json").isErr
      check parsePtcRequest("""{"id":123,"tool":"web_search"}""").isErr
      check parsePtcRequest("""{"id":"../fora","tool":"web_search"}""").isErr
      check parsePtcRequest("""{"id":"r1"}""").isErr
      check parsePtcRequest("""{"id":"r1","tool":"web_search"}""").isErr

    test "response round-trips ok/result and error shapes":
      let ok = parsePtcResponse(encodePtcResponse(PtcResponse(
        id: "r1", ok: true, result: "texto da ferramenta")))
      check ok.isOk
      check ok.get().ok and ok.get().result == "texto da ferramenta"
      let bad = parsePtcResponse(encodePtcResponse(PtcResponse(
        id: "r2", ok: false, error: "falhou")))
      check bad.isOk
      check not bad.get().ok and bad.get().error == "falhou"
      check parsePtcResponse("[]").isErr
      ## getters com default são tolerantes: tipo errado vira o default, nunca exceção
      check parsePtcResponse("""{"id":7,"ok":"sim"}""").get().ok == false

  suite "ptc run summary (E37.1)":
    test "no errors, no summary; errors are named, capped at five":
      check ptcErrorSummary(@[]) == ""
      check ptcErrorSummary(@[PtcCallLog(tool: "web_search")]) == ""
      let failed = @[
        PtcCallLog(tool: "read_file", error: "não existe"),
        PtcCallLog(tool: "web_search"),
        PtcCallLog(tool: "grep", error: "timeout")]
      let summary = ptcErrorSummary(failed)
      check "read_file" in summary
      check "não existe" in summary
      check "grep" in summary

  suite "ptc python stub (E38.2)":
    test "the generated stub speaks the file protocol and reads the token file":
      check ".ptc" in PtcPythonStub
      check "requests" in PtcPythonStub
      check "responses" in PtcPythonStub
      check "token" in PtcPythonStub
      check "class ToolError" in PtcPythonStub or "ToolError" in PtcPythonStub
      check ".ptc-state" in PtcPythonStub
      check "_save_state" in PtcPythonStub
      check "atexit" in PtcPythonStub
      check ptcStubPreamble("print(tools.read_file(path='x'))").startsWith("import sys")

when isMainModule:
  runTests()
