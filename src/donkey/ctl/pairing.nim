## ctl/pairing.nim — `donkey ctl pair` handlers.

import std/[os, strutils, times]
import ../core/types
import ../core/pipeops
import ../config/types
import ../adapters/memory/md_file
import ../adapters/identity/identity_resolver
import ../adapters/state/pairing_store
import ../admin_ops

proc ctlPairList*(store: PairingStore): Result[void, string] =
  let loaded = store.load()
  if loaded.isErr:
    return err(loaded.error)
  let requests = loaded.get()
  if requests.len == 0:
    echo "No pending pairing requests."
    return ok()
  echo "code\tchannel\trawId\texpires_in"
  for request in requests:
    let remaining = int(max(0.0, request.expiresAt - epochTime()))
    echo request.code & "\t" & $request.channel & "\t" &
         request.rawId & "\t" & $remaining & "s"
  ok()

proc ctlPairApprove*(cfg: DonkeyConfig; memory: MdFileAdapter;
                     store: PairingStore; code: string): Result[void, string] =
  let done = ? approvePairing(cfg, memory, store, code)
  echo done
  ok()

proc ctlPairReject*(store: PairingStore; code: string): Result[void, string] =
  let done = ? rejectPairing(store, code)
  echo done
  ok()

# ── ctl approval commands ──────────────────────────────────────────────────────
