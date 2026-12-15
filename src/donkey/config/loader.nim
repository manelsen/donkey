## Config loader — reads donkey.toml, applies env overrides, returns defaults
## gracefully when the file is missing or unparseable.
##
## Priority (highest to lowest):
##   1. DONKEY_HOME env var (for home dir only)
##   2. Values in donkey.toml
##   3. Built-in defaults (see config/types.nim)

import ../domain/a2a/a2a_client_pure
import std/[json, options, os, strutils]
import ./environment
import ./toml
import ./types
import ../core/types
import ../core/app_meta
import ../core/pipeops
import ../core/security/dm_policy
import ../domain/tools/github_pure

export types, environment

const EnvHome* = "DONKEY_HOME"
const EnvWebAllowlist* = "DONKEY_WEB_ALLOWLIST"
const EnvDmPolicy* = "DONKEY_DM_POLICY"
const EnvTelegramAllowedGroups* = "DONKEY_TELEGRAM_ALLOWED_GROUPS"

type
  MainConfigPatch* = object
    home*:     Option[string]
    logLevel*: Option[LogLevel]
    logFile*:  Option[string]
    paddocks*: Option[string]
    defaultProvider*: Option[string]
    defaultModel*: Option[string]
    wiring*:   Option[bool]

  SecurityConfigPatch* = object
    webAllowlist*: Option[seq[string]]
    toolWebPolicy*: Option[seq[ToolWebPolicy]]
    skillNetPolicy*: Option[seq[SkillNetPolicy]]
    dmPolicy*: Option[DmPolicy]
    invalidDmPolicy*: Option[string]

  SandboxConfigPatch* = object
    invalidSandboxMode*: Option[string]
    sandboxMode*:       Option[SandboxMode]
    sandboxRuntimeCmd*: Option[string]
    sandboxImage*:      Option[string]
    sandboxAllowHostFallback*: Option[bool]
    sandboxAllowNetwork*: Option[bool]
    sandboxReadOnlyRootfs*: Option[bool]

proc resolveHomeFromEnv*(homeEnv: string): string =
  if homeEnv.len > 0:
    return homeEnv
  expandTilde("~/" & HomeDirName)

proc userHome*(env: Environment): string =
  ## The user's home directory from the snapshot's `HOME`; the platform's
  ## answer only when the snapshot has none (Windows has no `HOME`).
  let home = env.get("HOME")
  if home.len > 0: home else: getHomeDir()

proc expandHome*(path: string; env: Environment): string =
  ## `expandTilde` resolved against the snapshot instead of the process:
  ## `~` and `~/x` start at `userHome(env)`; anything else is left alone.
  if path == "~": userHome(env)
  elif path.startsWith("~/"): userHome(env) / path[2 .. ^1]
  else: path

proc resolveHome*(env: Environment): string =
  ## `DONKEY_HOME` when set, otherwise `~/.donkey` under the snapshot's home.
  let explicit = env.get(EnvHome)
  if explicit.len > 0: explicit
  else: expandHome("~/" & HomeDirName, env)

proc parseSandboxMode*(rawMode: string): Option[SandboxMode] =
  case rawMode.strip().toLowerAscii()
  of "docker", "oci": some(smOci)
  of "wasm":   some(smWasm)
  else:        none(SandboxMode)

proc parseHostList*(raw: string): seq[string] =
  for item in raw.split(','):
    let host = item.strip().toLowerAscii()
    if host.len > 0:
      result.add(host)

proc parseHostList*(items: seq[string]): seq[string] =
  for item in items:
    result.add(parseHostList(item))

proc parseWebAccessRule*(raw: string): WebAccessRule =
  let trimmed = raw.strip()
  let withoutScheme =
    if "://" in trimmed: trimmed[trimmed.find("://") + 3 .. ^1] else: trimmed
  let withoutQuery =
    block:
      var v = withoutScheme
      for i, c in v:
        if c in {'?', '#'}:
          v = v[0 ..< i]
          break
      v
  let slash = withoutQuery.find('/')
  if slash < 0:
    return WebAccessRule(host: withoutQuery.toLowerAscii(), pathPrefix: "")
  let rawPrefix = withoutQuery[slash .. ^1]
  WebAccessRule(
    host: withoutQuery[0 ..< slash].toLowerAscii(),
    pathPrefix: if rawPrefix == "/" or rawPrefix.len == 0: "" else: rawPrefix,
  )

