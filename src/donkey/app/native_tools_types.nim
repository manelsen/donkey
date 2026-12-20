## native_tools_types — the native tool contract.
##
## NativeToolResult, NativeCtx and the parse-context types, plus the result
## builders every handler shares (handledText/Error/Outcome, checkpoint and
## rewind builders). Dispatch lives in native_dispatch; implementations in
## app/tools/*.

import std/[json, options, strutils]
import chronos
import ../core/tooling/structured_tool_result
import ../core/log
import ../ports/fs
import ../ports/http as httpPort
import ../ports/memory
import ../ports/provider
import ../domain/message
import ../domain/subagent_pure
import ../config/types as cfgTypes
import ./approval_runtime
import ./provider_executor
import ./sandbox
import ./session_manager
import ./session_state
import ./tools/text_tools
import ./editor_files
import ./computer_runtime
import ../ports/reminders
import ../ports/schedules
import ../ports/attachment_store
import ../ports/dispatch
import ../ports/process
import ../config/environment

const
  AskInterruptedText* = "Error: ask interrupted."
    ## Wake-up the ingress sends when a new API turn cancels the open ask. The
    ## tool loop stops the batch on this result instead of starting the next
    ## tool, so the old turn cannot block on a second question.



type
  NativeToolResult* = object
    handled*:       bool
    text*:          string
    resultKind*:    ToolResultKind
    newHistory*:    Option[ConversationHistory]
    checkpointNow*: bool
    outbound*:      Option[OutboundMessage]
      ## Set when the tool produced a message the channel must deliver
      ## (`executeNativeCategory` enqueues it once).

# ── Context types (parsing only — execution delegated to tool modules) ────────

type
  SpawnSubagentFn* = proc(request: SubagentRequest):
      Future[SubagentSpawnResult] {.gcsafe, raises: [].}
  AwaitSubagentFn* = proc(subagentId: string; stopGeneration: uint64;
                          userId: string; userInterrupt: uint64):
      Future[SubagentResult] {.gcsafe, raises: [].}
  ListSubagentsFn* = proc(): seq[SubagentInfo] {.gcsafe, raises: [].}
  CancelSubagentFn* = proc(subagentId: string):
      Future[bool] {.gcsafe, raises: [].}
  BeforeEffectFn* = proc(toolName: string) {.gcsafe, raises: [].}

  NativeCtx* = object
    uid*:          UserId
    channel*:      ChannelKind
    bridgeToken*:  uint64   ## the turn behind an API stream (an editor's), or 0
    editorFiles*:  EditorFileRequests   ## E10.5: reading in the editor; nil = off
    githubPolicy*: GithubPolicy   ## E11.3: what GitHub writes may do, per repository
    outbox*:       AsyncQueue[OutboundMessage]
    session*:      ptr SessionEntry
    memory*:       MemoryRuntimePort
    reminders*:    ReminderPort
    schedules*:    SchedulePort  ## where manage_schedules keeps the user's jobs
    fs*:           FsRuntimePort
    process*:      ProcessRuntimePort
    attachments*:  AttachmentStorePort  ## where generated files (speech) are kept
    completeFn*:   CompleteFn
    asyncCompleteFn*: AsyncCompleteFn
    readerComplete*:  AsyncCompleteFn  ## leitor multimodal (E18.4); nil = sem leitor
    isGroup*:       bool     ## a conversa é de grupo (a aprovação vai ao privado, E20.5)
    dmTarget*:      string   ## destino DM do dono no canal, quando há grupo
    http*:         httpPort.HttpRuntimePort
    searchApiKey*: string
    env*:          Environment  ## the snapshot tool settings are read from
    webAllowlist*: seq[string]
    toolWebPolicy*: seq[cfgTypes.ToolWebPolicy]
    tools*:        seq[ToolDescription]
    approval*:     ApprovalService
    log*:          Logger
    paddockDir*:   string
    replyTo*:      string   ## inbound reply anchor, so a voice note stays in the forum topic
    sandboxMode*:  SandboxMode
    dispatch*:     DispatchPort  ## E26.2: o despachante (nil = caminho direto de dev)
    computers*:    ComputerRuntime  ## E27.2: o computador da pessoa (nil = sandbox efêmero)
    sandboxRuntimeCmd*: string
    sandboxImage*: string
    sandboxAllowHostFallback*: bool
    sandboxAllowNetwork*: bool
    sandboxReadOnlyRootfs*: bool
    sandboxFault*: string  ## a mount mismatch found at startup: sandboxed tools are refused; empty = none
    ## Subagent policy. `restrictTools=false` is the normal parent session;
    ## a child sets it to true and only the listed names may execute.
    restrictTools*: bool
    allowedTools*: seq[string]
    subagentId*: string
    subagentDepth*: int
    stopGeneration*: uint64
    userInterrupt*: uint64   ## per-user /stop counter captured at turn start
    scopeSessionId*: string
    budget*: SubagentUsage
    budgetLimits*: SubagentLimits
    spawnSubagent*: SpawnSubagentFn
    awaitSubagent*: AwaitSubagentFn
    listSubagents*: ListSubagentsFn
    cancelSubagent*: CancelSubagentFn
    beforeEffect*: BeforeEffectFn
      ## Called before a tool with an effect runs (the turn journal's
      ## write-ahead, app/orchestrator); nil when nothing is journalled.

  NativeToolCategoryHandler* = proc(tc: ToolCallRequest;
                                   ctx: NativeCtx;
                                   state: SessionState;
                                   history: ConversationHistory;
                                   j: JsonNode;
                                  ): Future[NativeToolResult] {.nimcall, gcsafe, raises: [].}


