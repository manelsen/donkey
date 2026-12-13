## E13.4: A2A's client side — the agents Donkey may delegate to, and the wire.

import std/[json, strutils, unittest]
import donkey/core/pipeops
import donkey/domain/a2a/a2a_client_pure

const FixtureDir = "tests/fixtures/a2a/"

proc fixtureResponses(file: string): (JsonNode, seq[string]) =
  ## (cabeçalho, corpos de resposta na ordem) de uma fixture gravada pelo
  ## SDK oficial (E15.1/R-I3: cada caso aponta para o arquivo gravado).
  let doc = parseJson(readFile(FixtureDir & file))
  var bodies: seq[string]
  for ex in doc["exchanges"]:
    bodies.add $ex["response"]["body"]
  (doc, bodies)

proc runTests*() =
  suite "a2a client — the allowed agents":
    test "[[a2a.agents]]: name, url, token_env":
      let cfg = %*{"agents": [
        {"name": "planner", "url": "https://p.example/a2a/", "token_env": "A2A_PLANNER_TOKEN",
         "description": "Planeja viagens"},
        {"name": "local", "url": "http://127.0.0.1:9000/a2a", "token_env": "A2A_LOCAL"}]}
      let agents = parseA2aAgents(cfg)
      check agents.isOk and agents.get.len == 2
      check agents.get[0].url == "https://p.example/a2a"
      check agents.get[0].description == "Planeja viagens"
      check agents.get[1].host == "127.0.0.1"

    test "timeout_sec: por agente, padrão 120, teto 600 recusado no carregamento":
      let cfg = %*{"agents": [
        {"name": "lento", "url": "https://p.example/a2a", "token_env": "T", "timeout_sec": 300},
        {"name": "padrao", "url": "https://p.example/a2a", "token_env": "T"}]}
      let agents = parseA2aAgents(cfg)
      check agents.isOk
      check agents.get[0].timeoutSec == 300
      check agents.get[1].timeoutSec == DefaultA2aTimeoutSec
      check DefaultA2aTimeoutSec == 120
      check parseA2aAgents(%*{"agents": [{"name": "x", "url": "https://p.example/a2a",
        "token_env": "T", "timeout_sec": 601}]}).isErr
      check parseA2aAgents(%*{"agents": [{"name": "x", "url": "https://p.example/a2a",
        "token_env": "T", "timeout_sec": -1}]}).isErr
      ## Não-inteiro é erro de carga, nunca exceção (review do PR #315):
      check parseA2aAgents(%*{"agents": [{"name": "x", "url": "https://p.example/a2a",
        "token_env": "T", "timeout_sec": "300"}]}).isErr
      check parseA2aAgents(%*{"agents": [{"name": "x", "url": "https://p.example/a2a",
        "token_env": "T", "timeout_sec": 300.5}]}).isErr

    test "what is refused: plain http away from loopback, no token, a bad or repeated name":
      check parseA2aAgents(%*{"agents": [{"name": "x", "url": "http://p.example/a2a", "token_env": "T"}]}).isErr
      check parseA2aAgents(%*{"agents": [{"name": "x", "url": "https://p.example/a2a"}]}).isErr
      check parseA2aAgents(%*{"agents": [{"name": "Com Espaço", "url": "https://p/a2a", "token_env": "T"}]}).isErr
      let twice = %*{"agents": [{"name": "x", "url": "https://a/a2a", "token_env": "T"},
                                {"name": "x", "url": "https://b/a2a", "token_env": "U"}]}
      check parseA2aAgents(twice).isErr
      check parseA2aAgents(%*{}).get.len == 0

  suite "a2a client — the wire":
    test "SendMessage in v1.0, message/send in v0.3":
      let v1 = parseJson(sendRequest("oi", "m1", legacy = false))
      check v1["method"].getStr == "SendMessage"
      check v1["params"]["message"]["role"].getStr == "ROLE_USER"
      check v1["params"]["message"]["parts"][0]["text"].getStr == "oi"
      let v03 = parseJson(sendRequest("oi", "m1", legacy = true))
      check v03["method"].getStr == "message/send"
      check v03["params"]["message"]["role"].getStr == "user"
      check v03["params"]["message"]["parts"][0]["kind"].getStr == "text"
      check parseJson(getTaskRequest("t1", legacy = false))["method"].getStr == "GetTask"
      check parseJson(getTaskRequest("t1", legacy = true))["method"].getStr == "tasks/get"

    test "a finished v1.0 task: its artifacts' text":
      let body = $(%*{"jsonrpc": "2.0", "id": 1, "result": {"task": {"id": "t1",
        "status": {"state": "TASK_STATE_COMPLETED"},
        "artifacts": [{"parts": [{"text": "plano pronto"}]}]}}})
      let o = parseOutcome(body)
      check o.isOk and o.get.done and not o.get.failed and o.get.text == "plano pronto"

    test "a v0.3 task, a direct message, a task still working":
      let old = $(%*{"jsonrpc": "2.0", "id": 1, "result": {"kind": "task", "id": "t2",
        "status": {"state": "completed", "message": {"parts": [{"kind": "text", "text": "ok"}]}}}})
      check parseOutcome(old).get.text == "ok"
      let msg = $(%*{"jsonrpc": "2.0", "id": 1, "result": {"message": {"role": "ROLE_AGENT",
        "parts": [{"text": "direto"}]}}})
      check parseOutcome(msg).get.done and parseOutcome(msg).get.text == "direto"
      let working = $(%*{"jsonrpc": "2.0", "id": 1, "result": {"task": {"id": "t3",
        "status": {"state": "TASK_STATE_WORKING"}}}})
      let w = parseOutcome(working).get
      check not w.done and w.taskId == "t3"

    test "failed or rejected tasks, input-required, and JSON-RPC errors":
      let failed = $(%*{"jsonrpc": "2.0", "id": 1, "result": {"task": {"id": "t",
        "status": {"state": "TASK_STATE_FAILED", "message": {"parts": [{"text": "sem acesso"}]}}}}})
      let f = parseOutcome(failed).get
      check f.done and f.failed and "sem acesso" in f.text
      let asks = $(%*{"jsonrpc": "2.0", "id": 1, "result": {"task": {"id": "t",
        "status": {"state": "TASK_STATE_INPUT_REQUIRED", "message": {"parts": [{"text": "qual data?"}]}}}}})
      let a = parseOutcome(asks).get
      check a.done and not a.failed and "qual data?" in a.text   ## the question comes back as the answer
      let unknown = $(%*{"jsonrpc": "2.0", "id": 1, "error": {"code": -32601, "message": "Method not found"}})
      check parseOutcome(unknown).isErr and isMethodNotFound(unknown)
      check parseOutcome("<html>").isErr

  suite "a2a client — recorded wire (E15.1)":
    ## As respostas abaixo são gravações do SDK oficial (dev/a2a), não
    ## JSON escrito à mão a partir da especificação.

    test "v1.0 recorded: finished, failed and direct-message outcomes":
      let (hdr, hello) = fixtureResponses("v1.0-1.4.1-hello.json")
      check hdr["sdk"].getStr.contains("a2a-sdk==")
      check hdr["protocol_version"].getStr == "1.0"
      let done = parseOutcome(hello[0]).get
      check done.done and not done.failed and done.text == "echo: hello"

      let (_, fail) = fixtureResponses("v1.0-1.4.1-fail.json")
      let f = parseOutcome(fail[0]).get
      check f.done and f.failed and "simulated failure" in f.text

      let (_, direct) = fixtureResponses("v1.0-1.4.1-direct.json")
      let d = parseOutcome(direct[0]).get
      check d.done and d.text == "direct reply: direct please"

    test "v1.0 recorded: working, then polling to done":
      let (_, slow) = fixtureResponses("v1.0-1.4.1-slow.json")
      check slow.len > 2
      var outcome = parseOutcome(slow[0]).get
      check not outcome.done and outcome.taskId.len > 0
      var answered = ""
      for body in slow[1 .. ^1]:
        outcome = parseOutcome(body).get
        check outcome.taskId == parseOutcome(slow[0]).get.taskId
        if outcome.done:
          answered = outcome.text
          break
      check answered == "slow reply: slow please"

    test "v0.3 recorded: finished, failed, direct and polling":
      let (_, hello) = fixtureResponses("v0.3-1.4.1-hello.json")
      check parseOutcome(hello[0]).get.text == "echo: hello"
      let (_, fail) = fixtureResponses("v0.3-1.4.1-fail.json")
      let f = parseOutcome(fail[0]).get
      check f.done and f.failed and "simulated failure" in f.text
      let (_, direct) = fixtureResponses("v0.3-1.4.1-direct.json")
      check parseOutcome(direct[0]).get.text == "direct reply: direct please"
      let (_, slow) = fixtureResponses("v0.3-1.4.1-slow.json")
      check not parseOutcome(slow[0]).get.done
      check parseOutcome(slow[^1]).get.text == "slow reply: slow please"

    test "recorded refusal: a 0.3-only server refuses SendMessage with -32601":
      let (hdr, refusal) = fixtureResponses("v0.3-0.3.26-refusal.json")
      check hdr["sdk"].getStr == "a2a-sdk==0.3.26"
      check parseOutcome(refusal[0]).isErr
      check isMethodNotFound(refusal[0])

  suite "a2a client — the tool":
    test "its schema offers only the configured agents; its description says what each does":
      let agents = @[A2aAgent(name: "planner", description: "Planeja viagens"),
                     A2aAgent(name: "local")]
      let schema = parseJson(delegateToolSchema(agents))
      check schema["properties"]["agent"]["enum"] == %["planner", "local"]
      check schema["required"] == %["agent", "task"]
      let d = delegateToolDescription(agents)
      check "planner: Planeja viagens" in d and "local" in d
      check DelegateToolName == "delegate_to_agent"

    test "the approval shows the agent and the whole task":
      let s = delegateSummary(A2aAgent(name: "planner", url: "https://p.example/a2a"), "reserve um hotel")
      check "planner" in s and "https://p.example/a2a" in s and "reserve um hotel" in s

when isMainModule:
  runTests()
