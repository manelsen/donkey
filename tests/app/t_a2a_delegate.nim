## E13.4: delegate_to_agent — only listed agents, always approved, the task
## sent as approved, the answer brought back (v1.0, or v0.3 when the agent
## answers "method not found").

import std/[json, strutils, unittest]
import chronos
import donkey/adapters/filesystem/fs_adapter
import donkey/app/native_tools
import donkey/app/session_state
import donkey/app/offloop_io
import donkey/app/approval_runtime
import donkey/app/credential_runtime
import donkey/config/environment
import donkey/core/pipeops
import donkey/core/log
import donkey/core/security/approval
import donkey/ports/approval
import donkey/core/types
import donkey/domain/message
import donkey/domain/a2a/a2a_client_pure
import donkey/ports/http

var gSent {.threadvar.}: seq[(string, string, string, seq[string])]  ## url, body, auth, allowHosts
var gTimeouts {.threadvar.}: seq[int]
var gAnswers {.threadvar.}: seq[string]
var gDecision {.threadvar.}: ApprovalStatus
var gSummaries {.threadvar.}: seq[string]

proc fakePost(url, body: string; headers: seq[HttpHeader]; allowHosts: seq[string];
                timeoutSec: int):
    Future[Result[HttpResponse, string]] {.async: (raises: []).} =
  gTimeouts.add timeoutSec
  var auth = ""
  for (k, v) in headers:
    if k == "Authorization": auth = v
  gSent.add((url, body, auth, allowHosts))
  var answer = if gAnswers.len > 0: gAnswers[0] else: "{}"
  if gAnswers.len > 1: gAnswers.delete(0)
  var status = 200
  if answer.len > 4 and answer[3] == '|':   ## "404|body": another status
    status = (ord(answer[0]) - ord('0')) * 100 + (ord(answer[1]) - ord('0')) * 10 +
             (ord(answer[2]) - ord('0'))
    answer = answer[4 .. ^1]
  return ok(HttpResponse(status: status, body: answer))

const Planner = A2aAgent(name: "planner", url: "https://p.example/a2a", tokenEnv: "A2A_PLANNER_TOKEN",
                         host: "p.example", description: "Planeja viagens")

proc task(state: string; text = ""; id = "t1"): string =
  var t = %*{"id": id, "status": {"state": state}}
  if text.len > 0: t["artifacts"] = %*[{"parts": [{"text": text}]}]
  $(%*{"jsonrpc": "2.0", "id": 1, "result": {"task": t}})

proc prepare(answers: openArray[string]; decision = apsApproved; token = "tok-planner";
             standing = StandingApprovalPort()) =
  gSent = @[]
  gSummaries = @[]
  gAnswers = @answers
  gDecision = decision
  useOffLoopIo(OffLoopIo(httpPost: fakePost))
  useCredentials(environmentOf({"A2A_PLANNER_TOKEN": token}))
  useA2aAgents(@[Planner])
  configureApprovalService(ApprovalStorePort(
    create: proc(userId: string; channel: string; toolName, summary: string;
                 ttlMs: int64): Result[ApprovalRequest, string] {.gcsafe, raises: [].} =
      gSummaries.add summary
      ok(ApprovalRequest(id: "abcdefgh", userId: userId, channel: channel, toolName: toolName,
                         summary: summary, createdAtMs: 0, expiresAtMs: 60_000, status: apsPending)),
    status: proc(id: string): Result[ApprovalStatus, string] {.gcsafe, raises: [].} = ok(gDecision),
    decide: proc(id, userId: string; approved: bool; admin: bool): Result[void, string] {.gcsafe, raises: [].} = ok(),
    listPending: proc(userId: string): Result[seq[ApprovalRequest], string] {.gcsafe, raises: [].} =
      ok(newSeq[ApprovalRequest]())), @[], 300.0, standing)

proc call(input: JsonNode): NativeToolResult =
  let ctx = NativeCtx(uid: UserId("ana"), channel: ckTelegram, fs: newFsAdapter(),
                      outbox: newAsyncQueue[OutboundMessage](8), approval: currentApprovalService(),
                      log: newLogger("t_a2a_delegate", lvlError))
  waitFor executeNativeTool(ToolCallRequest(id: "1", name: DelegateToolName, inputJson: $input),
                            ctx, newSessionState(), @[])

let ask = %*{"agent": "planner", "task": "reserve um hotel em Lisboa"}

proc recordedResponses(file: string): seq[string] =
  ## Corpos de resposta de uma fixture gravada pelo SDK oficial (E15.1).
  let doc = parseJson(readFile("tests/fixtures/a2a/" & file))
  result = @[]
  for ex in doc["exchanges"]:
    result.add $ex["response"]["body"]

