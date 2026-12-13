import std/[options, os, strutils, unittest]
import chronos
import chronos/asyncsync
import donkey/app/approval_runtime
import donkey/app/session_manager
import donkey/core/commands/command_routing
import donkey/adapters/state/approval_store
import donkey/core/log
import donkey/core/pipeops
import donkey/core/security/approval
import donkey/core/types
import donkey/domain/message
import donkey/ports/approval

const ApprovalRuntimeTmp = "/tmp/donkey_approval_runtime_tests"
let approvalLog = newLogger("test.approval", lvlError)

proc runTests*() =
  suite "approval runtime":

    test "policy defaults and opt-out":
      check "bash" in parseApprovalTools("")
      check "edit_file" in parseApprovalTools("")
      check "execute_code" in parseApprovalTools("")
      check parseApprovalTools("none").len == 0
      check parseApprovalTools("bash, rm ,bash") == @["bash", "rm"]

    test "wildcard policy covers native, MCP and skill tools":
      configureApprovalService(ApprovalStorePort(), @["*"])
      defer: resetApprovalService()
      check requiresApproval("bash")
      check requiresApproval("mcp_github_create_issue")
      check requiresApproval(currentApprovalService(), "some_skill_tool")

    test "MCP input summaries are full or rejected":
      check approvalInputSummary("""{"query":"x"}""") == """{"query":"x"}"""
      check approvalInputSummary(repeat("x", 1600)).len == 0

    test "chat commands decide and poll":
      removeDir(ApprovalRuntimeTmp / "chat")
      let store = newApprovalStore(ApprovalRuntimeTmp / "chat" / "approvals.json")
      configureApprovalService(store.toApprovalPort(), @["bash"])
      defer: resetApprovalService()

      let request = store.create("u1", "telegram", "bash", "rm -rf x", 60_000, epochMs()).get()
      let wrong = tryHandleApprovalInput(UserId("u2"), "/approve " & request.id)
      check wrong.isSome
      check "another user" in wrong.get()
      check store.status(request.id).get() == apsPending

      let approved = tryHandleApprovalInput(UserId("u1"), "/approve " & request.id)
      check approved.isSome
      check approved.get().contains("Aprovado")
      check store.status(request.id).get() == apsApproved

    test "poll lists pending requests":
      removeDir(ApprovalRuntimeTmp / "poll")
      let store = newApprovalStore(ApprovalRuntimeTmp / "poll" / "approvals.json")
      configureApprovalService(store.toApprovalPort(), @["bash"])
      defer: resetApprovalService()

      let request = store.create("u1", "telegram", "bash", "ls", 60_000, epochMs()).get()
      let poll = tryHandleApprovalInput(UserId("u1"), "/poll")
      check poll.isSome
      check request.id in poll.get()

    test "inline callback data approves":
      removeDir(ApprovalRuntimeTmp / "callback")
      let store = newApprovalStore(ApprovalRuntimeTmp / "callback" / "approvals.json")
      configureApprovalService(store.toApprovalPort(), @["bash"])
      defer: resetApprovalService()

      let request = store.create("u1", "slack", "bash", "ls", 60_000, epochMs()).get()
      let reply = tryHandleApprovalInput(
        UserId("u1"), approvalCallbackData(request.id, true))
      check reply.isSome
      check store.status(request.id).get() == apsApproved

    test "requestAndWait returns approved and emits a message":
      var statusCalls = 0
      let fake = ApprovalStorePort(
        create: proc(userId: string; channel: string; toolName, summary: string;
                     ttlMs: int64): Result[ApprovalRequest, string] {.gcsafe, raises: [].} =
          ok(ApprovalRequest(id: "abcdefgh", userId: userId, channel: channel,
                             toolName: toolName, summary: summary,
                             createdAtMs: 0, expiresAtMs: 60_000,
                             status: apsPending)),
        status: proc(id: string): Result[ApprovalStatus, string] {.gcsafe, raises: [].} =
          {.cast(gcsafe).}:
            inc statusCalls
          ok(apsApproved),
        decide: proc(id, userId: string; approved: bool;
                     admin: bool): Result[void, string] {.gcsafe, raises: [].} =
          ok(),
        listPending: proc(userId: string): Result[seq[ApprovalRequest], string] {.gcsafe, raises: [].} =
          ok(newSeq[ApprovalRequest]()),
      )
      configureApprovalService(fake, @["bash"])
      defer: resetApprovalService()

      let outbox = newAsyncQueue[OutboundMessage](4)
      let decision = waitFor requestAndWait(
        currentApprovalService(), UserId("u1"), ckTelegram, outbox,
        "bash", "ls", approvalLog)
      check decision == adApproved
      check outbox.len == 1
      check statusCalls >= 1

    test "the message starts with the essential, then how to answer (E20.4)":
      let fake = ApprovalStorePort(
        create: proc(userId: string; channel: string; toolName, summary: string;
                     ttlMs: int64): Result[ApprovalRequest, string] {.gcsafe, raises: [].} =
          ok(ApprovalRequest(id: "abcdefgh", userId: userId, channel: channel,
                             toolName: toolName, summary: summary,
                             createdAtMs: 0, expiresAtMs: 60_000,
                             status: apsPending)),
        status: proc(id: string): Result[ApprovalStatus, string] {.gcsafe, raises: [].} =
          ok(apsApproved),
        decide: proc(id, userId: string; approved: bool;
                     admin: bool): Result[void, string] {.gcsafe, raises: [].} = ok(),
        listPending: proc(userId: string): Result[seq[ApprovalRequest], string] {.gcsafe, raises: [].} =
          ok(@[ApprovalRequest(id: "abcdefgh", userId: userId, channel: "telegram",
                                toolName: "bash", summary: "{\"command\":\"ls\"}",
                                createdAtMs: 0, expiresAtMs: 60_000,
                                status: apsPending)]),
      )
      configureApprovalService(fake, @["bash"])
      defer: resetApprovalService()
      let outbox = newAsyncQueue[OutboundMessage](4)
      discard waitFor requestAndWait(currentApprovalService(), UserId("u1"),
                                     ckTelegram, outbox, "bash", "ls -la /tmp",
                                     approvalLog)
      let sent = waitFor outbox.get()
      let lines = sent.text.splitLines
      check lines[0].startsWith("Executar")
      check lines[1] == "Responda sim ou não."
      check "ls -la /tmp" in sent.text
      check "/approve abcdefgh" in sent.text

    test "a group request goes to the private chat; the group only gets a notice (E20.5)":
      let fake = ApprovalStorePort(
        create: proc(userId: string; channel: string; toolName, summary: string;
                     ttlMs: int64): Result[ApprovalRequest, string] {.gcsafe, raises: [].} =
          ok(ApprovalRequest(id: "abcdefgh", userId: userId, channel: channel,
                             toolName: toolName, summary: summary,
                             createdAtMs: 0, expiresAtMs: 60_000,
                             status: apsPending)),
        status: proc(id: string): Result[ApprovalStatus, string] {.gcsafe, raises: [].} =
          ok(apsApproved),
        decide: proc(id, userId: string; approved: bool;
                     admin: bool): Result[void, string] {.gcsafe, raises: [].} = ok(),
        listPending: proc(userId: string): Result[seq[ApprovalRequest], string] {.gcsafe, raises: [].} =
          ok(@[ApprovalRequest(id: "abcdefgh", userId: userId, channel: "telegram",
                                toolName: "bash", summary: "ls",
                                createdAtMs: 0, expiresAtMs: 60_000,
                                status: apsPending)]),
      )
      configureApprovalService(fake, @["bash"])
      defer: resetApprovalService()
      let outbox = newAsyncQueue[OutboundMessage](4)
      discard waitFor requestAndWait(currentApprovalService(), UserId("u1"),
                                     ckTelegram, outbox, "bash", "ls -la",
                                     approvalLog, isGroup = true, dmTarget = "42")
      check outbox.len == 2
      let approval = waitFor outbox.get()
      check approval.directChatId == "42"
      check "Executar" in approval.text
      let notice = waitFor outbox.get()
      check notice.directChatId == ""
      check "privado" in notice.text

    test "an editor's turn: the request carries the turn's token, to reach its stream (E10.4)":
      let fake = ApprovalStorePort(
        create: proc(userId: string; channel: string; toolName, summary: string;
                     ttlMs: int64): Result[ApprovalRequest, string] {.gcsafe, raises: [].} =
          ok(ApprovalRequest(id: "abcdefgh", userId: userId, channel: channel,
                             toolName: toolName, summary: summary,
                             createdAtMs: 0, expiresAtMs: 60_000, status: apsPending)),
        status: proc(id: string): Result[ApprovalStatus, string] {.gcsafe, raises: [].} =
          ok(apsApproved),
        decide: proc(id, userId: string; approved: bool;
                     admin: bool): Result[void, string] {.gcsafe, raises: [].} = ok(),
        listPending: proc(userId: string): Result[seq[ApprovalRequest], string] {.gcsafe, raises: [].} =
          ok(newSeq[ApprovalRequest]()),
      )
      configureApprovalService(fake, @["bash"])
      defer: resetApprovalService()
      let outbox = newAsyncQueue[OutboundMessage](4)
      discard waitFor requestAndWait(currentApprovalService(), UserId("u1"), ckCli, outbox,
                                     "bash", "ls", approvalLog, bridgeToken = 42)
      let asked = outbox.getNoWait()
      check asked.bridgeToken == 42 and asked.keyboard.len > 0

    test "requestAndWait aborts before creating when stop is requested":
      var created = 0
      let fake = ApprovalStorePort(
        create: proc(userId: string; channel: string; toolName, summary: string;
                     ttlMs: int64): Result[ApprovalRequest, string] {.gcsafe, raises: [].} =
          {.cast(gcsafe).}:
            inc created
          err("must not be called"),
        status: proc(id: string): Result[ApprovalStatus, string] {.gcsafe, raises: [].} =
          err("must not be called"),
        decide: proc(id, userId: string; approved: bool;
                     admin: bool): Result[void, string] {.gcsafe, raises: [].} =
          ok(),
        listPending: proc(userId: string): Result[seq[ApprovalRequest], string] {.gcsafe, raises: [].} =
          err("must not be called"),
      )
      configureApprovalService(fake, @["bash"])
      defer: resetApprovalService()

      let outbox = newAsyncQueue[OutboundMessage](4)
      let stopCheck = proc(): bool {.gcsafe, raises: [].} = true
      let decision = waitFor requestAndWait(
        currentApprovalService(), UserId("u1"), ckTelegram, outbox,
        "bash", "ls", approvalLog, shouldStop = stopCheck)
      check decision == adDenied
      check created == 0
      check outbox.len == 0

    test "cancelPendingApprovals denies every pending request for the user":
      var denied = 0
      let fake = ApprovalStorePort(
        create: proc(userId: string; channel: string; toolName, summary: string;
                     ttlMs: int64): Result[ApprovalRequest, string] {.gcsafe, raises: [].} =
          err("must not be called"),
        status: proc(id: string): Result[ApprovalStatus, string] {.gcsafe, raises: [].} =
          err("must not be called"),
        decide: proc(id, userId: string; approved: bool;
                     admin: bool): Result[void, string] {.gcsafe, raises: [].} =
          {.cast(gcsafe).}:
            if not approved:
              inc denied
          ok(),
        listPending: proc(userId: string): Result[seq[ApprovalRequest], string] {.gcsafe, raises: [].} =
          ok(@[
            ApprovalRequest(id: "a1", userId: userId, channel: "telegram",
                            toolName: "bash", summary: "ls", createdAtMs: 0,
                            expiresAtMs: 60_000, status: apsPending),
            ApprovalRequest(id: "a2", userId: userId, channel: "telegram",
                            toolName: "bash", summary: "pwd", createdAtMs: 0,
                            expiresAtMs: 60_000, status: apsPending),
          ]),
      )
      configureApprovalService(fake, @["bash"])
      defer: resetApprovalService()
      cancelPendingApprovals(UserId("u1"))
      check denied == 2

    test "turn interrupt policy is reusable by channels":
      check interruptsTurn(cmdStop)
      check interruptsTurn(cmdNew)
      check interruptsTurn(cmdRestart)
      check interruptsTurn(cmdReset)
      check not interruptsTurn(cmdDebug)
      check not interruptsTurn(cmdCompact)

      var denied = 0
      let fake = ApprovalStorePort(
        create: proc(userId: string; channel: string; toolName, summary: string;
                     ttlMs: int64): Result[ApprovalRequest, string] {.gcsafe, raises: [].} =
          err("must not be called"),
        status: proc(id: string): Result[ApprovalStatus, string] {.gcsafe, raises: [].} =
          err("must not be called"),
        decide: proc(id, userId: string; approved: bool;
                     admin: bool): Result[void, string] {.gcsafe, raises: [].} =
          {.cast(gcsafe).}:
            if not approved:
              inc denied
          ok(),
        listPending: proc(userId: string): Result[seq[ApprovalRequest], string] {.gcsafe, raises: [].} =
          ok(@[ApprovalRequest(id: "i1", userId: userId, channel: "telegram",
                               toolName: "bash", summary: "ls", createdAtMs: 0,
                               expiresAtMs: 60_000, status: apsPending)]),
      )
      configureApprovalService(fake, @["bash"])
      defer: resetApprovalService()
      var sm: SessionManager
      sm.init()
      let before = currentUserInterrupt("interrupt-user")
      requestTurnInterrupt(sm, UserId("interrupt-user"))
      check isUserStoppedSince("interrupt-user", before)
      check denied == 1
      ## A turn that starts after the interrupt records the new counter and is
      ## not stopped by it.
      let after = currentUserInterrupt("interrupt-user")
      check not isUserStoppedSince("interrupt-user", after)

