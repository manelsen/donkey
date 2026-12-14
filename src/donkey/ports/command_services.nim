## CommandServicesPort — what the command dispatcher needs from the outside.
##
## The dispatcher in `app/command_dispatch` decides which command does what;
## this port gives it the effects (memory reads and writes, provider pings,
## diagnostics, skill installs) without importing adapters. Every operation
## returns `Result`: an implementation reports failures instead of raising,
## so no exception leaves a channel drain loop.

import ../core/pipeops
import ../core/types

type
  CommandTextFn* = proc(userId: UserId): Result[string, string] {.gcsafe.}
  CommandArgFn* = proc(userId: UserId; value: string): Result[string, string] {.gcsafe.}
  CommandCountFn* = proc(userId: UserId; sessionCount: int): Result[string, string] {.gcsafe.}

  ToolCounts* = object
    tools*:   int  ## native tools available to a session
    clients*: int  ## connected MCP clients

  GithubCommandFn* = proc(userId: UserId; value: string; privateChat: bool): Result[string, string] {.gcsafe.}

  CommandServicesPort* = object
    about*:       CommandCountFn  ## runtime overview
    doctor*:      CommandCountFn  ## diagnostics report
    status*:      CommandCountFn  ## provider, prefs and counters
    ping*:        CommandTextFn   ## round-trip to the user's provider
    memoryView*:  CommandTextFn   ## what the agent remembers about the user
    clearMemory*: proc(userId: UserId): Result[void, string] {.gcsafe.}
    skill*:       CommandArgFn    ## /skill subcommands
    models*:      CommandArgFn    ## /models text form
    think*:       CommandArgFn    ## /think text form
    budget*:      CommandArgFn    ## /budget text form
    voice*:       CommandArgFn    ## /voz (E19.1)
    transcript*:  CommandArgFn    ## /transcricao (E19.1)
    short*:       CommandArgFn    ## /curto (E19.1)
    long*:        CommandArgFn    ## /longo (E19.1)
    permissions*: CommandArgFn    ## /permissoes (E21.3)
    proactive*:   CommandArgFn    ## /proativo (E22.3)
    avisa*:       CommandArgFn    ## /avisa (E24.1)
    taskBoard*:   CommandTextFn   ## the person's task board (/tasks, E4.3)
    editor*:      CommandArgFn    ## /editor (E10.2): confirm a code, list, revoke
    github*:      GithubCommandFn ## /github (E11.2): the person's token, only in a private chat
    secret*:      GithubCommandFn ## /secret: the person's encrypted vault, only in a private chat
    senha*:       GithubCommandFn ## /senha: browser logins in the vault (E29.1), text only
    channelPrefs*: proc(userId: UserId): Result[ChannelPrefs, string] {.gcsafe.}
    savePreference*: proc(userId: UserId; key, value: string): Result[void, string] {.gcsafe.}
    toolCounts*: proc(): ToolCounts {.gcsafe.}
      ## The tools the runtime has now: a query like every other field, so
      ## the port holds operations only.
