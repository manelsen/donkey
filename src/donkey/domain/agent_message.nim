## agent_message — internal actor message bus types.

import ./message

type
  AgentMessageKind* = enum
    amkTask
    amkCancel
    amkResult
    amkError

  TaskKind* = enum
    tkUserMsg
    tkReset              ## clear profile/preferences and rerun onboarding
    tkLoadCtx
    tkSaveMem
    tkSavePrefs
    tkInvokeTool
    tkDebugToggle        ## toggles verbose debug mode in the orchestrator
    tkPersonalityChoice  ## payload = "personality:dim:valor" (inline keyboard callback)
    tkNameChoice         ## payload = "name:<chosen-name>" (name selection callback)
    tkCompact            ## trigger session context compaction
    tkNew                ## archive current session and clear context
    tkStop               ## abort current turn and return to idle
    tkRestart            ## alias for reset/new
    tkBind               ## associate chat with personality
    tkReasoningToggle    ## toggle chain-of-thought visibility
    tkHeartbeat          ## periodic proactive task from HEARTBEAT.md
    tkSchedule           ## proactive task fired by a persisted schedule (US-005)
    tkSubagentResult     ## background subagent completion delivered as a new turn
                         ## appended last: existing ordinals are part of the
                         ## message contract and must not move

  AgentMessage* = object
    kind*:     AgentMessageKind
    id*:       string
    taskKind*: TaskKind
    userId*:   string
    payload*:  string
    text*:     string
    channel*:  ChannelKind
    replyTo*:  string
    bridgeToken*: uint64   ## API turn generation copied from the inbound message
    route*:    string      ## recall requests: Backtrail's route for the
                           ## message ("" when unknown); sets recall's policy
    resumeOf*: string      ## a turn replayed after a crash: its journal id
                           ## (domain/turn_journal_pure); "" otherwise

func newTaskMsg*(id: string; kind: TaskKind; userId, payload: string;
                 channel = ckTelegram; replyTo = ""): AgentMessage =
  AgentMessage(kind: amkTask, id: id, taskKind: kind,
               userId: userId, payload: payload,
               channel: channel, replyTo: replyTo)

func newCancelMsg*(): AgentMessage =
  AgentMessage(kind: amkCancel)

func newResultMsg*(id, text: string): AgentMessage =
  AgentMessage(kind: amkResult, id: id, text: text, payload: text)

func newErrorMsg*(id, text: string): AgentMessage =
  AgentMessage(kind: amkError, id: id, text: text, payload: text)