proc runSimNaoTests*() =
  suite "sim e nao por texto (E20.2)":
    proc setupStore(tag: string): ApprovalStore =
      removeDir(ApprovalRuntimeTmp / tag)
      result = newApprovalStore(ApprovalRuntimeTmp / tag / "approvals.json")

    test "sim decides the only pending request; nao denies it":
      let store = setupStore("simnao")
      configureApprovalService(store.toApprovalPort(), @["bash"])
      defer: resetApprovalService()
      let req = store.create("u1", "telegram", "bash", "rm -rf x", 60_000, epochMs()).get()
      let yes = tryHandleApprovalInput(UserId("u1"), "sim")
      check yes.isSome and "Aprovado" in yes.get()
      check store.status(req.id).get() == apsApproved

      let req2 = store.create("u1", "telegram", "bash", "ls", 60_000, epochMs()).get()
      let no = tryHandleApprovalInput(UserId("u1"), "não")
      check no.isSome and "Negado" in no.get()
      check store.status(req2.id).get() == apsDenied

    test "another person's sim decides nothing and is not intercepted (A-I1)":
      let store = setupStore("simother")
      configureApprovalService(store.toApprovalPort(), @["bash"])
      defer: resetApprovalService()
      let req = store.create("u1", "irc", "bash", "ls", 60_000, epochMs()).get()
      check tryHandleApprovalInput(UserId("u2"), "sim").isNone
      check store.status(req.id).get() == apsPending
      check tryHandleApprovalInput(UserId("u1"), "sim, mas antes me diz").isNone
      check store.status(req.id).get() == apsPending

    test "with no pending request, sim is not intercepted":
      let store = setupStore("simnone")
      configureApprovalService(store.toApprovalPort(), @["bash"])
      defer: resetApprovalService()
      check tryHandleApprovalInput(UserId("u1"), "sim").isNone
      check tryHandleApprovalInput(UserId("u1"), "pode").isNone

    test "several pending: bare sim lists numbered, sim N decides (A-I3)":
      let store = setupStore("simmulti")
      configureApprovalService(store.toApprovalPort(), @["bash"])
      defer: resetApprovalService()
      let r1 = store.create("u1", "telegram", "bash", "um", 60_000, epochMs()).get()
      let r2 = store.create("u1", "telegram", "bash", "dois", 60_000, epochMs()).get()
      let listed = tryHandleApprovalInput(UserId("u1"), "sim")
      check listed.isSome
      check "1." in listed.get() and "2." in listed.get()
      check store.status(r1.id).get() == apsPending
      check store.status(r2.id).get() == apsPending
      let none9 = tryHandleApprovalInput(UserId("u1"), "sim 9")
      check none9.isSome and "nº 9" in none9.get()
      let second = tryHandleApprovalInput(UserId("u1"), "sim 2")
      check second.isSome and "Aprovado" in second.get()
      check store.status(r1.id).get() == apsPending
      check store.status(r2.id).get() == apsApproved

    test "sim 1 hora grants with an expiry (E21.1)":
      let store = setupStore("simhora")
      var grantedTimed: seq[(string, string, int64)]
      let standing = StandingApprovalPort(
        has: proc(userId, key: string): bool {.gcsafe, raises: [].} = false,
        grant: proc(userId, key: string): Result[void, string] {.gcsafe, raises: [].} = ok(),
        grantExpiring: proc(userId, key: string; expiresAtMs: int64):
            Result[void, string] {.gcsafe, raises: [].} =
          {.cast(gcsafe).}: grantedTimed.add (userId, key, expiresAtMs)
          ok(),
        revoke: proc(userId, key: string): Result[void, string] {.gcsafe, raises: [].} = ok(),
        list: proc(userId: string): seq[string] {.gcsafe, raises: [].} = @[])
      configureApprovalService(store.toApprovalPort(), @["bash"], 300.0, standing)
      defer: resetApprovalService()
      discard store.create("u1", "telegram", "bash", "ls", 60_000, epochMs())
      let before = epochMs()
      let r = tryHandleApprovalInput(UserId("u1"), "sim 1 hora")
      let after = epochMs()
      check r.isSome and "Aprovado" in r.get()
      check grantedTimed.len == 1 and grantedTimed[0][0] == "u1" and
            grantedTimed[0][1] == "bash"
      check grantedTimed[0][2] >= before + 3600_000 - 1000 and
            grantedTimed[0][2] <= after + 3600_000

    test "sim sempre grants standing for the tool (E21 wiring lands later)":
      let store = setupStore("simalways")
      var granted: seq[(string, string)]
      let standing = StandingApprovalPort(
        has: proc(userId, key: string): bool {.gcsafe, raises: [].} = false,
        grant: proc(userId, key: string): Result[void, string] {.gcsafe, raises: [].} =
          {.cast(gcsafe).}: granted.add (userId, key)
          ok(),
        revoke: proc(userId, key: string): Result[void, string] {.gcsafe, raises: [].} = ok(),
        list: proc(userId: string): seq[string] {.gcsafe, raises: [].} = @[])
      configureApprovalService(store.toApprovalPort(), @["bash"], 300.0, standing)
      defer: resetApprovalService()
      discard store.create("u1", "telegram", "bash", "ls", 60_000, epochMs())
      let r = tryHandleApprovalInput(UserId("u1"), "sim sempre")
      check r.isSome and "Aprovado" in r.get()
      {.cast(gcsafe).}:
        check granted == @[("u1", "bash")]