proc parseWebAccessRules*(node: TomlValueRef): seq[WebAccessRule] =
  case node.kind
  of TomlValueKind.String:
    result.add(parseWebAccessRule(node.getStr()))
  of TomlValueKind.Array:
    for item in node.getElems():
      result.add(parseWebAccessRule(item.getStr()))
  else:
    discard

func parseDmPolicy*(raw: string): Option[DmPolicy] =
  case raw.strip().toLowerAscii()
  of "open": some(DmPolicyOpen)
  of "pairing": some(DmPolicyPairing)
  of "allowlist", "allow_list": some(DmPolicyAllowlist)
  else: none(DmPolicy)

proc parseSecurityConfigPatch*(doc: TomlValueRef): SecurityConfigPatch =
  if not doc.hasKey("security"):
    return
  let securitySection = doc["security"]
  if securitySection.hasKey("web_allowlist"):
    let node = securitySection["web_allowlist"]
    case node.kind
    of TomlValueKind.String:
      result.webAllowlist = some(parseHostList(node.getStr()))
    of TomlValueKind.Array:
      var hosts: seq[string] = @[]
      for item in node.getElems():
        hosts.add(parseHostList(item.getStr()))
      result.webAllowlist = some(hosts)
    else:
      discard

  if securitySection.hasKey("tools"):
    let toolsSection = securitySection["tools"]
    if toolsSection.kind == TomlValueKind.Table:
      var toolPolicy: seq[ToolWebPolicy] = @[]
      for toolName, toolNode in toolsSection.tableVal.pairs:
        if toolNode.kind == TomlValueKind.Table and toolNode.hasKey("allow"):
          toolPolicy.add(ToolWebPolicy(
            toolName: toolName,
            allow: parseWebAccessRules(toolNode["allow"]),
          ))
      result.toolWebPolicy = some(toolPolicy)

  if securitySection.hasKey("skills"):
    let skillsSection = securitySection["skills"]
    if skillsSection.kind == TomlValueKind.Table:
      var skillPolicy: seq[SkillNetPolicy] = @[]
      for skillName, skillNode in skillsSection.tableVal.pairs:
        if skillNode.kind == TomlValueKind.Table and skillNode.hasKey("allow_net"):
          let allowNet = skillNode["allow_net"]
          var hosts: seq[string] = @[]
          case allowNet.kind
          of TomlValueKind.String:
            hosts = parseHostList(allowNet.getStr())
          of TomlValueKind.Array:
            for item in allowNet.getElems():
              hosts.add(parseHostList(item.getStr()))
          else:
            discard
          skillPolicy.add(SkillNetPolicy(
            skillName: skillName,
            allowNetHosts: hosts,
          ))
      result.skillNetPolicy = some(skillPolicy)

  if securitySection.hasKey("dm_policy"):
    let raw = securitySection["dm_policy"].getStr()
    let parsed = parseDmPolicy(raw)
    if parsed.isSome:
      result.dmPolicy = parsed
    else:
      result.invalidDmPolicy = some(
        if raw.strip().len > 0: raw else: "<vazio ou não-string>")

proc applySecurityConfigPatch*(patch: SecurityConfigPatch; cfg: DonkeyConfig): DonkeyConfig =
  result = cfg
  if patch.webAllowlist.isSome:
    result.webAllowlist = patch.webAllowlist.get()
  if patch.toolWebPolicy.isSome:
    result.toolWebPolicy = patch.toolWebPolicy.get()
  if patch.skillNetPolicy.isSome:
    result.skillNetPolicy = patch.skillNetPolicy.get()
  if patch.dmPolicy.isSome:
    result.dmPolicy = patch.dmPolicy.get()
  if patch.invalidDmPolicy.isSome:
    result.invalidDmPolicy = patch.invalidDmPolicy.get()

proc applyEnvOverrides*(cfg: DonkeyConfig; env: Environment): DonkeyConfig =
  result = cfg
  result.env = env
  let rawAllowlist = env.stripped(EnvWebAllowlist)
  if rawAllowlist.len > 0:
    result.webAllowlist = parseHostList(rawAllowlist)
  let rawDmPolicy = env.stripped(EnvDmPolicy)
  if rawDmPolicy.len > 0:
    let parsed = parseDmPolicy(rawDmPolicy)
    if parsed.isSome:
      result.dmPolicy = parsed.get()
      result.invalidDmPolicy = ""
    else:
      result.invalidDmPolicy = rawDmPolicy

