## The /models, /think and /budget policy as pure decisions: what an argument
## means, whether a model selection is allowed, what to answer, and how a
## model catalog is shown. The orchestration (read the preferences, load a
## catalog, save, reply) lives in `app/preference_commands`; the store and the
## catalog loader stay in adapters. Nothing here reads files, the environment
## or the clock: the caller passes the model menu, the loaded catalog and the
## current time.

import std/[algorithm, sequtils, strutils]
import ../pipeops
import ../../ports/provider
import ./command_args

type
  ModelMenu* = seq[tuple[provider: string, models: seq[string]]]
    ## Every provider the menu offers, with its static model list (empty for
    ## a provider whose models are only known from a live catalog).

  ModelsRequestKind* = enum
    mrkHelp     ## `/models`: the current selection and the options
    mrkCatalog  ## `/models <provider>`: that provider's catalog
    mrkSelect   ## `/models <provider> <model>`: switch to it

  ModelsRequest* = object
    kind*:     ModelsRequestKind
    provider*: string
    model*:    string

  SettingRequest* = object
    ## `/think` or `/budget`: with no argument `show` is true; otherwise
    ## `value` is the normalized new value.
    show*:  bool
    value*: string

  ModelsHelpView* = object
    ## What the /models help shows, gathered by the caller.
    provider*:     string
    model*:        string
    smartRouting*: bool    ## the provider is chosen per turn (auto)
    budgetPolicy*: string
    routePreview*: string  ## the base route of smart routing, if any
    providers*:    seq[string]
    models*:       seq[string]  ## the current provider's models
    catalogInfo*:  string       ## the catalog source line, if a catalog was loaded

# ── menu ──────────────────────────────────────────────────────────────────────

func menuProviders*(menu: ModelMenu): seq[string] =
  menu.mapIt(it.provider)

func menuModels*(menu: ModelMenu; provider: string): seq[string] =
  for (candidate, models) in menu:
    if candidate == provider:
      return models

# ── arguments ─────────────────────────────────────────────────────────────────

func parseModelsRequest*(value: string; menu: ModelMenu): Result[ModelsRequest, string] =
  let parts = value.splitWhitespace()
  if parts.len == 0:
    return ok(ModelsRequest(kind: mrkHelp))
  if parts.len > 2:
    return err("Use `/models <provider> <model>`.")
  let provider = parts[0]
  if provider notin menu.menuProviders:
    return err("Provider inválido: `" & provider & "`.")
  if parts.len == 1:
    ok(ModelsRequest(kind: mrkCatalog, provider: provider))
  else:
    ok(ModelsRequest(kind: mrkSelect, provider: provider, model: parts[1]))

func checkModelSelection*(request: ModelsRequest;
                          catalogModels: seq[string];
                          menu: ModelMenu): Result[void, string] =
  ## The selection is checked against the catalog `/models <provider>` shows;
  ## the static list applies only when no catalog was loaded, and a provider
  ## with neither accepts any model.
  if catalogModels.len > 0:
    if request.model notin catalogModels:
      return err("Modelo indisponível agora para `" & request.provider & "`: `" &
                 request.model & "`.")
    return ok()
  let staticModels = menu.menuModels(request.provider)
  if staticModels.len > 0 and request.model notin staticModels:
    return err("Modelo inválido para `" & request.provider & "`: `" &
               request.model & "`.")
  ok()

func parseThinkRequest*(value: string): Result[SettingRequest, string] =
  if value.strip.len == 0:
    return ok(SettingRequest(show: true))
  ok(SettingRequest(value: ? parseThinkArgs(value)))

func parseBudgetRequest*(value: string): Result[SettingRequest, string] =
  if value.strip.len == 0:
    return ok(SettingRequest(show: true))
  ok(SettingRequest(value: ? parseBudgetArgs(value)))

# ── answers ───────────────────────────────────────────────────────────────────

func modelsHelpText*(view: ModelsHelpView): string =
  result =
    if view.smartRouting: "Provider atual: auto [" & view.budgetPolicy & "]"
    else: "Provider atual: " & view.provider
  if view.model.len > 0 and not view.smartRouting:
    result.add(" / " & view.model)
  if view.smartRouting and view.routePreview.len > 0:
    result.add("\nRota base: " & view.routePreview)
  result.add("\n\nProviders: " & view.providers.join(", "))
  if view.models.len > 0:
    result.add("\nModelos para `" & view.provider & "`: " & view.models.join(", "))
  if view.catalogInfo.len > 0:
    result.add("\n" & view.catalogInfo)
  result.add("\n\nUse `/models <provider> <model>` para trocar.")

