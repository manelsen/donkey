## Tests for pure subagent policy and budget logic.

import std/[json, strutils, unittest]
import donkey/domain/subagent_pure
import donkey/domain/tools/ptc_pure

proc runTests*() =
  suite "subagent_pure":

    test "subagent affinity is deterministic and delimiter-safe":
      let a = subagentConversationScope("user", "a/subagent/b", "c")
      check a == subagentConversationScope("user", "a/subagent/b", "c")
      # The old slash concatenation was identical for these two triples.
      check a != subagentConversationScope("user", "a", "b/subagent/c")
      check a != subagentConversationScope("other", "a/subagent/b", "c")
      check a != subagentConversationScope("user", "a/subagent/b", "other")
      check subagentConversationScope("", "1:abc", "x") !=
        subagentConversationScope("1:abc", "", "x")

    test "default policy is read-only and includes session_search":
      let tools = defaultSubagentTools()
      check "session_search" in tools
      check "read_file" in tools
      check "fs_read" in tools
      for denied in ["bash", "fs_write", "edit_file",
                     "spawn_subagent", "manage_skills", "task"]:
        check denied notin tools
        check denied notin SubagentReadTools
        check denied in SubagentHardDeniedTools
      ## execute_code is opt-in programmatic tool calling, not a default tool.
      check "execute_code" notin tools
      check "execute_code" in SubagentProgrammaticTools
      check "execute_code" notin SubagentHardDeniedTools

    test "explicit tool requests cannot escalate":
      check resolveSubagentTools(@["session_search", "fs_read"]).tools ==
            @["session_search", "fs_read"]
      check "bash" in resolveSubagentTools(@["bash"]).denied
      check resolveSubagentTools(@["execute_code"]).tools == @["execute_code"]
      check "mcp_unknown" in resolveSubagentTools(@["mcp_unknown"]).unknown
      check resolveSubagentTools(@["session_search", "session_search"]).tools ==
            @["session_search"]
      var tooMany: seq[string]
      for i in 0 .. SubagentMaxRequestedTools:
        tooMany.add("session_search")
      check resolveSubagentTools(tooMany).error.len > 0

    test "PTC in a child is the intersection with the child's tools":
      ## execute_code is opt-in, but the script inside it can only reach the
      ## read-only PTC allowlist intersected with what the child itself got.
      let childTools =
        resolveSubagentTools(@["execute_code", "read_file", "web_search"]).tools
      check "execute_code" in childTools
      let allowed = ptcAllowedTools(childTools, true, childTools)
      check "read_file" in allowed
      check "web_search" in allowed
      check "execute_code" notin allowed
      ## A parent-only tool never enters the child's script allowlist.
      check ptcAllowedTools(@["read_file", "bash"], true, childTools) ==
        @["read_file"]

    test "limits are clamped and zero means default":
      let defaults = defaultSubagentLimits()
      check defaults.maxToolCalls == SubagentDefaultMaxToolCalls
      check defaults.maxTokens == SubagentDefaultMaxTokens

      let clamped = clampSubagentLimits(SubagentLimits(
        maxToolCalls: 1_000,
        maxTokens: 1_000_000,
        maxDurationMs: 99_999_999,
      ))
      check clamped.maxToolCalls == SubagentMaxToolCalls
      check clamped.maxTokens == SubagentMaxTokens
      check clamped.maxDurationMs == SubagentMaxDurationMs

      let zeros = clampSubagentLimits(SubagentLimits())
      check zeros.maxToolCalls == SubagentDefaultMaxToolCalls
      check zeros.maxTokens == SubagentDefaultMaxTokens
      check zeros.maxDurationMs == SubagentDefaultMaxDurationMs

    test "task and depth validation fail closed":
      check spawnDepthError(0).len == 0
      check "depth" in spawnDepthError(1)

      let request = SubagentRequest(task: "summarize this")
      check subagentRequestError(request, 0).len == 0
      check subagentRequestError(SubagentRequest(task: ""), 0).len > 0
      check subagentRequestError(
        SubagentRequest(task: "x", context: repeat("c", SubagentMaxContextChars + 1)),
        0).len > 0

    test "budget decisions cover time, tokens, calls and cancellation":
      let limits = SubagentLimits(maxToolCalls: 2, maxTokens: 10,
                                  maxDurationMs: 1_000)
      let usage = SubagentUsage(startedAtMonoMs: 1_000)
      check checkBudget(usage, limits, 1_500) == bdOk
      usage.recordToolCall(1_500)
      check checkBudget(usage, limits, 1_600) == bdOk
      usage.recordToolCall(1_600)
      check checkBudget(usage, limits, 1_700) == bdToolCallsExceeded

      let tokenUsage = SubagentUsage(startedAtMonoMs: 1_000)
      tokenUsage.recordTokens(5, 5, 1_100)
      check tokenUsage.totalTokens == 10
      check checkBudget(tokenUsage, limits, 1_200) == bdTokensExceeded
      tokenUsage.recordTokens(1, 0, 1_300)
      check tokenUsage.totalTokens == 11
      check checkBudget(tokenUsage, limits, 1_400) == bdTokensExceeded

      let lateUsage = SubagentUsage(startedAtMonoMs: 1_000)
      check checkBudget(lateUsage, limits, 2_000) == bdOk
      check checkBudget(lateUsage, limits, 2_001) == bdTimeExceeded

      let cancelled = SubagentUsage(
        startedAtMonoMs: 1_000, cancelled: true,
        toolCalls: 99, inputTokens: 999, outputTokens: 999)
      check checkBudget(cancelled, limits, 9_999) == bdCancelled

    test "background result becomes a parent-facing message":
      let done = SubagentResult(subagentId: "sub-9", status: ssCompleted,
                                text: "resultado final")
      check formatSubagentCompletion(done) ==
        "[Subagente sub-9 completed]\n\nresultado final"
      let failed = SubagentResult(subagentId: "sub-9", status: ssFailed,
                                  error: "falhou")
      check "falhou" in formatSubagentCompletion(failed)
      let cancelled = SubagentResult(subagentId: "sub-9", status: ssCancelled)
      check "cancelado" in formatSubagentCompletion(cancelled)

    test "delivered completions are bounded and queryable after pruning":
      var delivered = initDeliveredCompletions(limit = 2)
      delivered.rememberDelivered(SubagentResult(subagentId: "sub-1",
        status: ssCompleted, text: "one", inputTokens: 1, outputTokens: 2))
      delivered.rememberDelivered(SubagentResult(subagentId: "sub-2",
        status: ssFailed, text: "two"))
      check delivered.deliveredResult("sub-1").text == "one"
      ## Re-recording the same id updates it in place instead of growing.
      delivered.rememberDelivered(SubagentResult(subagentId: "sub-1",
        status: ssCompleted, text: "one updated"))
      check delivered.entries.len == 2
      check delivered.deliveredResult("sub-1").text == "one updated"
      ## The limit evicts the oldest entry, not the newest.
      delivered.rememberDelivered(SubagentResult(subagentId: "sub-3",
        status: ssCompleted, text: "three"))
      check delivered.entries.len == 2
      check delivered.deliveredResult("sub-1").subagentId.len == 0
      check delivered.deliveredResult("sub-2").text == "two"
      check delivered.deliveredResult("sub-3").text == "three"

    test "an already delivered note keeps status and usage, not the payload":
      let delivered = SubagentResult(subagentId: "sub-9", status: ssCompleted,
                                     text: "resultado final", toolCalls: 4,
                                     inputTokens: 10, outputTokens: 5,
                                     durationMs: 120)
      let note = alreadyDeliveredNote(delivered)
      check note.subagentId == "sub-9"
      check note.status == ssCompleted
      check note.toolCalls == 4
      check note.inputTokens == 10
      check note.outputTokens == 5
      check note.durationMs == 120
      check "already delivered" in note.text
      check "resultado final" notin note.text

    test "structured results always carry the contract fields":
      let res = SubagentResult(
        subagentId: "sub-1",
        status: ssCompleted,
        text: "done",
        toolCalls: 2,
        inputTokens: 10,
        outputTokens: 3,
        durationMs: 42,
      )
      let j = res.toJson()
      check j["subagent_id"].getStr() == "sub-1"
      check j["status"].getStr() == "completed"
      check j["text"].getStr() == "done"
      check j["tool_calls"].getInt() == 2
      check j["input_tokens"].getInt() == 10
      check j["duration_ms"].getInt() == 42
      check not j.hasKey("cost_usd")

      var priced = res
      priced.hasCost = true
      priced.costUsd = 0.25
      check priced.toJson()["cost_usd"].getFloat() == 0.25

      let spawn = SubagentSpawnResult(subagentId: "sub-2", status: ssRunning)
      check spawn.toJson()["status"].getStr() == "running"

    test "list info reports age and usage":
      let info = SubagentInfo(
        subagentId: "sub-3",
        status: ssRunning,
        createdAtMs: 1_000,
        lastActivityMs: 1_500,
        usage: SubagentUsage(toolCalls: 2, inputTokens: 5, outputTokens: 7),
      )
      let j = info.toJson(2_000)
      check j["age_ms"].getInt() == 1_000
      check j["last_activity_age_ms"].getInt() == 500
      check j["tool_calls"].getInt() == 2
      check j["input_tokens"].getInt() == 5
      check j["output_tokens"].getInt() == 7

when isMainModule:
  runTests()
