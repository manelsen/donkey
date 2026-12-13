## approval_runtime — approval policy, request/wait loop and chat/CLI helpers.
##
## The application layer owns the decision flow. Channel adapters only call
## `tryHandleApprovalInput` with message text or inline callback data; the
## file-backed store is injected through `ApprovalStorePort`.

import ../config/environment
import std/[options, os, parseutils, strutils]
import chronos
import chronos/asyncsync
import ../core/log
import ../core/pipeops
import ../core/security/approval
import ../core/types
import ../core/utf8
import ../domain/message
import ../domain/approval_reply_pure
import ../domain/text_format
import ../ports/approval

export options

type
  ApprovalService* = ref object
    store:     ApprovalStorePort
    tools:     seq[string]
    timeoutMs: int64
    standing:  StandingApprovalPort   ## approvals that stand (E5.2)

var gApprovalService* {.threadvar.}: ApprovalService
  ## Configured at startup on the main thread, which then runs the daemon loop
  ## where turns read it: thread-local to that loop, gcsafe without a cast.

func defaultApprovalTools*(): seq[string] =
  ## High-risk tools that ask for confirmation by default. Set
  ## DONKEY_APPROVAL_TOOLS=none to disable the gate.
  @["bash", "edit_file", "fs_write", "fs_mkdir", "fs_copy", "fs_move",
    "fs_remove", "text_replace", "cp", "mv", "rm", "mkdir",
    "archive_extract", "archive_create", "execute_code",
    "editor_read_file"]   ## E10.5: what the person has open in their editor

proc parseApprovalTools*(raw: string): seq[string] =
  let value = raw.strip.toLowerAscii()
  if value.len == 0:
    return defaultApprovalTools()
  if value in ["none", "off", "disabled"]:
    return @[]
  for part in value.split(','):
    let item = part.strip
    if item.len > 0 and item notin result:
      result.add(item)

proc configureApprovalService*(store: ApprovalStorePort;
                               tools: seq[string];
                               timeoutSec = 300.0;
                               standing = StandingApprovalPort()) =
  gApprovalService = ApprovalService(
    store:     store,
    tools:     tools,
    timeoutMs: int64(max(10.0, timeoutSec) * 1000.0),
    standing:  standing,
  )

proc standingApprovals*(service: ApprovalService): StandingApprovalPort =
  if service.isNil: StandingApprovalPort() else: service.standing

proc configureApprovalServiceFromEnv*(store: ApprovalStorePort; env: Environment;
                                      standing = StandingApprovalPort()) =
  var timeoutSec = 300.0
  let rawTimeout = env.stripped("DONKEY_APPROVAL_TIMEOUT_SEC")
  if rawTimeout.len > 0:
    var parsed: float
    let consumed = parseutils.parseFloat(rawTimeout, parsed)
    if consumed > 0 and consumed == rawTimeout.len:
      timeoutSec = parsed
  configureApprovalService(store, parseApprovalTools(env.get("DONKEY_APPROVAL_TOOLS")),
                           timeoutSec, standing)

proc resetApprovalService*() =
  gApprovalService = nil

proc currentApprovalService*(): ApprovalService {.gcsafe.} =
  gApprovalService

proc requiresApproval*(toolName: string): bool =
  gApprovalService != nil and
    ("*" in gApprovalService.tools or toolName in gApprovalService.tools)

proc requiresApproval*(service: ApprovalService; toolName: string): bool =
  service != nil and ("*" in service.tools or toolName in service.tools)

func approvalInputSummary*(inputJson: string): string =
  ## Full JSON input for an MCP/external tool; empty means it is too large to
  ## display safely for approval.
  const MaxApprovalSummaryChars = 1500
  result = inputJson.replace("\r\n", "\\n")
                    .replace("\n", "\\n")
                    .replace("\r", "\\r")
                    .strip
  if result.len == 0:
    result = "(sem detalhes)"
  if result.len > MaxApprovalSummaryChars:
    result = ""