proc runPendingTests*() =
  suite "waiting without blocking the turn (E20.6)":
    test "short wait returns pending, request stays alive for a late sim":
      removeDir(ApprovalRuntimeTmp / "pending")
      let store = newApprovalStore(ApprovalRuntimeTmp / "pending" / "approvals.json")
      configureApprovalService(store.toApprovalPort(), @["bash"], timeoutSec = 0.05)
      defer: resetApprovalService()
      let outbox = newAsyncQueue[OutboundMessage](4)
      let decision = waitFor requestAndWait(currentApprovalService(), UserId("u1"),
                                            ckTelegram, outbox, "bash", "ls",
                                            approvalLog)
      check decision == adPending
      let pending = store.toApprovalPort().listPending("u1")
      check pending.isOk and pending.get().len == 1
      var hookText = ""
      var hookSeen = false
      setLateApprovalHook(proc(userId: UserId; channel: ChannelKind; text: string)
                              {.gcsafe.} =
        {.cast(gcsafe).}:
          hookText = text
          hookSeen = true)
      defer: setLateApprovalHook(nil)
      let reply = tryHandleApprovalInput(UserId("u1"), "sim")
      check reply.isSome and "Aprovado" in reply.get()
      check store.toApprovalPort().status(pending.get()[0].id).get() == apsApproved
      {.cast(gcsafe).}:
        check hookSeen
        check hookText.startsWith("[Aprovação #1] aprovada")

    test "reminder at 3h once, silence after 24h expiry":
      removeDir(ApprovalRuntimeTmp / "remind")
      let store = newApprovalStore(ApprovalRuntimeTmp / "remind" / "approvals.json")
      configureApprovalService(store.toApprovalPort(), @["bash"])
      defer: resetApprovalService()
      let now = epochMs()
      let old = store.create("u1", "telegram", "bash", "velho",
                             ApprovalPendingMs, now - 4 * 3600_000).get()
      let older = store.create("u1", "telegram", "bash", "expirado",
                               ApprovalPendingMs, now - 25 * 3600_000).get()
      discard older
      let outbox = newAsyncQueue[OutboundMessage](4)
      check remindDueApprovals(currentApprovalService(), outbox, now) == 1
      check outbox.len == 1
      check remindDueApprovals(currentApprovalService(), outbox, now) == 0
      check outbox.len == 1
      let again = newApprovalStore(ApprovalRuntimeTmp / "remind" / "approvals.json")
      check again.toApprovalPort().lookup(old.id).get().remindedAtMs > 0

