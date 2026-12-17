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
import ../domain/memory/recall_pure
import ../domain/memory/turn_memory_pure
import ../core/log

func errorText(error: string): string =
  ## An error is an error even when the backend gave it no text.
  if error.len > 0: error else: "not stored"

proc runMemoryAgent*(inbox:     AsyncQueue[AgentMessage];
                     outbox:    AsyncQueue[AgentMessage];
                     memory:    MemoryRuntimePort;
                     searchFn:  SearchFn = nil;
                     minScore:  float32 = 0.0'f32;
                     recallBudget = RecallBudgetBytes): Future[void] {.async.} =
  ## searchFn: when non-nil, uses semantic search over the user query (payload)
  ## to retrieve relevant memories instead of returning raw MEMORY.md.
  ## recallBudget: size in bytes of the recalled block.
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
          ## A memória entra no prompt pelo recall. O dump de todos os nós
          ## é de quem não tem busca; um recall vazio fica vazio, e um
          ## cumprimento não busca (`planMemory`).
          let plan = planMemory(searchFn != nil, msg.payload)
          var recalled = ""
          var rawHits = 0
          var keptHits = 0
          var span = ScoreRange()
          var cosines = ScoreRange()
          if plan == mpRecall:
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
            cosines = similarityRange(hits)
            recalled = renderRecall(kept, msg.payload, recallBudget)
            if memory.noteRecall != nil and kept.len > 0:
              var ids: seq[string] = @[]
              for h in kept:
                ids.add h.id
              memory.noteRecall(userId, ids)
          let needsDump = needsMemoryDump(plan)
          ## Quem precisa do dump lê o contexto inteiro (que o adaptador já
          ## entrega orçamentado em bytes): o `loadProfile` devolve
          ## `memoryMd` vazio de propósito.
          let ctx =
            if needsDump and memory.loadContext != nil:
              memory.loadContext(userId)
            else:
              loadProfileOrContext(memory, userId)
          let memSection =
            if needsDump: ctx.memoryMd
            elif plan == mpRecall: recalled
            else: ""
          ## Um rótulo por turno. `trivial` é a mensagem que não busca;
          ## `empty`, a busca sem hit; `abstain`, o limiar cortou tudo. `cos`
          ## é a faixa de cosseno dos hits: é dela que sai um limiar, porque
          ## `scores` é relativo ao melhor hit e vale sempre 1 no topo.
          var line = "recall=" & (
            if plan == mpNone: "trivial"
            else: outcomesWithAbstention(plan == mpRecall, rawHits, keptHits))
          if plan == mpRecall and rawHits > 0:
            line.add " scores=" & $span.low & ".." & $span.high &
                     " cos=" & $cosines.low & ".." & $cosines.high &
                     " kept=" & $keptHits & " min=" & $minScore &
                     " bytes=" & $recalled.len
          newLogger("memory.agent").info(line)
          ## The preferences stay out: what the model needs from them is in
          ## the system prompt, and here `agent_name = "…"` read as a fact
          ## about the person.
          let text = renderTurnMemory(ctx.userMd, memSection)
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