proc approvalMessage*(request: ApprovalRequest; pendingIndex = 0;
                        pendingTotal = 0): string =
  ## E20.4 (A4/A-I2): começa pela frase do código (≤140 chars, sem emoji no
  ## início), depois como responder, depois o resumo inteiro. Com vários
  ## pendentes, o pedido traz o seu número (A2).
  var first = approvalFirstLine(request)
  var answerLine = "Responda sim ou não."
  if pendingTotal > 1 and pendingIndex > 0:
    let suffix = " (pedido " & $pendingIndex & " de " & $pendingTotal & ")"
    if first.len + suffix.len > 140:
      first = clipUtf8(first, 140 - suffix.len)
    first.add suffix
    answerLine = "Responda sim " & $pendingIndex & " ou não " & $pendingIndex & "."
  first & "\n" & answerLine & "\n\n" &
  escapeMarkdownInline(request.summary) & "\n\n" &
  "*Ferramenta:* `" & codeSpanText(request.toolName) & "` · *ID:* `" &
  codeSpanText(request.id) & "`\n" &
  "Use `/approve " & request.id & "` ou `/deny " & request.id & "`.\n" &
  "Expira em " & $((request.expiresAtMs - request.createdAtMs) div 1000) & "s."

func approvalKeyboard*(request: ApprovalRequest): seq[seq[(string, string)]] =
  @[@[
    ("✅ Aprovar", approvalCallbackData(request.id, true)),
    ("❌ Negar", approvalCallbackData(request.id, false)),
  ]]

proc listPendingText*(userId = ""): string {.gcsafe.} =
  let service = currentApprovalService()
  if service == nil:
    return "Aprovações não configuradas."
  let pending = service.store.listPending(userId)
  if pending.isErr:
    return "Erro ao ler aprovações: " & pending.error
  if pending.get().len == 0:
    return "Nenhuma aprovação pendente."
  result = "🗳️ *Aprovações pendentes*\n"
  var n = 0
  for request in pending.get():
    inc n
    result.add("\n" & $n & ". `" & codeSpanText(request.id) & "` — `" &
               codeSpanText(request.toolName) & "` — " &
               escapeMarkdownInline(request.summary))
  result.add("\n\nUse `/approve <id>` ou `/deny <id>`.")

proc cancelPendingApprovals*(userId: UserId) {.gcsafe, raises: [].} =
  ## Denies every pending request for a user. Used by /stop and /new so an
  ## approval cannot revive a turn that the user just aborted.
  let service = currentApprovalService()
  if service == nil:
    return
  let pending = service.store.listPending($userId)
  if pending.isOk:
    for request in pending.get():
      discard service.store.decide(request.id, $userId, false, admin = true)

proc awaitDecision(service: ApprovalService; request: ApprovalRequest;
                   userId: UserId; log: Logger;
                   shouldStop: proc(): bool {.gcsafe, raises: [].}):
                   Future[ApprovalDecision] {.async.} =
  ## Polls the store until the request is decided, expires or the turn stops.
  let deadline = epochMs() + service.timeoutMs
  while epochMs() < deadline:
    if shouldStop != nil and shouldStop():
      log.info("approval cancelled by stop id=" & request.id)
      discard service.store.decide(request.id, $userId, approved = false,
                                   admin = true)
      return adDenied
    let status = service.store.status(request.id)
    if status.isOk:
      case status.get()
      of apsApproved:
        log.info("approval approved id=" & request.id)
        return adApproved
      of apsDenied:
        log.info("approval denied id=" & request.id)
        return adDenied
      of apsExpired:
        return adTimeout
      of apsPending:
        discard
    elif status.error.contains("not found"):
      return adTimeout
    else:
      log.warn("approval status failed: " & status.error)
    await sleepAsync(chronos.milliseconds(500))

  discard service.store.decide(request.id, "", false, admin = true)
  log.warn("approval timed out id=" & request.id)
  return adTimeout