proc handledText*(text: string): NativeToolResult {.gcsafe, raises: [].} =
  NativeToolResult(handled: true, text: text, resultKind: trkOutput)

proc handledError*(text: string): NativeToolResult {.gcsafe, raises: [].} =
  NativeToolResult(handled: true, text: text, resultKind: trkOperationalError)

proc handledSubagentResult*(subagentResult: SubagentResult): NativeToolResult
                                                       {.gcsafe, raises: [].} =
  ## The JSON contract is stable even on failure; only the result kind marks
  ## the operational error for the parent loop.
  NativeToolResult(
    handled: true,
    text: $subagentResult.toJson(),
    resultKind: if subagentResult.status in {ssFailed, ssTimedOut, ssCancelled}:
                  trkOperationalError
                else:
                  trkOutput,
  )

proc handledStructured*(value: StructuredToolResult): NativeToolResult {.gcsafe, raises: [].} =
  NativeToolResult(handled: true, text: value.toJson(), resultKind: value.kind)

proc normalizedErrorMessage*(text: string): string =
  if text.startsWith("Error: "): text["Error: ".len .. ^1]
  else: text

func isOperationalErrorText*(text: string): bool =
  text.startsWith("Error:") or
  text.startsWith("HTTP error ") or
  text.startsWith("Tavily API error ")

proc handledOutcome*(text: string): NativeToolResult {.gcsafe, raises: [].} =
  if isOperationalErrorText(text):
    handledError(text)
  else:
    handledText(text)

proc buildCheckpointResult*(state: SessionState): NativeToolResult {.gcsafe, raises: [].} =
  NativeToolResult(
    handled: true,
    text: "Checkpoint " & $state.checkpoints.len & " saved.",
    resultKind: trkOutput,
    checkpointNow: true,
  )

proc buildSubmitResult*(j: JsonNode): NativeToolResult {.gcsafe, raises: [].} =
  handledText(j.getOrDefault("result").getStr(""))

proc buildRewindResult*(state: SessionState; idx: int): Result[NativeToolResult, string] {.gcsafe, raises: [].} =
  if idx < 0 or idx >= state.checkpoints.len:
    return err("Error: checkpoint index " & $idx & " out of range (0.." &
               $(state.checkpoints.len - 1) & ").")
  let restored = state.checkpoints[idx]
  ok(NativeToolResult(
    handled: true,
    text: "Rewound to checkpoint " & $idx & ".",
    resultKind: trkOutput,
    newHistory: some(restored),
  ))

# ── Job management helpers ────────────────────────────────────────────────────