proc runTests*() =
  suite "delegate_to_agent (E13.4)":
    test "approved: the task goes as shown, with the agent's token, to its host only":
      prepare([task("TASK_STATE_COMPLETED", "Hotel reservado.")])
      let r = call(ask)
      check "Hotel reservado." in r.text
      check gSummaries.len == 1 and gSummaries[0].endsWith("reserve um hotel em Lisboa")
      check gSent.len == 1
      check gSent[0][0] == "https://p.example/a2a" and gSent[0][2] == "Bearer tok-planner"
      check gSent[0][3] == @["p.example"]
      let sent = parseJson(gSent[0][1])
      check sent["method"].getStr == "SendMessage"
      check sent["params"]["message"]["parts"][0]["text"].getStr == "reserve um hotel em Lisboa"

    test "denied: nothing is sent":
      prepare([task("TASK_STATE_COMPLETED", "x")], decision = apsDenied)
      let r = call(ask)
      check gSent.len == 0 and "negad" in r.text.toLowerAscii

    test "an agent not in [[a2a.agents]] is refused, without asking":
      prepare([task("TASK_STATE_COMPLETED", "x")])
      let r = call(%*{"agent": "outro", "task": "oi"})
      check gSent.len == 0 and gSummaries.len == 0 and "planner" in r.text

    test "without the agent's token nothing is asked or sent, and the variable is named":
      prepare([task("TASK_STATE_COMPLETED", "x")], token = "")
      let r = call(ask)
      check gSent.len == 0 and gSummaries.len == 0 and "A2A_PLANNER_TOKEN" in r.text

    test "a v0.3 agent: method not found, then message/send":
      prepare([$(%*{"jsonrpc": "2.0", "id": 1, "error": {"code": -32601, "message": "Method not found"}}),
               $(%*{"jsonrpc": "2.0", "id": 1, "result": {"kind": "task", "id": "t9",
                    "status": {"state": "completed", "message": {"parts": [{"kind": "text", "text": "ok"}]}}}})])
      let r = call(ask)
      check r.text.contains("ok") and gSent.len == 2
      check parseJson(gSent[1][1])["method"].getStr == "message/send"
      check gSummaries.len == 1   ## one approval for the one task

    test "a v0.3 agent that refuses SendMessage with HTTP 404: message/send then":
      prepare(["404|Not Found",
               $(%*{"jsonrpc": "2.0", "id": 1, "result": {"kind": "task", "id": "t9",
                    "status": {"state": "completed", "message": {"parts": [{"kind": "text", "text": "ok"}]}}}})])
      let r = call(ask)
      check "ok" in r.text and gSent.len == 2
      check parseJson(gSent[1][1])["method"].getStr == "message/send"

    test "a wrong URL: both tries fail, and the first refusal is what is told":
      prepare(["404|Not Found", "404|Not Found"])
      let r = call(ask)
      check gSent.len == 2 and "404" in r.text

    test "still working: asked again until it finishes":
      prepare([task("TASK_STATE_WORKING"), task("TASK_STATE_COMPLETED", "pronto")])
      let r = call(ask)
      check "pronto" in r.text and gSent.len == 2
      let poll = parseJson(gSent[1][1])
      check poll["method"].getStr == "GetTask" and poll["params"]["id"].getStr == "t1"

    test "recorded v1.0 slow exchange: working answers are polled to done":
      let slow = recordedResponses("v1.0-1.4.1-slow.json")
      prepare([slow[0], slow[1], slow[^1]])
      let r = call(ask)
      check "slow reply: slow please" in r.text
      check gSent.len == 3
      check parseJson(gSent[1][1])["method"].getStr == "GetTask"
      check parseJson(gSent[2][1])["method"].getStr == "GetTask"
      check parseJson(gSent[1][1])["params"]["id"].getStr ==
            parseOutcome(slow[0]).get.taskId

    test "recorded refusal then recorded v0.3 answer: legacy fallback":
      let refusal = recordedResponses("v0.3-0.3.26-refusal.json")
      let hello = recordedResponses("v0.3-1.4.1-hello.json")
      prepare([refusal[0], hello[0]])
      let r = call(ask)
      check "echo: hello" in r.text
      check gSent.len == 2
      check parseJson(gSent[0][1])["method"].getStr == "SendMessage"
      check parseJson(gSent[1][1])["method"].getStr == "message/send"
      check gSummaries.len == 1   ## uma aprovação, dois fios

    test "recorded refusal then recorded v0.3 slow exchange: polled with tasks/get":
      let refusal = recordedResponses("v0.3-0.3.26-refusal.json")
      let slow = recordedResponses("v0.3-1.4.1-slow.json")
      prepare([refusal[0], slow[0], slow[^1]])
      let r = call(ask)
      check "slow reply: slow please" in r.text
      check gSent.len == 3
      check parseJson(gSent[1][1])["method"].getStr == "message/send"
      check parseJson(gSent[2][1])["method"].getStr == "tasks/get"

    test "the agent's timeout_sec reaches the post":
      prepare([task("TASK_STATE_COMPLETED", "ok")])
      useA2aAgents(@[A2aAgent(name: "planner", url: "https://p.example/a2a",
                              tokenEnv: "A2A_PLANNER_TOKEN", host: "p.example",
                              timeoutSec: 45)])
      gTimeouts = @[]
      let r = call(ask)
      check "ok" in r.text
      check gTimeouts == @[45]

    test "a standing approval for the agent skips the ask (E21.2)":
      let standing = StandingApprovalPort(
        has: proc(userId, key: string): bool {.gcsafe, raises: [].} =
          userId == "ana" and key == "a2a:planner",
        grant: proc(userId, key: string): Result[void, string] {.gcsafe, raises: [].} = ok(),
        revoke: proc(userId, key: string): Result[void, string] {.gcsafe, raises: [].} = ok(),
        list: proc(userId: string): seq[string] {.gcsafe, raises: [].} = @[])
      prepare([task("TASK_STATE_COMPLETED", "feito")], standing = standing)
      let r = call(ask)
      check "feito" in r.text
      check gSummaries.len == 0   ## ninguém perguntou: a permissão já estava de pé

    test "a failed task is reported as such":
      prepare([task("TASK_STATE_FAILED", "sem quartos")])
      let r = call(ask)
      check "failed" in r.text and "sem quartos" in r.text

when isMainModule:
  runTests()