proc requestAndWait*(service: ApprovalService;
                     userId: UserId;
                     channel: ChannelKind;
                     outbox: AsyncQueue[OutboundMessage];
                     toolName, summary: string;
                     log: Logger;
                     shouldStop: proc(): bool {.gcsafe, raises: [].} = nil;
                     bridgeToken: uint64 = 0;
                     always = false;
                     isGroup = false;
                     dmTarget = ""):
                     Future[ApprovalDecision] {.async.} =
  ## Creates a pending request, notifies the user and polls until a decision
  ## or timeout. Only channel adapters and `ctl` can decide; the requester can
  ## approve through `/approve` or an inline callback.
  ## `always`: a caller whose own policy decided to ask (E11.3: a GitHub
  ## write) asks whatever DONKEY_APPROVAL_TOOLS lists; without a service it
  ## is denied, never let through.
  if service == nil:
    return (if always: adDenied else: adApproved)
  if not always and not requiresApproval(service, toolName):
    return adApproved
  if shouldStop != nil and shouldStop():
    return adDenied
  let created = service.store.create(
    $userId, $channel, toolName, summary, service.timeoutMs)
  if created.isErr:
    log.warn("approval create failed: " & created.error)
    return adDenied
  let request = created.get()
  log.info("approval requested id=" & request.id & " tool=" & toolName &
           " user=" & $userId)
  var pendingIndex = 0
  var pendingTotal = 0
  let pendingNow = service.store.listPending($userId)
  if pendingNow.isOk:
    pendingTotal = pendingNow.get().len
    for i, p in pendingNow.get():
      if p.id == request.id: pendingIndex = i + 1
  await outbox.put(OutboundMessage(
    userId: userId,
    channel: channel,
    text: approvalMessage(request, pendingIndex, pendingTotal),
    keyboard: approvalKeyboard(request),
    bridgeToken: bridgeToken,   ## an editor's turn: asked in its stream (E10.4)
    directChatId: (if isGroup: dmTarget else: ""),
  ))
  if isGroup and dmTarget.len > 0:
    ## A6: no grupo fica só o aviso; o pedido em si foi ao privado acima.
    await outbox.put(OutboundMessage(
      userId: userId,
      channel: channel,
      text: "Pedi sua confirmação no privado.",
      bridgeToken: bridgeToken,
    ))

  return await awaitDecision(service, request, userId, log, shouldStop)

func standingApprovalMessage(title: string; request: ApprovalRequest): string =
  ## E20.4: a mesma primeira frase do código — aqui, o título humano do
  ## caso ("sampling de <servidor>"), cortado nos 140 caracteres.
  clipUtf8(title, 140) & "\nResponda sim ou não.\n\n" &
  escapeMarkdownInline(request.summary) & "\n\n" &
  "*Sempre* deixa de perguntar para este caso; revogue com " &
  "`donkey ctl approval standing revoke`.\n" &
  "Expira em " & $((request.expiresAtMs - request.createdAtMs) div 1000) & "s."

func standingApprovalKeyboard(request: ApprovalRequest): seq[seq[(string, string)]] =
  @[@[
    ("✅ Desta vez", approvalCallbackData(request.id, true)),
    ("♾️ Sempre", approvalAlwaysCallbackData(request.id)),
    ("❌ Negar", approvalCallbackData(request.id, false)),
  ]]

proc requestStandingApproval*(service: ApprovalService;
                              userId: UserId;
                              channel: ChannelKind;
                              outbox: AsyncQueue[OutboundMessage];
                              key, title, summary: string;
                              log: Logger;
                              shouldStop: proc(): bool {.gcsafe, raises: [].} = nil;
                              isGroup = false;
                              dmTarget = ""):
                              Future[ApprovalDecision] {.async.} =
  ## Always asks, whatever the tool list, unless an approval stands for this
  ## person and `key`: once, always (it then stands) or deny. Without an
  ## approval service there is nobody to ask, so it is denied.
  if service == nil:
    return adDenied
  if service.standing.hasStanding and service.standing.has($userId, key):
    log.info("approval stands user=" & $userId & " key=" & key)
    return adApproved
  let created = service.store.create($userId, $channel, key, summary, service.timeoutMs)
  if created.isErr:
    log.warn("approval create failed: " & created.error)
    return adDenied
  let request = created.get()
  log.info("approval requested id=" & request.id & " key=" & key & " user=" & $userId)
  await outbox.put(OutboundMessage(userId: userId, channel: channel,
    text: standingApprovalMessage(title, request),
    keyboard: standingApprovalKeyboard(request),
    directChatId: (if isGroup: dmTarget else: "")))
  if isGroup and dmTarget.len > 0:
    await outbox.put(OutboundMessage(userId: userId, channel: channel,
      text: "Pedi sua confirmação no privado."))
  return await awaitDecision(service, request, userId, log, shouldStop)

