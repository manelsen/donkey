## session_history.nim — restores a bounded conversation history from a
## person's latest session transcript.
##
## A rebuilt or restored runtime used to start with `history = newHistory()`:
## the transcript JSONL held the conversation, but the new actor never read
## it. This module reads the tail of the newest transcript and converts the
## user/assistant records back into `ChatMessage`s, so the actor resumes with
## the recent thread instead of a blank one.
##
## Only the tail is read (the transcript is append-only), and the result is
## bounded both by a message count and by a byte budget. The restored history
## names its session, and the actor keeps writing to that transcript. A brand-new session
## never calls this: `initialHistoryFor` decides from the ingress plan.

import std/[json, strutils]
import ../core/pipeops
import ../domain/memory/transcript_pure
import ../domain/message
import ../ports/fs
import ../ports/memory

const
  RestoredHistoryMessageLimit* = 40
    ## How many messages a rebuilt actor gets back.
  RestoredHistoryTailBytes* = 64 * 1024
    ## First tail read. The budget grows while the tail cannot fill the
    ## message limit, up to the maximum below.
  RestoredHistoryMaxTailBytes* = 8 * 1024 * 1024

type
  RestoredHistory* = object
    history*: ConversationHistory
    lastSeq*: int64
      ## Highest session number seen in the tail (`seq` or `hi`), so the new
      ## actor numbers its messages after the stored ones.
    sessionId*: string
      ## The session the history was read from. The rebuilt actor continues
      ## it: with a new id, its first save would write the restored messages
      ## again, to a new transcript, stamped with the time of the restart.

func under(dir, name: string): string =
  ## `dir`/`name` without importing `std/os`.
  if dir.len == 0:
    name
  elif dir[^1] == '/':
    dir & name
  else:
    dir & "/" & name

proc appendRestoredMessages(content: string; limit: int;
                            skipFirstPartial: bool;
                            restored: var RestoredHistory) =
  ## Converts up to `limit` transcript records from `content` into messages,
  ## newest first while reading and oldest first at the end. `restored.lastSeq`
  ## counts every well-formed record, including ones not restored.
  if limit <= 0:
    return
  let rawLines = content.splitLines()
  let first = if skipFirstPartial and rawLines.len > 0: 1 else: 0
  var newest: seq[ChatMessage] = @[]
  for i in countdown(rawLines.high, first):
    let raw = rawLines[i].strip()
    if raw.len == 0:
      continue
    try:
      let j = parseJson(raw)
      let seqNo = j{"seq"}.getBiggestInt(0).int64
      let high = j{"hi"}.getBiggestInt(0).int64
      restored.lastSeq = max(restored.lastSeq, max(seqNo, high))
      let role = j{"role"}.getStr("").toLowerAscii()
      ## Tool records cannot be restored faithfully (the transcript keeps no
      ## call id or pending calls), and an orphan tool result breaks the
      ## provider's message order. Only what the person and the assistant
      ## said comes back.
      if role notin [roleUser, roleAssistant]:
        continue
      let text = j{"text"}.getStr("")
      var imageUrl = j{"imageUrl"}.getStr("").strip()
      if imageUrl == InlineImageRef:
        ## The inline payload was never stored: keeping the reference would
        ## send a fake image URL to the provider.
        imageUrl = ""
      if text.len == 0 and imageUrl.len == 0:
        continue
      newest.add ChatMessage(role: role, text: text, imageUrl: imageUrl,
                             seq: seqNo)
      if newest.len >= limit:
        break
    except CatchableError:
      ## A malformed line is data: it stays in the file and is skipped.
      discard
  for i in countdown(newest.high, 0):
    restored.history.add newest[i]

proc readRestoredHistory(fs: FsRuntimePort; path: string; limit: int;
                         tailBytes: int): RestoredHistory =
  ## The last messages of one transcript, reading only its tail when the port
  ## supports it (same budget growth as `loadRecentContext`).
  if limit <= 0 or fs.readFile == nil:
    return
  if fs.readTail != nil and fs.fileSize != nil:
    var budget = max(tailBytes, 1)
    while true:
      let size = fs.fileSize(path).get(-1'i64)
      let tail = fs.readTail(path, budget)
      if tail.isOk:
        var got: RestoredHistory
        appendRestoredMessages(tail.get(), limit,
                               skipFirstPartial = size < 0 or size > int64(budget),
                               got)
        if got.history.len >= limit or (size >= 0 and size <= int64(budget)) or
           budget >= RestoredHistoryMaxTailBytes:
          return got
      budget *= 4
      if budget > RestoredHistoryMaxTailBytes:
        break
  appendRestoredMessages(fs.readFile(path).valueOr(""), limit, false, result)

func sessionOrdinal(name: string): tuple[stamp, counter: int64] =
  ## Numeric parts of a session id (`<epochMs>[-<counter>]`). Comparing the
  ## names as strings puts "9" after "10"; the numbers do not.
  var field = 0
  var value = 0'i64
  for ch in name:
    if ch in {'0' .. '9'}:
      value = value * 10 + int64(ord(ch) - ord('0'))
    elif ch == '-':
      if field == 0:
        result.stamp = value
      value = 0
      inc field
      if field > 1:
        break
    else:
      break
  if field == 0:
    result.stamp = value
  else:
    result.counter = value

func transcriptName(path: string): string =
  ## File name without its directory or `.jsonl` suffix (no std/os here).
  var start = 0
  for i, ch in path:
    if ch == '/':
      start = i + 1
  result = path[start .. ^1]
  if result.endsWith(".jsonl"):
    result.setLen(result.len - ".jsonl".len)

func newerSessionPath(a, b: string): bool =
  let an = transcriptName(a)
  let bn = transcriptName(b)
  let ao = sessionOrdinal(an)
  let bo = sessionOrdinal(bn)
  if ao != bo:
    ao > bo
  else:
    a > b

proc latestTranscript(fs: FsRuntimePort; sessionsDir: string): string =
  ## Path of the newest `.jsonl` in the directory; empty when there is none.
  if fs.listDir == nil:
    return ""
  let entries = fs.listDir(sessionsDir).valueOr:
    return ""
  for entry in entries:
    if entry.kind == fekFile and entry.path.endsWith(".jsonl"):
      if result.len == 0 or newerSessionPath(entry.path, result):
        result = entry.path

proc loadSessionHistory*(memory: MemoryRuntimePort; fs: FsRuntimePort;
                         userId: UserId;
                         limit = RestoredHistoryMessageLimit;
                         tailBytes = RestoredHistoryTailBytes): RestoredHistory =
  ## Bounded history from the person's newest transcript. Empty when there is
  ## no transcript, when the port cannot read it, or when `limit <= 0`.
  if limit <= 0 or memory.paddockDir == nil:
    return
  let path = latestTranscript(fs, under(memory.paddockDir(userId), "sessions"))
  if path.len == 0:
    return
  result = readRestoredHistory(fs, path, limit, tailBytes)
  if result.history.len > 0:
    result.sessionId = transcriptName(path)
