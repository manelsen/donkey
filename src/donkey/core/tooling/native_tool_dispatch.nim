## Pure native tool dispatch semantics.

type
  NativeToolCategoryKind* = enum
    ntckLegacy
    ntckShell
    ntckStructured
    ntckCode
    ntckWeb
    ntckUtility
    ntckSession
    ntckAgent

const
  LegacyNativeTools* = [
    "schedule_reminder",
    "current_time",
    "web_fetch",
  ]

  ShellNativeTools* = [
    "bash",
    "read_file",
    "edit_file",
  ]

  StructuredNativeTools* = [
    "fs_list",
    "fs_read",
    "fs_write",
    "fs_mkdir",
    "fs_copy",
    "fs_move",
    "fs_remove",
    "text_search",
    "text_read",
    "text_replace",
    "json_query",
    "table_query",
    "http_fetch",
    "archive_extract",
    "archive_create",
    "git_inspect",
  ]

  CodeNativeTools* = [
    "execute_code",
  ]

  WebNativeTools* = [
    "fetch",
    "web_search",
    "github",
    "delegate_to_agent",
  ]

  UtilityNativeTools* = [
    "calc",
    "render_mermaid",
    "inspect_image",
    "transcribe_audio",
    "text_to_speech",
    "send_file",
    "editor_read_file",
  ]

  SessionNativeTools* = [
    "ask",
    "todo_write",
    "checkpoint",
    "rewind",
    "manage_skills",
    "manage_agents",
    "manage_schedules",
    "manage_tasks",
    "revoke_permission",
    "manage_proactive",
    "watch_for",
    "skill_manage",
    "skill_view",
    "insights",
    "session_search",
    "memory_ingest",
  ]

  AgentNativeTools* = [
    "task",
    "submit_result",
    "report_finding",
    "cancel_job",
    "await",
    "spawn_subagent",
    "await_subagent",
    "list_subagents",
    "cancel_subagent",
    "ask_agent",
    "convene_agents",
  ]

func categoryTools(kind: NativeToolCategoryKind): seq[string] =
  case kind
  of ntckLegacy: @LegacyNativeTools
  of ntckShell: @ShellNativeTools
  of ntckStructured: @StructuredNativeTools
  of ntckCode: @CodeNativeTools
  of ntckWeb: @WebNativeTools
  of ntckUtility: @UtilityNativeTools
  of ntckSession: @SessionNativeTools
  of ntckAgent: @AgentNativeTools

func nativeToolCategoryOrder*(): seq[NativeToolCategoryKind] =
  @[ntckLegacy, ntckShell, ntckStructured, ntckCode, ntckWeb,
    ntckUtility, ntckSession, ntckAgent]

func classifyNativeTool*(name: string): seq[NativeToolCategoryKind] =
  for kind in nativeToolCategoryOrder():
    if name in kind.categoryTools:
      result.add(kind)

func isKnownNativeTool*(name: string): bool =
  classifyNativeTool(name).len > 0