proc tryHandleApprovalInput*(userId: UserId; text: string): Option[string] {.gcsafe.} =
  ## Handles `/approve`, `/deny`, `/poll` and inline callback data. Returns
  ## none when the input is not an approval command.
  let service = currentApprovalService()
  if service == nil:
    return none(string)
  let value = text.strip
  if isPollCommand(value):
    return some(listPendingText($userId))
  let command = parseApprovalCommand(value)
  if command.isSome:
    let (id, approved) = command.get
    let res = service.store.decide(id, $userId, approved, admin = false)
    if res.isErr:
      return some("Erro: " & res.error)
    return some(if approved: "✅ Aprovado." else: "❌ Negado.")
  ## Um "sim"/"não" solto (E20.2, A1/A2): decide o único pendente; com
  ## vários e sem número, lista numerada; com número, decide o nº N. Sem
  ## pendente, nada é interceptado — a mensagem segue para a agente.
  let reply = parseApprovalReply(value)
  if reply.kind != arkNone:
    let pending = service.store.listPending($userId)
    if pending.isErr:
      return some("Erro ao ler aprovações: " & pending.error)
    let mine = pending.get()
    if mine.len == 0:
      return none(string)
    var target: ApprovalRequest
    if reply.number == 0:
      if mine.len > 1:
        return some(listPendingText($userId))
      target = mine[0]
    else:
      if reply.number > mine.len:
        return some("Não há aprovação nº " & $reply.number & " pendente.")
      target = mine[reply.number - 1]
    let approved = reply.kind == arkYes
    let decided = service.store.decide(target.id, $userId, approved, admin = false)
    if decided.isErr:
      return some("Erro: " & decided.error)
    if not approved:
      return some("❌ Negado.")
    if reply.always or reply.hours > 0:
      ## A-I5 (antecipado): a escrita do GitHub em política `ask` nunca vira
      ## permissão — a regra completa de chaves é o E21.2.
      if target.toolName == "github":
        return some("✅ Aprovado desta vez.")
      if service.standing.hasStanding:
        discard service.standing.grant($userId, target.toolName)
        return some("✅ Aprovado, e não pergunto mais neste caso.")
      return some("✅ Aprovado desta vez; aprovações permanentes não estão disponíveis.")
    return some("✅ Aprovado.")
  let always = parseAlwaysCallback(value)
  if always.isSome:
    let id = always.get
    let res = service.store.decide(id, $userId, true, admin = false)
    if res.isErr:
      return some("Erro: " & res.error)
    if not service.standing.hasStanding or service.store.lookup == nil:
      return some("✅ Aprovado desta vez; aprovações permanentes não estão disponíveis.")
    let request = service.store.lookup(id).valueOr:
      return some("✅ Aprovado desta vez; não foi possível guardar para sempre: " & error)
    service.standing.grant($userId, request.toolName).isOkOr:
      return some("✅ Aprovado desta vez; não foi possível guardar para sempre: " & error)
    return some("✅ Aprovado, e não pergunto mais neste caso.")
  let callback = parseApprovalCallback(value)
  if callback.isSome:
    let (id, approved) = callback.get
    let res = service.store.decide(id, $userId, approved, admin = false)
    if res.isErr:
      return some("Erro: " & res.error)
    return some(if approved: "✅ Aprovado." else: "❌ Negado.")
  none(string)