proc parseMainConfigPatch*(doc: TomlValueRef; env: Environment): MainConfigPatch =
  ## Paths may start with `~`, resolved against the snapshot's home.
  if not doc.hasKey(ConfigSectionName):
    return
  let mainSection = doc[ConfigSectionName]

  if mainSection.hasKey("home"):
    let homeVal = mainSection["home"].getStr().strip()
    if homeVal.len > 0:
      result.home = some(expandHome(homeVal, env))

  if mainSection.hasKey("log_level"):
    result.logLevel = some(parseLogLevel(mainSection["log_level"].getStr()))

  if mainSection.hasKey("log_file"):
    let logFile = mainSection["log_file"].getStr().strip()
    if logFile.len > 0:
      result.logFile = some(expandHome(logFile, env))

  if mainSection.hasKey("paddocks"):
    let paddocks = mainSection["paddocks"].getStr().strip()
    if paddocks.len > 0:
      result.paddocks = some(expandHome(paddocks, env))

  if mainSection.hasKey("default_provider"):
    let defaultProvider = mainSection["default_provider"].getStr().strip()
    if defaultProvider.len > 0:
      result.defaultProvider = some(defaultProvider)

  if mainSection.hasKey("default_model"):
    let defaultModel = mainSection["default_model"].getStr().strip()
    if defaultModel.len > 0:
      result.defaultModel = some(defaultModel)

  if mainSection.hasKey("wiring"):
    result.wiring = some(mainSection["wiring"].getBool())

proc parseSandboxConfigPatch*(doc: TomlValueRef): SandboxConfigPatch =
  if not doc.hasKey("sandbox"):
    return
  let sandboxSection = doc["sandbox"]

  if sandboxSection.hasKey("mode"):
    let rawMode = sandboxSection["mode"].getStr().strip()
    let modeOpt = parseSandboxMode(rawMode)
    result.invalidSandboxMode = some("")
    if modeOpt.isSome:
      result.sandboxMode = modeOpt
    else:
      result.invalidSandboxMode = some(rawMode)

  if sandboxSection.hasKey("runtime"):
    let sandboxRuntime = sandboxSection["runtime"].getStr().strip()
    if sandboxRuntime.len > 0:
      result.sandboxRuntimeCmd = some(sandboxRuntime)

  if sandboxSection.hasKey("image"):
    let sandboxImage = sandboxSection["image"].getStr().strip()
    if sandboxImage.len > 0:
      result.sandboxImage = some(sandboxImage)

  if sandboxSection.hasKey("allow_host_fallback"):
    result.sandboxAllowHostFallback = some(sandboxSection["allow_host_fallback"].getBool())
  if sandboxSection.hasKey("allow_network"):
    result.sandboxAllowNetwork = some(sandboxSection["allow_network"].getBool())
  if sandboxSection.hasKey("read_only_rootfs"):
    result.sandboxReadOnlyRootfs = some(sandboxSection["read_only_rootfs"].getBool())

proc applyMainConfigPatch*(patch: MainConfigPatch; cfg: DonkeyConfig): DonkeyConfig =
  result = cfg
  if patch.home.isSome:
    result.home = patch.home.get()
  if patch.logLevel.isSome:
    result.logLevel = patch.logLevel.get()
  if patch.logFile.isSome:
    result.logFile = patch.logFile.get()
  if patch.paddocks.isSome:
    result.paddocks = patch.paddocks.get()
  if patch.defaultProvider.isSome:
    result.defaultProvider = patch.defaultProvider.get()
  if patch.defaultModel.isSome:
    result.defaultModel = patch.defaultModel.get()
  if patch.wiring.isSome:
    result.wiring = patch.wiring.get()

proc applySandboxConfigPatch*(patch: SandboxConfigPatch; cfg: DonkeyConfig): DonkeyConfig =
  result = cfg
  if patch.invalidSandboxMode.isSome:
    result.invalidSandboxMode = patch.invalidSandboxMode.get()
  if patch.sandboxMode.isSome:
    result.sandboxMode = patch.sandboxMode.get()
  if patch.sandboxRuntimeCmd.isSome:
    result.sandboxRuntimeCmd = patch.sandboxRuntimeCmd.get()
  if patch.sandboxImage.isSome:
    result.sandboxImage = patch.sandboxImage.get()
  if patch.sandboxAllowHostFallback.isSome:
    result.sandboxAllowHostFallback = patch.sandboxAllowHostFallback.get()
  if patch.sandboxAllowNetwork.isSome:
    result.sandboxAllowNetwork = patch.sandboxAllowNetwork.get()
  if patch.sandboxReadOnlyRootfs.isSome:
    result.sandboxReadOnlyRootfs = patch.sandboxReadOnlyRootfs.get()

