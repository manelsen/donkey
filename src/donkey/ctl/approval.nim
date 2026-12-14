## ctl/approval.nim — `donkey ctl approval` handlers.

import ../core/pipeops
import ../adapters/state/approval_store
import ../ports/approval

proc ctlStandingApprovals*(standing: StandingApprovalPort; args: seq[string]): Result[void, string] =
  ## `approval standing list <user>` and `approval standing revoke <user> <key>`:
  ## the approvals a person made stand with "always" (MCP sampling, E5.2).
  if args.len >= 2 and args[0] == "list":
    let keys = standing.list(args[1])
    if keys.len == 0:
      echo "No standing approvals for " & args[1] & "."
    for k in keys:
      echo k
    return ok()
  if args.len >= 3 and args[0] == "revoke":
    ? standing.revoke(args[1], args[2])
    echo "Revoked " & args[2] & " for " & args[1] & "."
    return ok()
  err("usage: approval standing list <user> | approval standing revoke <user> <key>")

proc ctlApprovalList*(store: ApprovalStore; userId = ""): Result[void, string] =
  let pending = store.listPending(userId)
  if pending.isErr:
    return err(pending.error)
  if pending.get().len == 0:
    echo "No pending approvals."
    return ok()
  echo "id\tuser\ttool\tsummary\texpires_in"
  for request in pending.get():
    let remaining = int(max(0'i64, request.expiresAtMs - epochMs()) div 1000)
    echo request.id & "\t" & request.userId & "\t" & request.toolName & "\t" &
         request.summary & "\t" & $remaining & "s"
  ok()

proc ctlApprovalDecide*(store: ApprovalStore; id: string;
                        approved: bool): Result[void, string] =
  let res = store.decide(id, "", approved, admin = true)
  if res.isErr:
    return err(res.error)
  echo (if approved: "Approved " else: "Denied ") & id
  ok()

# ── ctl secret commands ──────────────────────────────────────────────────────