func thinkHelpText*(current: string): string =
  "Thinking atual: " & current &
  "\nNíveis: " & ThinkLevels.join(", ") &
  "\n\nUse `/think <level>` para trocar."

func budgetHelpText*(current: string): string =
  "Budget atual: " & current &
  "\nPolicies: " & BudgetPolicies.join(", ") &
  "\n\nUse `/budget <policy>` para trocar."

func modelSavedText*(provider, model: string): string =
  "Modelo definido: " & provider & " / " & model

func thinkSavedText*(level: string): string = "Thinking definido: " & level

func budgetSavedText*(policy: string): string = "Budget definido: " & policy

# ── /proativo (E22.3, P2/P3/P4/P6) ────────────────────────────────────────────

type
  ProactiveAction* = enum
    papShow
    papOn
    papOff
    papMore
    papLess
    papHours
    papSensitive

  ProactiveRequest* = object
    action*:      ProactiveAction
    startHour*:   int     ## papHours
    endHour*:     int     ## papHours
    sensitiveOn*: bool    ## papSensitive: assuntos livres

type AvisaAction* = enum
  avList, avAdd, avRemove

func parseAvisaRequest*(body: string): (AvisaAction, string) =
  ## /avisa, /avisa remover N, /avisa <texto> — puro, sem I/O.
  let value = body.strip
  if value.len == 0:
    return (avList, "")
  let lower = value.toLowerAscii
  if lower.startsWith("remover "):
    return (avRemove, value[8 .. ^1].strip)
  if lower == "remover" or lower == "limpar":
    return (avRemove, "")
  (avAdd, value)

func parseProactiveRequest*(value: string): Result[ProactiveRequest, string] =
  ## O texto depois de `/proativo`: vazio mostra; `sim`/`não` ligam e
  ## desligam; `mais`/`menos` ajustam o teto; `horario H-H` a janela;
  ## `assuntos livres` libera os temas sensíveis. O resto é erro nomeado.
  let words = value.strip.splitWhitespace
  if words.len == 0:
    return ok(ProactiveRequest(action: papShow))
  let first = words[0].toLowerAscii
  let off = words.len > 1 and words[1].toLowerAscii in ["não", "nao", "off"]
  case first
  of "sim", "yes", "on", "ligar":
    ok(ProactiveRequest(action: papOn))
  of "não", "nao", "off", "desligar":
    ok(ProactiveRequest(action: papOff))
  of "mais":
    ok(ProactiveRequest(action: papMore))
  of "menos":
    ok(ProactiveRequest(action: papLess))
  of "horario", "horário":
    if words.len < 2:
      return err("Diga o horário: `/proativo horario 8-17`.")
    let parts = words[1].split('-')
    if parts.len != 2:
      return err("Horário inválido: `" & words[1] & "`. Use o formato 8-17.")
    var startHour, endHour: int
    try:
      startHour = parseInt(parts[0].strip)
      endHour = parseInt(parts[1].strip)
    except ValueError:
      return err("Horário inválido: `" & words[1] & "`. Use o formato 8-17.")
    if startHour notin 0 .. 23 or endHour notin 1 .. 24 or endHour <= startHour:
      return err("Horário inválido: `" & words[1] & "`. A abertura é antes do fecho, dentro de 0-24h.")
    ok(ProactiveRequest(action: papHours, startHour: startHour, endHour: endHour))
  of "assuntos":
    if words.len < 2:
      return ok(ProactiveRequest(action: papShow))
    ok(ProactiveRequest(action: papSensitive,
                        sensitiveOn: not off and words[1].toLowerAscii == "livres"))
  else:
    err("Não entendi: use `/proativo sim`, `/proativo não`, `/proativo mais`, " &
        "`/proativo menos`, `/proativo horario 8-17` ou `/proativo assuntos livres`.")

func proactiveSavedText*(request: ProactiveRequest; capNow: int): string =
  ## A confirmação de cada ajuste (o teto já ajustado, para mais/menos).
  case request.action
  of papOn:
    "Proatividade ligada. Só vou puxar assunto no seu horário de trabalho — e você pode desligar quando quiser."
  of papOff:
    "Proatividade desligada. Não vou mais puxar assunto sozinho."
  of papMore, papLess:
    "Teto de mensagens fluidas: " & $capNow & " por dia."
  of papHours:
    "Horário de trabalho: " & $request.startHour & "h–" & $request.endHour & "h."
  of papSensitive:
    if request.sensitiveOn:
      "Assuntos sensíveis liberados: posso voltar a eles por conta própria."
    else:
      "Assuntos sensíveis voltaram a ficar de fora das mensagens espontâneas."
  of papShow:
    ""

