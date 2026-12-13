## /models, /think and /budget orchestration: read the user's preferences,
## let the pure policy (`core/commands/preference_commands`) decide, save and
## answer. The store and the catalog loader come in as plain procs, so the
## policy runs without the Markdown store and a failed read is an error, never
## the defaults.

import std/[options, sequtils, strutils, times]
import ../core/pipeops
import ../core/types
import ../core/providers/smart_routing
import ../core/commands/preference_commands
import ../ports/provider
import ../ports/approval
import std/times
import ./channel_prefs_parse
import ./proactive_runtime
import ../ports/fs

export preference_commands

type
  PreferenceCommandDeps* = object
    readPreferences*: proc(userId: UserId): Result[string, string] {.gcsafe.}
      ## The user's PREFERENCES.md as the store holds it.
    savePreferences*: proc(userId: UserId;
                           entries: seq[(string, string)]): Result[void, string] {.gcsafe.}
      ## Sets every `key = value` in one write, or none.
    standing*:       StandingApprovalPort ## permissões permanentes (E21.3); vazio = indisponível
    catalogLoader*: ModelCatalogLoader  ## nil: only the static menu is known
    menu*: ModelMenu
    availability*: ProviderAvailability ## for the smart-routing preview

proc readPrefsDoc(deps: PreferenceCommandDeps; userId: UserId): Result[string, string] =
  deps.readPreferences(userId).mapErr(preferencesUnreadableText)

proc loadCatalog(deps: PreferenceCommandDeps; provider: string): Option[ModelCatalogResult] =
  ## A catalog that fails to load counts as none: the static menu applies.
  if deps.catalogLoader == nil:
    return none(ModelCatalogResult)
  let loaded = deps.catalogLoader(provider)
  if loaded.isOk: some(loaded.get) else: none(ModelCatalogResult)

proc nowUnix(): int64 = getTime().toUnix()

proc modelsHelp(deps: PreferenceCommandDeps; userId: UserId): Result[string, string] =
  let doc = ? deps.readPrefsDoc(userId)
  let prefs = ? tryParseChannelPrefs(doc).mapErr(preferencesUnreadableText)
  let routing = parseSmartRoutingPrefs(doc)
  var view = ModelsHelpView(
    provider: prefs.provider,
    model: prefs.model,
    smartRouting: routing.usesSmartRouting,
    budgetPolicy: routing.budgetPolicy,
    providers: deps.menu.menuProviders,
    models: deps.menu.menuModels(prefs.provider),
  )
  if view.smartRouting:
    view.routePreview = formatSelectionPreview(
      previewSmartRouteSelections(routing, deps.availability))
  let catalog = deps.loadCatalog(prefs.provider)
  if catalog.isSome:
    let sorted = sortModelCatalog(normalizeModelCatalog(prefs.provider, catalog.get.entries))
    view.catalogInfo = catalogSourceText(catalog.get, nowUnix())
    if sorted.len > 0:
      view.models = sorted.mapIt(it.modelName)
  ok(modelsHelpText(view))

proc runModelsCommand*(deps: PreferenceCommandDeps; userId: UserId;
                       value: string): Result[string, string] =
  let request = ? parseModelsRequest(value, deps.menu)
  case request.kind
  of mrkHelp:
    deps.modelsHelp(userId)
  of mrkCatalog:
    ## Listed by the rule the selection follows: the loaded catalog when it
    ## has models for the provider, the static menu otherwise.
    let staticCatalog = ModelCatalogResult(
      source: mcsFallback,
      entries: deps.menu.menuModels(request.provider).mapIt(ModelCatalogEntry(
        providerName: request.provider, modelName: it, label: it, available: true)),
    )
    let loaded = deps.loadCatalog(request.provider)
    let catalog =
      if loaded.isSome and
         normalizeModelCatalog(request.provider, loaded.get.entries).len > 0: loaded.get
      else: staticCatalog
    ok(providerCatalogText(request.provider, catalog, nowUnix()))
  of mrkSelect:
    let catalogModels =
      deps.loadCatalog(request.provider)
        .map(proc(c: ModelCatalogResult): seq[string] =
          normalizeModelCatalog(request.provider, c.entries).mapIt(it.modelName))
        .get(@[])
    ? checkModelSelection(request, catalogModels, deps.menu)
    ? deps.savePreferences(userId, @[("provider", request.provider),
                                     ("model", request.model)])
    ok(modelSavedText(request.provider, request.model))

proc runThinkCommand*(deps: PreferenceCommandDeps; userId: UserId;
                      value: string): Result[string, string] =
  let request = ? parseThinkRequest(value)
  if request.show:
    let doc = ? deps.readPrefsDoc(userId)
    let prefs = ? tryParseChannelPrefs(doc).mapErr(preferencesUnreadableText)
    return ok(thinkHelpText(prefs.thinking))
  ? deps.savePreferences(userId, @[("thinking", request.value)])
  ok(thinkSavedText(request.value))

proc runAvisaCommand*(fs: FsRuntimePort; paddockDir: string; body: string;
                        nowMs: int64): Result[string, string] {.gcsafe, raises: [].} =
  ## E24.1: /avisa <texto> registra; /avisa lista; /avisa remover N remove
  ## o N-ésimo (1-based, como aparece na lista).
  let (action, value) = parseAvisaRequest(body)
  case action
  of avList:
    let items = watchItemsOf(fs, paddockDir)
    if items.len == 0:
      return ok("Nenhum aviso pendente. /avisa <texto> para criar um.")
    var lines = @["Avisos pendentes:"]
    for i, item in items:
      lines.add $(i + 1) & ". " & item.text
    lines.add "Remover: /avisa remover <número>"
    ok(lines.join("\n"))
  of avAdd:
    let item = addWatchItem(fs, paddockDir, value, nowMs)
    if item.isErr:
      return err(item.error)
    ok("Anotado: vou te avisar se " & item.get().text & ".")
  of avRemove:
    let items = watchItemsOf(fs, paddockDir)
    var index = -1
    try:
      index = parseInt(value) - 1
    except ValueError:
      discard
    if index < 0 or index >= items.len:
      return err("Não há aviso " & value & " na lista (/avisa lista os seus).")
    discard removeWatchItem(fs, paddockDir, items[index].id)
    ok("Aviso removido: " & items[index].text)

