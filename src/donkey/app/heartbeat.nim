## Heartbeat — periodic maintenance runtime.
##
## Runs a set of registered tasks on a fixed interval using Chronos.
## Each task is a fire-and-forget gcsafe proc.
##
## Usage:
##   var reg = newHeartbeatRegistry()
##   reg.registerTask("heartbeat", myTask)
##   startHeartbeat(reg, intervalSec = 60)

import std/[json, options, os, sequtils, strutils, times]
import chronos
import ../core/pipeops
import ../core/log
import ../core/cron as core_cron
import ../core/types
import ../ports/fs
import ../domain/memory/commitment_pure

# ── Types ─────────────────────────────────────────────────────────────────────

type
  HeartbeatTask* = proc() {.gcsafe.}

  ## Heartbeat task outbox: enqueues a heartbeat task into a user's session inbox.
  HeartbeatOutboxFn* = proc(userId, channel, taskPayload: string) {.gcsafe.}

  CommitmentSnapshot* = object
    userId*:      UserId
    commitment*:  Commitment

  CommitmentReview* = object
    userId*:       UserId
    commitmentId*: string
    status*:       CommitmentStatus
    score*:        float32
    overdue*:      bool
    sourceText*:   string

  CommitmentSnapshotLoader* = proc(): seq[CommitmentSnapshot] {.gcsafe.}
  CommitmentReviewSink* = proc(review: CommitmentReview) {.gcsafe.}
  NowSecFn* = proc(): int64 {.gcsafe.}

  ## Devolve ao kernel as páginas que o alocador já liberou; `true` quando
  ## alguma voltou. Fora do glibc não há o que chamar, e o registrador aceita
  ## `nil` para desligar a tarefa.
  HeapTrimFn* = proc(): bool {.gcsafe.}

  HeartbeatEntry = object
    name: string
    task: HeartbeatTask

  HeartbeatRegistry* = object
    entries: seq[HeartbeatEntry]

# ── Registry ──────────────────────────────────────────────────────────────────

func newHeartbeatRegistry*(): HeartbeatRegistry =
  HeartbeatRegistry()

func taskCount*(reg: HeartbeatRegistry): int =
  reg.entries.len

proc registerTask*(reg: var HeartbeatRegistry; name: string; task: HeartbeatTask) =
  reg.entries.add HeartbeatEntry(name: name, task: task)

proc runAllTasks*(reg: HeartbeatRegistry;
                  log: Logger = newLogger("heartbeat.tasks")) =
  for e in reg.entries:
    try: e.task()
    except CatchableError:
      let errMsg = getCurrentExceptionMsg()
      log.error("task failed name=" & e.name & " reason=" & errMsg)

proc registerAllocatorTrimTask*(reg: var HeartbeatRegistry; trim: HeapTrimFn) =
  ## Trim periódico do alocador. O glibc mantém um heap por thread (um por
  ## worker HTTP, cada um com o seu laço Chronos) e não devolve ao kernel as
  ## páginas que ficaram livres: o processo permanece no tamanho do pico
  ## (~198 MiB medidos) mesmo em repouso (~124 MiB tocados).
  if trim == nil:
    return
  reg.registerTask("allocator", proc() {.gcsafe.} =
    discard trim())

proc reviewCommitments*(snapshots: seq[CommitmentSnapshot];
                        nowSec: int64): seq[CommitmentReview] =
  for snapshot in snapshots:
    let commitment = snapshot.commitment
    result.add(CommitmentReview(
      userId: snapshot.userId,
      commitmentId: commitment.id,
      status: commitment.status,
      score: commitmentScore(commitment, nowSec),
      overdue: commitment.status == csOpen and commitment.dueAt.isSome and
               commitment.dueAt.get() < nowSec,
      sourceText: commitment.sourceText,
    ))

proc runCommitmentReview*(loadSnapshots: CommitmentSnapshotLoader;
                          sink: CommitmentReviewSink;
                          nowSec: int64;
                          log: Logger = newLogger("heartbeat.commitment")) =
  if loadSnapshots == nil or sink == nil:
    return
  for review in reviewCommitments(loadSnapshots(), nowSec):
    try: sink(review)
    except CatchableError:
      let errMsg = getCurrentExceptionMsg()
      log.error("commitment review failed userId=" & $review.userId & " reason=" & errMsg)

proc registerCommitmentReviewTask*(reg: var HeartbeatRegistry;
                                   loadSnapshots: CommitmentSnapshotLoader;
                                   sink: CommitmentReviewSink;
                                   nowSecFn: NowSecFn) =
  reg.registerTask("commitments", proc() {.gcsafe.} =
    runCommitmentReview(
      loadSnapshots,
      sink,
      if nowSecFn != nil: nowSecFn() else: 0'i64,
    )
  )

const
  HeartbeatFileName* = "HEARTBEAT.md"
  HeartbeatStateFile* = "memory/heartbeat-state.json"
  MaxHeartbeatTasksPerUser* = 3
  HeartbeatCooldownMs* = 30 * 60 * 1000  ## 30 minutes between heartbeat dispatches

type
  HeartbeatTaskEntry* = object
    title*:    string
    checked*:  bool

  HeartbeatState* = object
    lastDispatchMs*: int64

func buildHeartbeatPrompt*(entries: seq[HeartbeatTaskEntry]): string =
  result = "Heartbeat automático.\n" &
           "Você tem tarefas pendentes no HEARTBEAT.md deste usuário. " &
           "Execute agora o que for viável com as ferramentas disponíveis. " &
           "Se concluir algo, atualize o HEARTBEAT.md marcando [x]. " &
           "Se não der para concluir tudo, responda com progresso objetivo e próximos passos.\n\n" &
           "Tarefas pendentes:\n"
  for e in entries:
    result &= "- [ ] " & e.title & "\n"

