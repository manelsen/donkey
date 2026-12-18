## native_session_tools.nim — the session-scoped native tools (ask, todo,
## checkpoint, rewind, skills, agents, schedules, tasks, permissions, insights,
## session search, memory ingest).
##
## Split out of native_dispatch: the dispatcher keeps the category table and
## the approval gate; each family owns its handlers.

import std/[json, sequtils, strutils, times]
import chronos
import chronos/asyncsync
import ../../core/log
import ../../core/pipeops
import ../../core/types
import ../../domain/agent_message
import ../../domain/builtin_tools
import ../../domain/more_tools
import ../../domain/skills/learned_skill_pure
import ../../domain/message
import ../../domain/memory/session_search_pure
import ../../domain/memory/ingest_pure
import ../session_state
import ./text_tools
import ./memory_ingest_io
import ../conversation_search
import ../user_schedules
import ../skill_tools
import ../insights_tool
import ../approval_runtime
import ../preference_commands
import ../proactive_runtime
import ../task_board
import ./task_tools
from ../skill_runtime import skillRegistry
import ./task_tools
import ../named_agents
import ../../ports/memory
import ../../ports/approval
import ../../ports/provider
import ../../ports/tool
import ../native_tools_types
import ../../core/tooling/native_tool_args

proc executeSessionNativeTool*(tc: ToolCallRequest;
                              ctx: NativeCtx;
                              state: SessionState;
                              history: ConversationHistory;
                              j: JsonNode;
                             ): Future[NativeToolResult] {.async.} =
  discard history
  case tc.name
  of AskToolName:
    let askCtx = parseAskContext(j).valueOr:
      return handledError(error)
    if ctx.session.isNil:
      return handledError("Error: ask channel unavailable.")
    ctx.session[].awaitingAsk = true
    await ctx.outbox.put(OutboundMessage(
      userId:  ctx.uid,
      channel: ctx.channel,
      text:    askCtx.question,
    ))
    let reply = await ctx.session[].askInbox.get()
    ctx.session[].awaitingAsk = false
    if reply == "__DONKEY_ASK_CANCELLED__":
      return handledError(AskInterruptedText)
    return handledText(reply)
  of TodoWriteToolName:
    let ops = parseTodoOps(j).valueOr:
      return handledError(error)
    return handledOutcome(applyTodoOps(state, ops))
  of CheckpointToolName:
    return buildCheckpointResult(state)
  of RewindToolName:
    let rewindResult =
      parseRewindIndex(j, state.checkpoints.len) >>=
      proc(idx: int): Result[NativeToolResult, string] =
        buildRewindResult(state, idx)
    return rewindResult.valueOr:
      handledError(error)
  of SessionSearchToolName:
    ## The main agent searches its own session too (compaction removed part
    ## of it from the context); a subagent never sees its parent's.
    let searchCtx = parseSessionSearchContext(j).valueOr:
      return handledError(error)
    let found = await searchConversations(ctx.fs, ctx.paddockDir,
      ConversationSearchRequest(
        query: searchCtx.query, phrase: searchCtx.phrase,
        sessionId: searchCtx.sessionId, around: searchCtx.around,
        since: searchCtx.since, until: searchCtx.until, limit: searchCtx.limit,
        offset: searchCtx.offset, context: searchCtx.context,
        countOnly: searchCtx.countOnly, oldestFirst: searchCtx.oldestFirst,
        excludeSessionId: (if ctx.subagentId.len > 0: ctx.scopeSessionId else: "")),
      int64(epochTime() * 1000))
    if found.isErr:
      return handledError("Error: " & found.error)
    var text = found.get()
    ## Ranked terms also look in long-term memory (MEMORY.md or the graph).
    if searchCtx.query.len > 0 and searchCtx.phrase.len == 0 and
       searchCtx.sessionId.len == 0 and searchCtx.includeMemory and
       ctx.memory.searchSessions != nil:
      let memoryHits = ctx.memory.searchSessions(
        ctx.uid, searchCtx.query, SessionSearchDefaultLimit, true)
      if memoryHits.isOk:
        var lines: seq[string]
        for hit in memoryHits.get():
          if hit.kind == shkMemory:
            lines.add("- " & hit.snippet.replace("\n", " "))
        if lines.len > 0:
          text.add("\n\nFrom long-term memory:\n" & lines.join("\n"))
    return handledText(text)
  of MemoryIngestToolName:
    let ingestCtx = parseMemoryIngestContext(j).valueOr:
      return handledError(error)
    let ingestOrigin = MemoryOrigin(source: msIngest,
                                    sessionId: ctx.scopeSessionId)
    let stats =
      if ingestCtx.path.len > 0:
        ingestMemoryFile(ctx.memory, ctx.uid, ctx.paddockDir, ingestCtx.path,
                         ingestCtx.chunkChars, ingestCtx.maxChunks, ctx.fs,
                         ingestOrigin)
      else:
        ingestMemoryText(ctx.memory, ctx.uid, ingestCtx.text, "text",
                         ingestCtx.chunkChars, ingestCtx.maxChunks, ingestOrigin)
    if stats.isErr:
      return handledError("Error: " & stats.error)
    let ingested = stats.get()
    return handledText($(%*{
      "ok": true,
      "chunks": ingested.chunks,
      "bytes": ingested.bytes,
      "truncated": ingested.truncated,
      "source": ingested.source,
    }))
  of ManageSchedulesToolName:
    let schedCtx = parseManageSchedulesContext(j).valueOr:
      return handledError(error)
    let reply = performManageSchedules(ctx.schedules, $ctx.uid, $ctx.channel,
                                       schedCtx, int64(epochTime() * 1000)).valueOr:
      return handledError(error)
    return handledText(reply)
  of SkillManageToolName:
    let skillCtx = parseSkillManage(j).valueOr:
      return handledError(error)
    let reply = performSkillManage(ctx.fs, ctx.paddockDir, skillCtx,
                                   int64(epochTime() * 1000)).valueOr:
      return handledError("Error: " & error)
    return handledText(reply)
  of InsightsToolName:
    let days = max(1, j{"days"}.getInt(30))
    let report = performInsights(ctx.fs, ctx.paddockDir, $ctx.uid,
      int64(epochTime() * 1000) - int64(days) * 86_400_000).valueOr:
      return handledError("Error: " & error)
    return handledText(report)
  of SkillViewToolName:
    let shown = performSkillView(ctx.fs, ctx.paddockDir, j{"name"}.getStr,
                                 int64(epochTime() * 1000)).valueOr:
      return handledError("Error: " & error)
    return handledText(shown)
  of RevokePermissionToolName:
    ## E21.3/A9: a agente pode revogar a pedido da pessoa — nunca conceder.
    ## Não há ferramenta de concessão em lugar nenhum do catálogo (teste
    ## varre os nomes em t_session_bootstrap).
    let key = j{"key"}.getStr.strip
    if key.len == 0:
      return handledError("Diga qual permissão revogar (veja com /permissoes).")
    let standing = standingApprovals(ctx.approval)
    if not standing.hasStanding:
      return handledError("permissões permanentes não estão disponíveis")
    let revoked = standing.revoke($ctx.uid, key)
    if revoked.isErr:
      return handledError(revoked.error)
    return handledText("Permissão `" & key & "` revogada.")
  of ManageProactiveToolName:
    ## E22.3: a frase de desligamento chega aqui pela agente ("para de me
    ## mandar mensagem sozinho") — o mesmo comando do chat, via tool.
    let action = j{"action"}.getStr.strip
    let toolValue = j{"value"}.getStr.strip
    let commandValue = case action
                       of "enable": "sim"
                       of "disable": "não"
                       of "more": "mais"
                       of "less": "menos"
                       of "hours": "horario " & toolValue
                       of "sensitive":
                         "assuntos " & (if toolValue in ["off", "não", "nao", "false"]: "não"
                                        else: "livres")
                       else: ""
    if commandValue.len == 0:
      return handledError("manage_proactive: action inválida `" & action & "`")
    if ctx.memory.storedPreferences == nil or ctx.memory.savePreferences == nil:
      return handledError("preferências indisponíveis neste canal")
    let mem = ctx.memory
    let deps = PreferenceCommandDeps(
      readPreferences: proc(userId: UserId): Result[string, string] {.gcsafe, raises: [].} =
        mem.storedPreferences(userId),
      savePreferences: proc(userId: UserId; entries: seq[(string, string)]):
          Result[void, string] {.gcsafe, raises: [].} =
        let current = mem.storedPreferences(userId).valueOr("")
        var lines: seq[string]
        for line in current.splitLines:
          if line.strip.len > 0 and entries.allIt(not line.startsWith(it[0] & " =")):
            lines.add line
        for (key, value) in entries:
          lines.add key & " = \"" & value & "\""
        mem.savePreferences(userId, lines.join("\n")))
    let reply = try:
      deps.runProactiveCommand(ctx.uid, commandValue)
    except Exception as e:  ## effect boundary: callee raises are unannotated
      err(Result[string, string], e.msg)
    if reply.isErr:
      return handledError(reply.error)
    return handledText(reply.get)
  of WatchForToolName:
    ## E24.1: "me avisa se…" vira item persistido no estado da pessoa; o
    ## decisor (E24.2) avalia dentro da janela fluida.
    let action = j{"action"}.getStr.strip
    case action
    of "add":
      let item = addWatchItem(ctx.fs, ctx.paddockDir, j{"text"}.getStr,
                              int64(epochTime() * 1000))
      if item.isErr:
        return handledError(item.error)
      return handledText("Anotado: vou te avisar se " & item.get().text & ".")
    of "list":
      let items = watchItemsOf(ctx.fs, ctx.paddockDir)
      if items.len == 0:
        return handledText("Nenhum aviso pendente.")
      var lines = @["Avisos pendentes:"]
      for item in items:
        lines.add "- " & item.text & " (" & item.id & ")"
      return handledText(lines.join("\n"))
    of "remove":
      if removeWatchItem(ctx.fs, ctx.paddockDir, j{"id"}.getStr.strip):
        return handledText("Aviso removido.")
      return handledError("watch_for: nenhum aviso com esse id")
    else:
      return handledError("watch_for: action inválida `" & action & "`")
  of ManageTasksToolName:
    let tasksCtx = parseManageTasksContext(j).valueOr:
      return handledError(error)
    let reply = performManageTasks(ctx.fs, ctx.paddockDir, tasksCtx,
                                   int64(epochTime() * 1000),
                                   TaskAgenda(schedules: ctx.schedules, userId: $ctx.uid,
                                              channel: $ctx.channel)).valueOr:
      return handledError(error)
    return handledText(reply)
  of ManageAgentsToolName:
    let agentCtx = parseManageAgentsContext(j).valueOr:
      return handledError(error)
    let reply = performManageAgents(ctx.fs, ctx.paddockDir, agentCtx).valueOr:
      return handledError(error)
    return handledText(reply)
  of ManageSkillsToolName:
    let skillCtx = parseManageSkillsContext(j).valueOr:
      return handledError(error)
    let reply = performManageSkills(
      ctx.fs, ctx.memory, ctx.uid, buildManageSkillsValue(skillCtx),
      registry = (if skillCtx.registry.len > 0: skillCtx.registry
                  else: skillRegistry(ctx.env)),
    ).valueOr:
      return handledError(error)
    return handledText(reply)
  else:
    return NativeToolResult(handled: false)
