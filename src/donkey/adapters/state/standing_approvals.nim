## standing_approvals — approvals that stand, on disk (ports/approval,
## PRD-roadmap E5.2). `{userId: [key, …]}` in a private JSON file written
## atomically; read once, kept in memory, used from the daemon loop only.

import std/[json, os, tables]
import ../../core/pipeops
import ../../ports/approval
import ./durable_file

const StandingApprovalsFile* = "standing_approvals.json"   ## in {home}/state

type
  StandingEntry = object
    key: string
    expiresAtMs: int64    ## 0 = sem prazo (para sempre)

  StandingApprovals* = ref object
    path: string
    byUser: Table[string, seq[StandingEntry]]

proc newStandingApprovals*(path: string): StandingApprovals =
  result = StandingApprovals(path: path)
  if not fileExists(path):
    return
  try:
    let j = parseJson(readFile(path))
    if j.kind == JObject:
      for user, keys in j.pairs:
        if keys.kind == JArray:
          for k in keys:
            ## Formato antigo: string crua (para sempre). Novo: objeto com
            ## vencimento — os dois leem; gravar volta ao formato mínimo.
            if k.kind == JString:
              result.byUser.mgetOrPut(user, @[]).add StandingEntry(key: k.getStr, expiresAtMs: 0)
            elif k.kind == JObject:
              result.byUser.mgetOrPut(user, @[]).add StandingEntry(
                key: k.getOrDefault("key").getStr(""),
                expiresAtMs: k.getOrDefault("expiresAtMs").getBiggestInt(0))
  except CatchableError:
    discard   ## unreadable: nothing stands, everything is asked again

proc save(s: StandingApprovals): Result[void, string] {.raises: [].} =
  var j = newJObject()
  for user, entries in s.byUser:
    var arr = newJArray()
    for entry in entries:
      if entry.expiresAtMs > 0:
        let timed = newJObject()
        timed["key"] = %entry.key
        timed["expiresAtMs"] = %entry.expiresAtMs
        arr.add timed
      else:
        arr.add %entry.key
    j[user] = arr
  atomicWriteText(s.path, $j, "w")

proc live(entry: StandingEntry; nowMs: int64): bool =
  entry.expiresAtMs == 0 or entry.expiresAtMs > nowMs

proc grantEntry(s: StandingApprovals; userId, key: string;
                  expiresAtMs: int64): Result[void, string] {.raises: [].} =
  let entries = s.byUser.mgetOrPut(userId, @[])
  for i, entry in entries:
    if entry.key == key:
      if entry.expiresAtMs == expiresAtMs:
        return ok()
      var updated = entries
      updated[i] = StandingEntry(key: key, expiresAtMs: expiresAtMs)
      s.byUser[userId] = updated
      return s.save()
  s.byUser.mgetOrPut(userId, @[]).add StandingEntry(key: key, expiresAtMs: expiresAtMs)
  s.save()

proc liveKeys(s: StandingApprovals; userId: string): seq[string] =
  let nowMs = epochMs()
  for entry in s.byUser.getOrDefault(userId):
    if entry.live(nowMs):
      result.add entry.key

proc liveTimed(s: StandingApprovals; userId: string): seq[tuple[key: string, expiresAtMs: int64]] =
  let nowMs = epochMs()
  for entry in s.byUser.getOrDefault(userId):
    if entry.live(nowMs):
      result.add (entry.key, entry.expiresAtMs)

proc toStandingPort*(s: StandingApprovals): StandingApprovalPort =
  StandingApprovalPort(
    has: proc(userId, key: string): bool {.gcsafe, raises: [].} =
      let nowMs = epochMs()
      for entry in s.byUser.getOrDefault(userId):
        if entry.key == key and entry.live(nowMs):
          return true
      false,
    grant: proc(userId, key: string): Result[void, string] {.gcsafe, raises: [].} =
      s.grantEntry(userId, key, 0),
    grantExpiring: proc(userId, key: string; expiresAtMs: int64):
        Result[void, string] {.gcsafe, raises: [].} =
      s.grantEntry(userId, key, expiresAtMs),
    revoke: proc(userId, key: string): Result[void, string] {.gcsafe, raises: [].} =
      var entries = s.byUser.getOrDefault(userId)
      var found = -1
      for i, entry in entries:
        if entry.key == key:
          found = i
          break
      if found < 0:
        return err("no standing approval " & key)
      entries.delete(found)
      s.byUser[userId] = entries
      s.save(),
    list: proc(userId: string): seq[string] {.gcsafe, raises: [].} =
      s.liveKeys(userId),
    listTimed: proc(userId: string): seq[tuple[key: string, expiresAtMs: int64]] {.gcsafe, raises: [].} =
      s.liveTimed(userId))

proc entries*(s: StandingApprovals): seq[(string, string)] =
  ## Every (user, key) that stands, for the admin TUI. Expired ones are
  ## over: they ask again, so they do not list.
  let nowMs = epochMs()
  for user, entries in s.byUser:
    for entry in entries:
      if entry.live(nowMs):
        result.add (user, entry.key)