proc tomlToJson(v: TomlValueRef): JsonNode =
  ## A TOML value as JSON, for the pure parsers that read JSON.
  if v.isNil: return newJNull()
  case v.kind
  of TomlValueKind.None: newJNull()
  of TomlValueKind.String: %v.stringVal
  of TomlValueKind.Int: %v.intVal
  of TomlValueKind.Float: %v.floatVal
  of TomlValueKind.Bool: %v.boolVal
  of TomlValueKind.Array:
    var a = newJArray()
    for item in v.arrayVal: a.add tomlToJson(item)
    a
  of TomlValueKind.Table:
    var o = newJObject()
    for key, item in v.tableVal: o[key] = tomlToJson(item)
    o

proc parseBotSpecs*(doc: TomlValueRef): seq[BotSpec] =
  ## `[[bots]]` entries as written; `validateBots` decides which run.
  if not doc.hasKey("bots"):
    return
  for entry in doc["bots"].getElems():
    result.add BotSpec(
      name: entry.getOrDefault("name").getStr().strip(),
      channel: entry.getOrDefault("channel").getStr().strip(),
      agent: entry.getOrDefault("agent").getStr().strip(),
      tokenEnv: entry.getOrDefault("token_env").getStr().strip(),
      phoneNumberId: entry.getOrDefault("phone_number_id").getStr().strip(),
      mode: entry.getOrDefault("mode").getStr().strip(),
      deviceId: entry.getOrDefault("device_id").getStr().strip(),
      appId: entry.getOrDefault("app_id").getStr().strip(),
      secretEnv: entry.getOrDefault("secret_env").getStr().strip(),
      certEnv: entry.getOrDefault("cert_env").getStr().strip())

proc loadTomlConfig*(path: string): Option[TomlValueRef] =
  if not fileExists(path):
    return none(TomlValueRef)
  try:
    some(parseTomlFile(path))
  except CatchableError:
    none(TomlValueRef)

proc loadConfig*(path: string; env: Environment): DonkeyConfig =
  ## donkey.toml over the defaults, then the environment over both. The
  ## snapshot is kept in `env` for the settings read from it later.
  let baseConfig = defaultConfig(resolveHome(env))
  let docOpt = loadTomlConfig(path)
  if docOpt.isNone:
    var fallback = baseConfig.applyEnvOverrides(env)
    if fileExists(path) and fallback.invalidDmPolicy.len == 0:
      # A file that exists but cannot be parsed must not silently fall back to
      # DmPolicyOpen; startup will reject it.
      fallback.invalidDmPolicy = "<malformed TOML>"
    return fallback

  let doc = docOpt.get()
  let mainPatch = parseMainConfigPatch(doc, env)
  let securityPatch = parseSecurityConfigPatch(doc)
  let sandboxPatch = parseSandboxConfigPatch(doc)
  result =
    baseConfig |>->
    applyMainConfigPatch(mainPatch) |>->
    applySecurityConfigPatch(securityPatch) |>->
    applySandboxConfigPatch(sandboxPatch)
  (result.bots, result.botProblems) = validateBots(parseBotSpecs(doc))
  if doc.hasKey("github"):
    let policy = parseGithubPolicy(tomlToJson(doc["github"]))
    if policy.isErr: result.githubPolicyError = policy.error
    else: result.githubPolicy = policy.get
  if doc.hasKey("media"):
    let reader = doc["media"].getOrDefault("reader").getStr("").strip
    if reader.len > 0:
      let slash = reader.find('/')
      if slash <= 0 or slash == reader.len - 1:
        result.mediaReaderError = "[media] reader must be \"<provider>/<model>\""
      else:
        result.mediaReader = reader
  if doc.hasKey("proactive"):
    let section = doc["proactive"]
    if section.kind == TomlValueKind.Table:
      if section.hasKey("enabled"):
        result.proactiveEnabled = section["enabled"].getBool(false)
      if section.hasKey("utc_offset_minutes"):
        let offset = section["utc_offset_minutes"].getInt(0)
        if offset in -720 .. 840:
          result.proactiveUtcOffsetMin = offset
  if doc.hasKey("a2a"):
    let agents = parseA2aAgents(tomlToJson(doc["a2a"]))
    if agents.isErr: result.a2aAgentsError = agents.error
    else: result.a2aAgents = agents.get
  result = result.applyEnvOverrides(env)