proc runProactiveCommand*(deps: PreferenceCommandDeps; userId: UserId;
                            value: string): Result[string, string] =
  ## /proativo (E22.3): liga/desliga a proatividade da pessoa, ajusta o teto
  ## de fluidas, o horário de trabalho e os assuntos sensíveis — sempre no
  ## PREFERENCES.md dela, lido de novo a cada volta do relógio (E22.2).
  let request = ? parseProactiveRequest(value)
  case request.action
  of papShow:
    let doc = ? deps.readPrefsDoc(userId)
    let prefs = ? tryParseChannelPrefs(doc).mapErr(preferencesUnreadableText)
    return ok("Proatividade: " & (if prefs.proactive: "ligada" else: "desligada") &
      "\nHorário de trabalho: " & $prefs.proactiveStartHour & "h–" &
      $prefs.proactiveEndHour & "h" &
      "\nTeto de fluidas: " & $prefs.proactiveCap & " por dia" &
      "\nAssuntos sensíveis: " &
      (if prefs.proactiveSensitiveFree: "liberados" else: "de fora") &
      "\n\nUse `/proativo sim`, `/proativo não`, `/proativo mais`, " &
      "`/proativo menos`, `/proativo horario 8-17` ou `/proativo assuntos livres`.")
  of papOn:
    ? deps.savePreferences(userId, @[("proactive", "on")])
  of papOff:
    ? deps.savePreferences(userId, @[("proactive", "off")])
  of papMore, papLess:
    let doc = ? deps.readPrefsDoc(userId)
    let prefs = ? tryParseChannelPrefs(doc).mapErr(preferencesUnreadableText)
    let delta = if request.action == papMore: 1 else: -1
    let newCap = max(1, min(4, prefs.proactiveCap + delta))
    ? deps.savePreferences(userId, @[("proactive_cap", $newCap)])
    return ok(proactiveSavedText(request, newCap))
  of papHours:
    ? deps.savePreferences(userId, @[("proactive_hours",
      $request.startHour & "-" & $request.endHour)])
  of papSensitive:
    ? deps.savePreferences(userId, @[("proactive_sensitive",
      if request.sensitiveOn: "on" else: "off")])
  ok(proactiveSavedText(request, 0))

proc runPermissionsCommand*(deps: PreferenceCommandDeps; userId: UserId;
                              value: string): Result[string, string] =
  ## /permissoes (E21.3, A9): lista as permissões permanentes da pessoa com
  ## seus vencimentos; `revogar <chave>` derruba uma. Nunca concede nada.
  if not deps.standing.hasStanding:
    return err("permissões permanentes não estão disponíveis")
  let words = value.strip.splitWhitespace
  if words.len > 0 and words[0].toLowerAscii in ["revogar", "revoke"]:
    if words.len < 2:
      return err("Diga qual: `/permissoes revogar <chave>`.")
    let key = words[1]
    let revoked = deps.standing.revoke($userId, key)
    if revoked.isErr:
      return err("Não encontrei a permissão `" & key & "`.")
    return ok("Permissão `" & key & "` revogada.")
  let entries =
    if deps.standing.listTimed != nil:
      deps.standing.listTimed($userId)
    else:
      deps.standing.list($userId).mapIt((it, 0'i64))
  if entries.len == 0:
    return ok("Você não tem permissões permanentes.\n\nPara conceder, responda `sim sempre` ou `sim 1 hora` a um pedido de aprovação.")
  var listing = "Suas permissões permanentes:\n"
  for (key, expiresAtMs) in entries:
    listing.add "\n- `" & key & "`"
    if expiresAtMs > 0:
      listing.add " — até " & times.fromUnix(expiresAtMs div 1000)
        .utc.format("dd/MM/yyyy HH:mm")
    else:
      listing.add " — sem prazo"
  listing.add "\n\nPara revogar: `/permissoes revogar <chave>`."
  ok(listing)

proc runMediaPrefCommand*(deps: PreferenceCommandDeps; userId: UserId;
                            kind: MediaPrefKind; value: string): Result[string, string] =
  ## /voz, /transcricao, /curto, /longo (E19.1): grava a preferência da
  ## pessoa e confirma — nada mais (a leitura por turno é dos E19.2/E19.3).
  let request = parseMediaPrefRequest(kind, value)
  case request.kind
  of mpkVoice:
    ? deps.savePreferences(userId, @[("voice", if request.on: "on" else: "off")])
  of mpkTranscript:
    ? deps.savePreferences(userId, @[("transcript", if request.on: "on" else: "off")])
  of mpkShort, mpkLong:
    ? deps.savePreferences(userId, @[("length", request.length)])
  ok(mediaPrefSavedText(request))

proc runBudgetCommand*(deps: PreferenceCommandDeps; userId: UserId;
                       value: string): Result[string, string] =
  let request = ? parseBudgetRequest(value)
  if request.show:
    let doc = ? deps.readPrefsDoc(userId)
    discard ? tryParseChannelPrefs(doc).mapErr(preferencesUnreadableText)
    return ok(budgetHelpText(parseSmartRoutingPrefs(doc).budgetPolicy))
  ? deps.savePreferences(userId, @[("budget", request.value)])
  ok(budgetSavedText(request.value))
