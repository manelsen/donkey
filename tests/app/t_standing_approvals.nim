## Approvals that stand (PRD-roadmap E5.2): a request the person may approve
## once, always (for that key, e.g. one MCP server's sampling), or deny. An
## approval that stands is kept on disk, asked no more, and can be revoked.

import std/[options, os, strutils, unittest]
import chronos
import chronos/asyncsync
import donkey/app/approval_runtime
import donkey/adapters/state/approval_store
import donkey/adapters/state/standing_approvals
import donkey/core/log
import donkey/core/pipeops
import donkey/core/security/approval
import donkey/core/types
import donkey/domain/message
import donkey/ports/approval
import donkey/ctl_handler

const Tmp = "/tmp/donkey_standing_approvals_tests"
let testLog = newLogger("test.standing", lvlError)

proc setup(tag: string): (ApprovalStore, StandingApprovalPort) =
  removeDir(Tmp / tag)
  let store = newApprovalStore(Tmp / tag / "approvals.json")
  let standing = newStandingApprovals(Tmp / tag / "standing_approvals.json").toStandingPort()
  configureApprovalService(store.toApprovalPort(), @[], timeoutSec = 5.0,
                           standing = standing)
  (store, standing)

proc decideWhenAsked(outbox: AsyncQueue[OutboundMessage]; answer: string): Future[string] {.async.} =
  ## Plays the person: waits for the card, presses a button, returns the card.
  let card = await outbox.get()
  var data = ""
  for row in card.keyboard:
    for (label, cb) in row:
      if cb.endsWith(":" & answer): data = cb
  discard tryHandleApprovalInput(card.userId, data)
  return card.text

proc runTests*() =
  suite "standing approvals":

    test "the card offers once, always and deny, and 'once' asks again next time":
      let (_, _) = setup("once")
      defer: resetApprovalService()
      let outbox = newAsyncQueue[OutboundMessage]()
      let service = currentApprovalService()
      let answering = decideWhenAsked(outbox, "allow")
      let d = waitFor requestStandingApproval(service, UserId("u1"), ckTelegram, outbox,
        "sampling:abc", "Sampling", "O servidor quer usar o modelo", testLog)
      check d == adApproved
      check "O servidor quer usar o modelo" in waitFor(answering)
      let answering2 = decideWhenAsked(outbox, "deny")
      check waitFor(requestStandingApproval(service, UserId("u1"), ckTelegram, outbox,
        "sampling:abc", "Sampling", "de novo", testLog)) == adDenied
      discard waitFor answering2

    test "'always' approves now and stands for that person and key":
      let (_, standing) = setup("always")
      defer: resetApprovalService()
      let outbox = newAsyncQueue[OutboundMessage]()
      let service = currentApprovalService()
      let answering = decideWhenAsked(outbox, "always")
      check waitFor(requestStandingApproval(service, UserId("u1"), ckTelegram, outbox,
        "sampling:abc", "Sampling", "x", testLog)) == adApproved
      discard waitFor answering
      check standing.has("u1", "sampling:abc")
      ## asked no more: no card goes out
      check waitFor(requestStandingApproval(service, UserId("u1"), ckTelegram, outbox,
        "sampling:abc", "Sampling", "y", testLog)) == adApproved
      check outbox.len == 0
      ## another person, or another key, is asked
      check not standing.has("u2", "sampling:abc")
      check not standing.has("u1", "sampling:def")

    test "a standing approval survives a restart and can be revoked":
      let (_, standing) = setup("persist")
      defer: resetApprovalService()
      check standing.grant("u1", "sampling:abc").isOk
      let again = newStandingApprovals(Tmp / "persist" / "standing_approvals.json").toStandingPort()
      check again.has("u1", "sampling:abc")
      check again.list("u1") == @["sampling:abc"]
      check again.revoke("u1", "sampling:abc").isOk
      check not newStandingApprovals(Tmp / "persist" / "standing_approvals.json").toStandingPort().has("u1", "sampling:abc")

    test "'always' that could not be kept says it was only this time":
      removeDir(Tmp / "nolookup")
      var port = newApprovalStore(Tmp / "nolookup" / "approvals.json").toApprovalPort()
      port.lookup = nil
      let standing = newStandingApprovals(Tmp / "nolookup" / "s.json").toStandingPort()
      configureApprovalService(port, @[], timeoutSec = 10.0, standing = standing)
      defer: resetApprovalService()
      let request = port.create("u1", "telegram", "sampling:abc", "x", 60_000).get
      let reply = tryHandleApprovalInput(UserId("u1"), approvalAlwaysCallbackData(request.id)).get
      check "desta vez" in reply
      check not standing.has("u1", "sampling:abc")

    test "ctl lists and revokes what stands":
      let (_, standing) = setup("ctl")
      defer: resetApprovalService()
      check standing.grant("u1", "sampling:abc").isOk
      check ctlStandingApprovals(standing, @["list", "u1"]).isOk
      check ctlStandingApprovals(standing, @["revoke", "u1", "sampling:abc"]).isOk
      check not standing.has("u1", "sampling:abc")
      check ctlStandingApprovals(standing, @["revoke", "u1", "sampling:abc"]).isErr
      check ctlStandingApprovals(standing, @["what"]).isErr

    test "the file is readable only by the daemon's user":
      let (_, standing) = setup("mode")
      defer: resetApprovalService()
      check standing.grant("u1", "k").isOk
      check (getFilePermissions(Tmp / "mode" / "standing_approvals.json") *
             {fpGroupRead, fpOthersRead}).len == 0

proc runExpiryTests*() =
  suite "standing expiry (E21.1)":
    test "a timed grant stands until its deadline, then asks again (A-I4)":
      let (_, standing) = setup("expiry")
      defer: resetApprovalService()
      check standing.grantExpiring("u1", "bash", epochMs() + 60).isOk
      check standing.has("u1", "bash")
      sleep(90)
      check not standing.has("u1", "bash")

    test "plain grants never expire; timed ones survive a reload with their deadline":
      let (_, standing) = setup("expiry2")
      defer: resetApprovalService()
      let until = epochMs() + 3600_000
      check standing.grant("u1", "sempre").isOk
      check standing.grantExpiring("u1", "bash", until).isOk
      let again = newStandingApprovals(Tmp / "expiry2" / "standing_approvals.json")
        .toStandingPort()
      check again.has("u1", "sempre") and again.has("u1", "bash")
      let timed = again.listTimed("u1")
      check timed.len == 2
      check ("sempre", 0'i64) in timed
      check ("bash", until) in timed

    test "revoke drops a timed grant too":
      let (_, standing) = setup("expiry3")
      defer: resetApprovalService()
      check standing.grantExpiring("u1", "bash", epochMs() + 3600_000).isOk
      check standing.revoke("u1", "bash").isOk
      check not standing.has("u1", "bash")

when isMainModule:
  runTests()
  runExpiryTests()