func parseHeartbeatMd*(content: string): seq[HeartbeatTaskEntry] =
  result = @[]
  for line in content.splitLines:
    let trimmed = line.strip()
    if trimmed.len == 0: continue
    var title = trimmed
    if title.len > 0 and title[0] in {'-', '*'}:
      title = title[1..^1].strip
    if title.len < 4 or title[0] != '[' or title[2] != ']' or title[1] notin {'x', 'X', ' '}:
      continue
    let isChecked = title[1] in {'x', 'X'}
    title = title[3..^1].strip
    if title.len > 0:
      result.add(HeartbeatTaskEntry(title: title, checked: isChecked))

proc loadHeartbeatState(fs: FsRuntimePort; paddockDir: string): HeartbeatState =
  ## A state that is missing or unreadable is a fresh one.
  let text = fs.readFile(paddockDir / HeartbeatStateFile).valueOr:
    return
  try:
    result.lastDispatchMs = parseJson(text){"last_dispatch_ms"}.getBiggestInt(0)
  except CatchableError:
    discard

proc saveHeartbeatState(fs: FsRuntimePort; paddockDir: string;
                        state: HeartbeatState): Result[void, string] =
  fs.createDir(paddockDir / "memory") and
    fs.writeFile(paddockDir / HeartbeatStateFile,
                 $ %*{"last_dispatch_ms": state.lastDispatchMs})

proc deliverHeartbeats*(fs: FsRuntimePort; paddocksDir: string;
                        outboxFn: HeartbeatOutboxFn;
                        log: Logger = newLogger("heartbeat")) =
  ## Scans all paddock directories for HEARTBEAT.md, selects unchecked tasks,
  ## and dispatches them as heartbeat task messages via outboxFn.
  if paddocksDir.len == 0 or fs.entryKind(paddocksDir) != fekDir:
    return
  let entries = fs.listDir(paddocksDir).valueOr:
    log.warn("heartbeat: cannot list " & paddocksDir & ": " & error)
    return
  let nowMs = nowMs()
  for entry in entries:
    if entry.kind != fekDir: continue
    let dir = entry.path
    let content = fs.readFile(dir / HeartbeatFileName).valueOr:
      continue  ## no HEARTBEAT.md, or one that cannot be read
    let userId = extractFilename(dir)
    let state = loadHeartbeatState(fs, dir)
    if state.lastDispatchMs > 0 and nowMs >= state.lastDispatchMs and
        (nowMs - state.lastDispatchMs < HeartbeatCooldownMs):
      continue
    let unchecked = parseHeartbeatMd(content).filterIt(not it.checked)
    if unchecked.len == 0: continue
    let selected = unchecked[0 ..< min(unchecked.len, MaxHeartbeatTasksPerUser)]
    ## The cooldown is saved before the dispatch: a state that cannot be
    ## saved means no dispatch (at worst a heartbeat is missed), never the
    ## same tasks sent again on the next cycle (audit of 26/11, finding 3).
    var newState = state
    newState.lastDispatchMs = nowMs
    saveHeartbeatState(fs, dir, newState).isOkOr:
      log.warn("heartbeat: state of " & userId & " not saved, nothing dispatched: " & error)
      continue
    outboxFn(userId, "", buildHeartbeatPrompt(selected))

# ── Async timer loop ──────────────────────────────────────────────────────────

proc millisUntilNextRun*(expr: core_cron.CronExpr;
                         current: DateTime): int64 {.gcsafe, raises: [].} =
  let nextDt = core_cron.nextRun(expr, current)
  let delta = nextDt.toTime - current.toTime
  max(0'i64, delta.inMilliseconds)

proc heartbeatLoop(reg: HeartbeatRegistry;
                   intervalMs: int) {.async: (raises: []).} =
  while true:
    try:
      await sleepAsync(chronos.milliseconds(intervalMs))
      reg.runAllTasks()
    except CancelledError:
      break
    except Exception:  ## effect boundary: callee raises are unannotated
      discard

proc heartbeatCronLoop(reg: HeartbeatRegistry;
                       expr: core_cron.CronExpr) {.async: (raises: []).} =
  while true:
    try:
      let waitMs = millisUntilNextRun(expr, now())
      await sleepAsync(chronos.milliseconds(waitMs.int))
      reg.runAllTasks()
    except CancelledError:
      break
    except Exception:  ## effect boundary: callee raises are unannotated
      discard

proc startHeartbeat*(reg: HeartbeatRegistry; intervalSec = 60) =
  ## Launches the heartbeat loop inside the Chronos event loop.
  ## Must be called after the Chronos event loop is running (i.e. inside waitFor).
  asyncSpawn heartbeatLoop(reg, intervalSec * 1000)

proc startPeriodicTask*(task: HeartbeatTask; intervalSec = 60;
                        name = "periodic") =
  ## Runs one task on its own fixed interval, independent of the main
  ## heartbeat registry/cron configuration.
  var reg = newHeartbeatRegistry()
  reg.registerTask(name, task)
  startHeartbeat(reg, intervalSec)

proc startHeartbeatCron*(reg: HeartbeatRegistry;
                         expr: string): Result[void, string] =
  let parsed = core_cron.parseCronExpr(expr).valueOr:
    return err(error)
  asyncSpawn heartbeatCronLoop(reg, parsed)
  ok()
