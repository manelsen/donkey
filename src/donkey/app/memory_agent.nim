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
                     searchFn:  SearchFn = nil;
                     minScore:  float32 = 0.0'f32): Future[void] {.async.} =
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
          ## a reserva — lida quando a recall volta vazia **ou** quando tudo
          ## ficou abaixo do limiar de abstenção.
          let recallAttempted = searchFn != nil and msg.payload.len > 0
          var recalled = ""
          var rawHits = 0
          var keptHits = 0
          var span = ScoreRange()
          if recallAttempted:
            ## Async: the question's embedding is computed on a worker
            ## thread, so recall does not stall the loop.
            ## Backtrail's route, when the message had one, sets recall's
            ## policy; otherwise recall decides by the words.
            let hits = await searchFn(userId, msg.payload, 8,
                                      recallPolicyForRoute(msg.route))
            rawHits = hits.len
            let kept = filterByScore(hits, minScore)
            keptHits = kept.len
            span = scoreRange(hits)
            recalled = renderRecall(kept)
            if memory.noteRecall != nil and kept.len > 0:
              var ids: seq[string] = @[]
              for h in kept:
                ids.add h.id
              memory.noteRecall(userId, ids)
          let needsDump = needsMemoryDump(recallAttempted, keptHits)
          ## Quem precisa do dump lê o contexto inteiro (que o adaptador já
          ## entrega orçamentado em bytes): o `loadProfile` devolve
          ## `memoryMd` vazio de propósito, então usá-lo aqui esvaziaria a
          ## reserva justamente quando a recall não trouxe nada.
          let ctx =
            if needsDump and memory.loadContext != nil:
              memory.loadContext(userId)
            else:
              loadProfileOrContext(memory, userId)
          let memSection =
            if needsDump: ctx.memoryMd
            else: recalled
          ## Um rótulo por turno. `empty` diz se o orçamento do dump custa
          ## alguma coisa; `abstain` diz se o limiar cortou; a faixa de scores
          ## é de onde o limiar sai, sem chute.
          var line = "recall=" &
            outcomesWithAbstention(recallAttempted, rawHits, keptHits)
          if recallAttempted and rawHits > 0:
            line.add " scores=" & $span.low & ".." & $span.high &
                     " kept=" & $keptHits & " min=" & $minScore
          newLogger("memory.agent").info(line)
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
