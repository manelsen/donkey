## approval — pure types and parsing for the tool approval gate.
##
## Approval requests are created before a risky native tool executes. The user
## can approve or deny through an inline callback (`approval:<id>:allow|deny`),
## a chat command (`/approve <id>` / `/deny <id>`) or the `ctl` CLI.

import std/[json, options, strutils]
import ../utf8

type
  ApprovalStatus* = enum
    apsPending  = "pending"
    apsApproved = "approved"
    apsDenied   = "denied"
    apsExpired  = "expired"

  ApprovalRequest* = object
    id*:          string
    userId*:      string
    channel*:     string
    toolName*:    string
    summary*:     string
    createdAtMs*: int64
    expiresAtMs*: int64
    remindedAtMs*: int64  ## lembrete de 3h já enviado (E20.6); 0 = ainda não
    status*:      ApprovalStatus

  ApprovalDecision* = enum
    adApproved
    adDenied
    adTimeout
    adPending     ## o turno seguiu sem resposta; o pedido continua vivo (E20.6)

const
  ApprovalPendingMs* = 24 * 3600 * 1000'i64  ## quanto um pedido espera a pessoa (A5b)
  ApprovalReminderMs* = 3 * 3600 * 1000'i64  ## lembrete único depois disto

const
  ApprovalIdLength* = 8
  ApprovalTerminalRetentionMs* = 3_600_000'i64 ## keep decisions for 1 hour

func isValidApprovalId*(id: string): bool =
  if id.len != ApprovalIdLength:
    return false
  for c in id:
    if c notin {'a'..'z', '0'..'9'}:
      return false
  true

func approvalCallbackData*(id: string; approved: bool): string =
  "approval:" & id & (if approved: ":allow" else: ":deny")

func approvalAlwaysCallbackData*(id: string): string =
  ## The "always" button: approve now, and let the approval stand for that
  ## person and key (PRD-roadmap E5.2).
  "approval:" & id & ":always"

func parseAlwaysCallback*(data: string): Option[string] =
  let parts = data.strip.split(':')
  if parts.len == 3 and parts[0] == "approval" and parts[2] == "always" and
      isValidApprovalId(parts[1]):
    return some(parts[1])
  none(string)

func parseApprovalCallback*(data: string): Option[tuple[id: string; approved: bool]] =
  let parts = data.strip.split(':')
  if parts.len != 3 or parts[0] != "approval":
    return none(tuple[id: string; approved: bool])
  if not isValidApprovalId(parts[1]):
    return none(tuple[id: string; approved: bool])
  case parts[2]
  of "allow": some((id: parts[1], approved: true))
  of "deny":  some((id: parts[1], approved: false))
  else:       none(tuple[id: string; approved: bool])

func parseApprovalCommand*(text: string): Option[tuple[id: string; approved: bool]] =
  let parts = text.strip.splitWhitespace()
  if parts.len != 2:
    return none(tuple[id: string; approved: bool])
  if not isValidApprovalId(parts[1]):
    return none(tuple[id: string; approved: bool])
  case parts[0]
  of "/approve": some((id: parts[1], approved: true))
  of "/deny":    some((id: parts[1], approved: false))
  else:          none(tuple[id: string; approved: bool])

func summaryFirstLine(summary: string): string =
  for line in summary.splitLines:
    let stripped = line.strip
    if stripped.len > 0:
      return stripped
  ""

proc jsonField(summary, field: string): string =
  ## Um campo string do JSON de entrada que o resumo carrega (resumos de
  ## ferramenta são o inputJson escapado); "" quando não parseia.
  try:
    parseJson(summary).getOrDefault(field).getStr("")
  except CatchableError:
    ""

proc approvalFirstLine*(request: ApprovalRequest): string =
  ## A primeira frase do código (A4/A-I2): gerada do pedido real (ferramenta,
  ## destino, ação), no máximo 140 caracteres, sem emoji nem símbolo no
  ## início — é o que o leitor de tela ouve primeiro.
  let tool = request.toolName
  let first = summaryFirstLine(request.summary)
  var line = ""
  if tool.startsWith("github "):
    line = first
  elif tool.startsWith("delegate_to_agent "):
    let agent = tool[len("delegate_to_agent ") .. ^1]
    var taskText = first
    let rest = request.summary.split("\n\n", 1)
    if rest.len > 1:
      taskText = summaryFirstLine(rest[1])
    line = "Enviar ao agente " & agent & ": " & taskText
  elif tool in ["bash", "execute_code", "cp", "mv", "rm", "mkdir"]:
    let cmd = jsonField(request.summary, "command")
    let shown = if cmd.len > 0: cmd else: first
    line = "Executar: " & summaryFirstLine(shown)
  elif tool in ["fs_write", "edit_file", "text_replace", "fs_remove", "rm",
                "fs_mkdir", "mkdir", "fs_copy", "cp", "fs_move", "mv",
                "archive_extract", "archive_create"]:
    var path = jsonField(request.summary, "path")
    if path.len == 0: path = jsonField(request.summary, "to")
    if path.len == 0: path = jsonField(request.summary, "destination")
    let verb = case tool
               of "fs_remove", "rm": "Apagar "
               of "fs_mkdir", "mkdir": "Criar a pasta "
               of "fs_copy", "cp": "Copiar para "
               of "fs_move", "mv": "Mover para "
               of "archive_extract": "Extrair "
               of "archive_create": "Criar arquivo "
               else: "Escrever em "
    line = verb & (if path.len > 0: path else: first)
  else:
    line = tool & ": " & first
  line = clipUtf8(line, 139)
  line

func isPollCommand*(text: string): bool =
  text.strip == "/poll"

func isExpired*(request: ApprovalRequest; nowMs: int64): bool =
  request.status == apsPending and nowMs >= request.expiresAtMs

func parseStatus*(raw: string): Option[ApprovalStatus] =
  case raw
  of "pending":  some(apsPending)
  of "approved": some(apsApproved)
  of "denied":   some(apsDenied)
  of "expired":  some(apsExpired)
  else:          none(ApprovalStatus)

func isApprovalCommandText*(text: string): bool =
  ## Behavior derived from hermes-agent (MIT) fix b0939d9210; see
  ## docs/hermes-mining/telegram/CASES.md#tg-015
  ##
  ## `/approve <id>` and `/deny <id>` are the format the bot announces. In a
  ## group with the mention gate on, they must still work without a mention.
  let parts = text.strip.splitWhitespace()
  parts.len == 2 and parts[0] in ["/approve", "/deny"]
