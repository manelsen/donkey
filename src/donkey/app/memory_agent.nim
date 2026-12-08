## MemoryAgent — actor responsible for user context I/O.
##
## Inbox messages (amkTask):
##   taskKind="loadCtx"  → loads UserContext, replies with concatenated text
##   taskKind="saveMem"  → appends payload to MEMORY.md, replies with empty result
##   taskKind="savePrefs"→ writes payload to PREFERENCES.md, replies with empty result
##
## Stops on amkCancel.

import std/strutils except strip
import ../core/pipeops
import chronos
import chronos/asyncsync
import ../domain/agent_message
import ../core/pipeops
import ../core/types
import ../ports/memory
import ../domain/memory/backtrail_pure
import ../domain/memory/context_policy_pure
import ../core/log

func errorText(error: string): string =
  ## An error is an error even when the backend gave it no text.
  if error.len > 0: error else: "not stored"

proc runMemoryAgent*(inbox:     AsyncQueue[AgentMessage];
                     outbox:    AsyncQueue[AgentMessage];
                     memory:    MemoryRuntimePort;
                     searchFn:  SearchFn = nil): Future[void] {.async.} =
  ## searchFn: when non-nil, uses semantic search over the user query (payload)
  ## to retrieve relevant memories instead of returning raw MEMORY.md.
  while true:
    let msg = await inbox.get()
    case msg.kind

    of amkCancel:
      break

    of amkTask:
      case msg.taskKind

      of tkLoadCtx:
        try:
          let userId = UserId(msg.userId)
          ## A memória entra no prompt pelo recall; o dump de todos os nós é
          ## a reserva, lida só quando a recall não devolve nada. Antes ele
          ## era montado em todo turno e descartado no hit.
          let recallAttempted = searchFn != nil and msg.payload.len > 0
          var recalled = ""
          if recallAttempted:
            ## Async: the question's embedding is computed on a worker
            ## thread, so recall does not stall the loop.
            ## Backtrail's route, when the message had one, sets recall's
            ## policy; otherwise recall decides by the words.
            recalled = renderRecall(await searchFn(userId, msg.payload, 8,
                                                   recallPolicyForRoute(msg.route)))
          let ctx = loadProfileOrContext(memory, userId)
          let memSection =
            if needsMemoryDump(recallAttempted, recalled.len): ctx.memoryMd
            else: recalled
          ## Um rótulo por turno: a taxa de `empty` é o número que diz se o
          ## orçamento do dump custa alguma coisa.
          newLogger("memory.agent").info(
            "recall=" & recallOutcome(recallAttempted, recalled.len))
          let parts = @[ctx.userMd, memSection, ctx.preferencesMd]
          let text = parts.join("\n")
          await outbox.put(newResultMsg(msg.id, text))
        except Exception as e:  ## effect boundary: callee raises are unannotated
          await outbox.put(newErrorMsg(msg.id, "MemoryAgent loadCtx: " & e.msg))

      of tkSaveMem:
        ## A memory that was not stored is an error for the caller, never a
        ## silent success. The port does not raise; the Result is the answer.
        let stored = memory.appendMemory(UserId(msg.userId), msg.payload)
        if stored.isErr:
          await outbox.put(newErrorMsg(
            msg.id, "MemoryAgent saveMem: " & errorText(stored.error)))
        else:
          await outbox.put(newResultMsg(msg.id, ""))

      of tkSavePrefs:
        let saved = memory.savePreferences(UserId(msg.userId), msg.payload)
        if saved.isErr:
          await outbox.put(newErrorMsg(
            msg.id, "MemoryAgent savePrefs: " & errorText(saved.error)))
        else:
          await outbox.put(newResultMsg(msg.id, ""))

      else:
        await outbox.put(newErrorMsg(msg.id, "MemoryAgent: unexpected task: " & $msg.taskKind))

    else:
      discard   ## ignore result/error messages sent to wrong queue