# ── media preferences (E19.1) ─────────────────────────────────────────────────

type
  MediaPrefKind* = enum
    mpkVoice       ## /voz
    mpkTranscript  ## /transcricao
    mpkShort       ## /curto
    mpkLong        ## /longo

  MediaPrefRequest* = object
    kind*:   MediaPrefKind
    on*:     bool    ## voz/transcrição ligadas (sem "não")
    length*: string  ## mpkShort/mpkLong: "short"/"long"; desligar volta a "normal"

func parseMediaPrefRequest*(kind: MediaPrefKind; value: string): MediaPrefRequest =
  ## `/voz`, `/voz não`, `/curto`, `/longo não` — o texto depois do comando.
  let words = value.strip.splitWhitespace
  let off = words.len > 0 and words[0].toLowerAscii in ["não", "nao", "off"]
  result = MediaPrefRequest(kind: kind, on: not off)
  case kind
  of mpkShort: result.length = if off: "normal" else: "short"
  of mpkLong: result.length = if off: "normal" else: "long"
  else: discard

func mediaPrefSavedText*(request: MediaPrefRequest): string =
  case request.kind
  of mpkVoice:
    if request.on: "Respostas em voz: ligadas. A partir de agora respondo com nota de voz onde o canal permite."
    else: "Respostas em voz: desligadas."
  of mpkTranscript:
    if request.on: "Transcrição: ligada. Vou devolver a transcrição dos seus áudios."
    else: "Transcrição: desligada."
  of mpkShort, mpkLong:
    "Tamanho das respostas: " &
      (case request.length
       of "short": "curto"
       of "long": "longo"
       else: "normal") & "." 

func preferencesUnreadableText*(error: string): string =
  ## What a command answers when the user's preferences cannot be read: it
  ## says so, instead of showing defaults as if they were the user's.
  "Não foi possível ler suas preferências: " & error

# ── catalog presentation ──────────────────────────────────────────────────────

func providerFamily(provider: string): string =
  case provider
  of "zai", "zai-coding", "zai-anthropic": "zai"
  else: provider

func normalizeModelCatalog*(provider: string;
                            entries: seq[ModelCatalogEntry]): seq[ModelCatalogEntry] =
  ## The entries of the provider's family, each model once.
  let wanted = providerFamily(provider)
  var seen: seq[string] = @[]
  for entry in entries:
    if providerFamily(entry.providerName) == wanted and entry.modelName notin seen:
      result.add(entry)
      seen.add(entry.modelName)

func sortModelCatalog*(entries: seq[ModelCatalogEntry]): seq[ModelCatalogEntry] =
  ## Free models first, then by label.
  result = entries
  result.sort(proc(a, b: ModelCatalogEntry): int =
    if a.isFree != b.isFree:
      return if a.isFree: -1 else: 1
    cmp(a.label.toLowerAscii(), b.label.toLowerAscii())
  )

func catalogSourceText*(catalog: ModelCatalogResult; nowUnix: int64): string =
  let sourceText = catalogSourceLabel(catalog.source)
  if catalog.source == mcsFallback or catalog.fetchedAtUnix <= 0:
    "Fonte: " & sourceText
  else:
    "Fonte: " & sourceText & " (" & relativeAgeText(nowUnix - catalog.fetchedAtUnix) & ")"

func formatModelCatalogLine(entry: ModelCatalogEntry): string =
  "- `" & entry.modelName & "`" & (if entry.isFree: " [free]" else: "")

func providerCatalogText*(provider: string;
                          catalog: ModelCatalogResult;
                          nowUnix: int64): string =
  let sorted = sortModelCatalog(normalizeModelCatalog(provider, catalog.entries))
  result = "Provider: " & provider
  if sorted.len > 0:
    result.add("\nModelos:\n" & sorted.map(formatModelCatalogLine).join("\n"))
  else:
    result.add("\nNenhum modelo listado no catálogo atual.")
  result.add("\n" & catalogSourceText(catalog, nowUnix))
  result.add("\n\nUse `/models " & provider & " <model>` para trocar.")