proc runStandingCasesTests*() =
  suite "which cases admit standing (E21.2)":
    test "requestAndWait consults standing before creating a request":
      var creates = 0
      let fake = ApprovalStorePort(
        create: proc(userId: string; channel: string; toolName, summary: string;
                     ttlMs: int64): Result[ApprovalRequest, string] {.gcsafe, raises: [].} =
          {.cast(gcsafe).}: inc creates
          ok(ApprovalRequest(id: "abcdefgh", userId: userId, channel: channel,
                             toolName: toolName, summary: summary,
                             createdAtMs: 0, expiresAtMs: 60_000, status: apsPending)),
        status: proc(id: string): Result[ApprovalStatus, string] {.gcsafe, raises: [].} =
          ok(apsPending),
        decide: proc(id, userId: string; approved: bool;
                     admin: bool): Result[void, string] {.gcsafe, raises: [].} = ok(),
        listPending: proc(userId: string): Result[seq[ApprovalRequest], string] {.gcsafe, raises: [].} =
          ok(newSeq[ApprovalRequest]()),
      )
      let standing = StandingApprovalPort(
        has: proc(userId, key: string): bool {.gcsafe, raises: [].} =
          userId == "u1" and key == "bash",
        grant: proc(userId, key: string): Result[void, string] {.gcsafe, raises: [].} = ok(),
        revoke: proc(userId, key: string): Result[void, string] {.gcsafe, raises: [].} = ok(),
        list: proc(userId: string): seq[string] {.gcsafe, raises: [].} = @[])
      configureApprovalService(fake, @["bash"], 0.05, standing)
      defer: resetApprovalService()
      let outbox = newAsyncQueue[OutboundMessage](4)
      let decision = waitFor requestAndWait(currentApprovalService(), UserId("u1"),
                                            ckTelegram, outbox, "bash", "ls",
                                            approvalLog)
      check decision == adApproved
      {.cast(gcsafe).}:
        check creates == 0
      check outbox.len == 0

    test "sim sempre on a delegate request grants the a2a key; on github, nothing (A-I5)":
      removeDir(ApprovalRuntimeTmp / "cases")
      let store = newApprovalStore(ApprovalRuntimeTmp / "cases" / "approvals.json")
      var granted: seq[(string, string)]
      let standing = StandingApprovalPort(
        has: proc(userId, key: string): bool {.gcsafe, raises: [].} = false,
        grant: proc(userId, key: string): Result[void, string] {.gcsafe, raises: [].} =
          {.cast(gcsafe).}: granted.add (userId, key)
          ok(),
        revoke: proc(userId, key: string): Result[void, string] {.gcsafe, raises: [].} = ok(),
        list: proc(userId: string): seq[string] {.gcsafe, raises: [].} = @[])
      configureApprovalService(store.toApprovalPort(), @["bash"], 300.0, standing)
      defer: resetApprovalService()
      discard store.create("u1", "telegram", "delegate_to_agent planner", "delegar",
                           60_000, epochMs())
      let r1 = tryHandleApprovalInput(UserId("u1"), "sim sempre")
      check r1.isSome and "Aprovado" in r1.get()
      {.cast(gcsafe).}:
        check granted == @[("u1", "a2a:planner")]
        granted = @[]
      discard store.create("u1", "telegram", "github comment", "comentar",
                           60_000, epochMs())
      let r2 = tryHandleApprovalInput(UserId("u1"), "sim sempre")
      check r2.isSome and "desta vez" in r2.get()
      {.cast(gcsafe).}:
        check granted.len == 0

when isMainModule:
  runTests()
  runSimNaoTests()
  runPendingTests()
  runStandingCasesTests()
