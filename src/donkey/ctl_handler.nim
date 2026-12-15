## ctl_handler.nim — Dispatch all `donkey ctl` subcommands.
##
## Owns the cascading if/elif tree that was previously embedded in main().
## Each subcommand group (user, session, tool, skill, provider, memory, status)
## has its own handler proc; `dispatchCtl` routes to the right one.

import std/[algorithm, options, os, sets, strutils, tables, terminal, times]
import core/types
import core/pipeops
import core/app_meta
import config/types
import config/tools_registry
import adapters/tool/mcp_oauth
import config/environment
import domain/memory/conversation_search_pure
import domain/turn_trace_pure
import domain/dead_letters_pure
import domain/insights_pure
import app/turn_traces
import app/curator
import app/learned_skills
import app/editor_registry
import config/skills_registry
import config/clawhub_registry
import config/dotenv
import config/loader
import adapters/memory/md_file
import adapters/state/pairing_store
import admin_ops
import adapters/state/approval_store
import adapters/state/standing_approvals
import ports/approval
import adapters/secrets/vault
import app/session_manager
import app/tools/memory_ingest_io
import adapters/memory/multigraph_runtime
import ports/ipc
import ports/provider
import adapters/ipc/client as ipcClient
import adapters/filesystem/fs_adapter
import adapters/memory/memory_ledger
import app/sessions_prune
import app/memory_access_report
import domain/message
import domain/automation/schedule_pure
import domain/automation/schedule_view
import adapters/state/schedule_store
import ctl/user
import ctl/pairing
import ctl/approval
import ctl/secrets
import ctl/sessions
import ctl/skills
import ctl/providers
import ctl/schedule
import ctl/whatsapp
export user, pairing, approval, secrets, sessions, skills, providers, schedule, whatsapp

# ── ctl user commands ──────────────────────────────────────────────────────────

















const McpOAuthRedirect* = "http://127.0.0.1:8976/callback"
  ## Nothing listens there: the browser fails to load it, and the operator
  ## copies the URL (with the code) from the address bar back into the CLI.

type McpLoginArgs* = object
  clientId*:  string   ## pre-registered client; "" = dynamic registration
  secretEnv*: string   ## the variable holding its secret; "" = public client

func parseMcpLoginArgs*(args: seq[string]): Result[McpLoginArgs, string] =
  ## `[--client-id ID [--client-secret-env NAME]]`
  var parsed = McpLoginArgs()
  var i = 0
  while i < args.len:
    case args[i]
    of "--client-id", "--client-secret-env":
      if i + 1 >= args.len or args[i + 1].len == 0:
        return err(args[i] & " needs a value")
      if args[i] == "--client-id": parsed.clientId = args[i + 1]
      else: parsed.secretEnv = args[i + 1]
      i += 2
    else:
      return err("unknown option: " & args[i])
  if parsed.secretEnv.len > 0 and parsed.clientId.len == 0:
    return err("--client-secret-env needs --client-id")
  ok(parsed)

func preregisteredFrom*(args: McpLoginArgs; env: Environment): Result[PreregisteredClient, string] =
  ## The client to log in with; its secret read by name from the
  ## environment snapshot (donkey.env or the vault), never from the command
  ## line.
  var secret = ""
  if args.secretEnv.len > 0:
    secret = env.get(args.secretEnv)
    if secret.len == 0:
      return err(args.secretEnv & " is not set; put the client secret there " &
                 "(`donkey ctl secret set " & args.secretEnv & "`)")
  ok(PreregisteredClient(clientId: args.clientId, secret: secret,
                         secretEnv: args.secretEnv))

proc ctlMcpLogin*(home, url: string; env = Environment();
                  args: seq[string] = @[]): int =
  ## `ctl mcp login <url> [--client-id ID [--client-secret-env NAME]]`:
  ## OAuth for a remote MCP server, browser-less.
  let options = parseMcpLoginArgs(args)
  if options.isErr:
    echo options.error
    echo "usage: donkey ctl mcp login <url> [--client-id ID [--client-secret-env NAME]]"
    return 1
  let client = preregisteredFrom(options.get, env)
  if client.isErr:
    echo client.error
    return 1
  let http = productionOAuthPort()
  let pending = beginMcpLogin(url, McpOAuthRedirect, http, client.get)
  if pending.isErr:
    echo pending.error
    return 1
  echo "Open this URL in a browser and authorize " & AppName & ":"
  echo ""
  echo "  " & pending.get.authorizationUrl
  echo ""
  echo "The browser then goes to " & McpOAuthRedirect & " and shows an error page;"
  echo "that is expected. Copy the full URL from the address bar and paste it here:"
  stdout.write("> ")
  stdout.flushFile()
  let pasted = try: stdin.readLine() except IOError: ""
  let rec = completeMcpLogin(pending.get, pasted, http, getTime().toUnix)
  if rec.isErr:
    echo rec.error
    return 1
  let saved = saveMcpOAuth(home / "state" / McpOAuthDirName, rec.get)
  if saved.isErr:
    echo "could not store the tokens: " & saved.error
    return 1
  echo "Logged in to " & url & "."
  0

type TraceArgs* = object
  sinceMs*: int64
  user*:    string

func parseTraceArgs*(args: seq[string]; nowMs: int64): Result[TraceArgs, string] =
  ## `[--since 7d|24h|2w|YYYY-MM-DD] [--user UUID]`
  var parsed = TraceArgs()
  var i = 0
  while i < args.len:
    if i + 1 >= args.len or args[i] notin ["--since", "--user"]:
      return err("unknown or incomplete option: " & args[i])
    if args[i] == "--since":
      parsed.sinceMs = ? parseTimeBound(args[i + 1], nowMs, isUntil = false)
    else:
      parsed.user = args[i + 1]
    i += 2
  ok(parsed)

proc exportTraces*(dir: string; sinceMs: int64; user: string): seq[string] =
  ## The trace lines in `dir` (`tracesDir(paddocks)`), oldest day first.
  var files: seq[string]
  for kind, path in walkDir(dir):
    if kind == pcFile and path.endsWith(".jsonl"):
      files.add path
  files.sort()
  for path in files:
    let text = try: readFile(path) except IOError: ""
    for line in text.splitLines:
      if line.strip.len > 0 and traceMatches(line, sinceMs, user):
        result.add line

proc ctlTraces*(paddocksDir: string; args: seq[string]): int =
  ## `ctl traces [--since …] [--user UUID]`: per-turn traces as JSON lines
  ## (written when DONKEY_TRACES is on), for export.
  let options = parseTraceArgs(args, getTime().toUnix * 1000)
  if options.isErr:
    echo options.error
    echo "usage: donkey ctl traces [--since 7d|24h|YYYY-MM-DD] [--user UUID]"
    return 1
  for line in exportTraces(tracesDir(paddocksDir), options.get.sinceMs, options.get.user):
    echo line
  0

proc ctlDeliveries*(home: string): int =
  ## `ctl deliveries`: the replies a channel refused, waiting for a retry or
  ## dead (app/dead_letters), one per line.
  let path = home / "state" / "dead_letters.json"
  if not fileExists(path):
    echo "no failed deliveries"
    return 0
  let letters = decodeDeadLetters(readFile(path))
  if letters.isErr:
    echo "cannot read " & path & ": " & letters.error
    return 1
  if letters.get.len == 0:
    echo "no failed deliveries"
  for l in letters.get:
    echo operatorLine(l)
  0

proc ctlInsights*(paddocksDir: string; args: seq[string]): int =
  ## `ctl insights [--since …] [--user UUID]` (E7.8): the traces summed —
  ## turns, tokens, tools and their failures, providers, channels, outcomes —
  ## and, for one person, the learned skills loaded most.
  let options = parseTraceArgs(args, getTime().toUnix * 1000)
  if options.isErr:
    echo options.error
    echo "usage: donkey ctl insights [--since 7d|24h|YYYY-MM-DD] [--user UUID]"
    return 1
  let period = (if options.get.sinceMs > 0: "since " & $fromUnix(options.get.sinceMs div 1000).utc.format("yyyy-MM-dd")
                else: "all kept traces") &
               (if options.get.user.len > 0: ", " & options.get.user else: "")
  echo formatInsights(aggregateInsights(
    exportTraces(tracesDir(paddocksDir), options.get.sinceMs, options.get.user)), period)
  if options.get.user.len > 0:
    var skills = newLearnedSkills(newFsAdapter(), paddocksDir / options.get.user).list()
    skills.sort(proc(a, b: LearnedSkill): int = cmp(b.usage.loads, a.usage.loads))
    if skills.len > 0:
      echo "Learned skills loaded most:"
      for i, s in skills:
        if i >= 5: break
        echo "  " & s.doc.name & ": " & $s.usage.loads
  0

proc ctlToolAddHttp*(home, registryPath: string; args: seq[string]): int =
  ## `ctl tool add-http <url> [--token-env NAME | --oauth]`: a remote MCP
  ## server over Streamable HTTP. Only the variable name is stored, never the
  ## token; `--oauth` logs in right away.
  if args.len == 0:
    echo "usage: donkey ctl tool add-http <url> [--token-env NAME | --oauth]"
    return 1
  let url = args[0]
  var tokenEnv = ""
  var oauth = false
  var i = 1
  while i < args.len:
    if args[i] == "--token-env" and i + 1 < args.len:
      tokenEnv = args[i + 1]
      i += 2
    elif args[i] == "--oauth":
      oauth = true
      inc i
    else:
      echo "unknown option: " & args[i]
      return 1
  if oauth and tokenEnv.len > 0:
    echo "--oauth and --token-env are exclusive"
    return 1
  let valid = validMcpHttpUrl(url)
  if valid.isErr:
    echo valid.error
    return 1
  saveToolEntry(registryPath, ToolEntry(kind: tkMcpHttp, url: url,
                                        tokenEnv: tokenEnv, oauth: oauth))
  echo "Registered MCP server (HTTP): " & url &
    (if tokenEnv.len > 0: " — bearer from $" & tokenEnv
     elif oauth: " — OAuth" else: "")
  if oauth:
    return ctlMcpLogin(home, url)
  0










proc dispatchSchedule(stateDir: string; args: seq[string];
                      flagArgs: seq[string] = @[]): int =
  ## `args[1] == "schedule"`; `args[2]` is the subcommand.
  ##
  ## `flagArgs` defaults to the raw `commandLineParams()`: `main()` parses
  ## argv with `std/getopt`, which swallows every `--flag` before the command
  ## registry sees it (`else: discard`), so `args` only carries positionals.
  ## Reading the raw argv here is the smallest fix that keeps `src/donkey.nim`
  ## out of this story; tests can inject `flagArgs` explicitly.
  let rawFlags = if flagArgs.len > 0: flagArgs else: commandLineParams()
  let sub = if args.len >= 3: args[2] else: ""
  let asJson = scheduleHasFlag(rawFlags, "--json")
  if sub == "list":
    let r = ctlScheduleList(stateDir, asJson, epochMs())
    if r.isErr: echo "Error: " & r.error; return 1
    echo r.get()
    return 0

  if sub == "show":
    if args.len < 4 or args[3].startsWith("--"):
      echo "Error: missing schedule id"
      return 1
    let r = ctlScheduleShow(stateDir, args[3], asJson, epochMs())
    if r.isErr: echo "Error: " & r.error; return 1
    echo r.get()
    return 0

  if sub == "add":
    let id = scheduleAddId(rawFlags, args)
    if id.len == 0 or id.startsWith("--"):
      echo "Error: missing schedule id"
      return 1
    let cron = scheduleFlagValue(rawFlags, "--cron")
    let user = scheduleFlagValue(rawFlags, "--user")
    let payload = scheduleFlagValue(rawFlags, "--payload")
    if cron.isNone:
      echo "Error: --cron is required"
      return 1
    if user.isNone:
      echo "Error: --user is required"
      return 1
    if payload.isNone:
      echo "Error: --payload is required"
      return 1
    let channel = scheduleFlagValue(rawFlags, "--channel")
      .get(ScheduleDefaultChannel)
    let tz = scheduleFlagValue(rawFlags, "--tz").get(ScheduleDefaultTz)
    let catchUp = scheduleFlagValue(rawFlags, "--catchup")
      .get(scheduleFlagValue(rawFlags, "--catch-up").get(ScheduleDefaultCatchUp))
    let r = ctlScheduleAdd(stateDir, id, cron.get(), user.get(),
                           payload.get(), epochMs(), channel = channel, tz = tz,
                           catchUp = catchUp)
    if r.isErr: echo "Error: " & r.error; return 1
    echo r.get()
    return 0

  if sub in ["remove", "enable", "disable"]:
    if args.len < 4 or args[3].startsWith("--"):
      echo "Error: missing schedule id"
      return 1
    let r =
      if sub == "remove": ctlScheduleRemove(stateDir, args[3])
      else: ctlScheduleSetEnabled(stateDir, args[3], sub == "enable")
    if r.isErr: echo "Error: " & r.error; return 1
    echo r.get()
    return 0

  scheduleUsage()
  2

# ── dispatch ───────────────────────────────────────────────────────────────────

proc dispatchCtl*(cfg: DonkeyConfig;
                  memory: MdFileAdapter;
                  registryPath: string;
                  args: seq[string];
                  buildCompleteFnRef: proc(preferencesMd: string): CompleteFn): int =
  ## Routes ctl subcommands. Returns exit code (0=ok, 1=error, 2=unrecognized).
  if args.len < 2: return 2  # unrecognized — show help in caller

  # ── user ──
  if args[1] == "user" and args.len >= 3 and args[2] == "list":
    ctlUserList(memory); return 0
  if args[1] == "user" and args.len >= 4 and args[2] == "show":
    let r = ctlUserShow(memory, args[3])
    if r.isErr: echo r.error; return 1
    return 0
  if args[1] == "user" and args.len >= 6 and args[2] == "edit":
    let res = ctlUserEdit(memory, args[3], args[4], args[5 .. ^1].join(" "))
    if res.isErr: echo "Error: " & res.error; return 1
    return 0
  if args[1] == "user" and args.len >= 4 and args[2] == "revoke":
    let res = ctlUserRevoke(memory, args[3], true)
    if res.isErr: echo res.error; return 1
    return 0
  if args[1] == "user" and args.len >= 4 and args[2] == "allow":
    let res = ctlUserRevoke(memory, args[3], false)
    if res.isErr: echo res.error; return 1
    return 0

  # ── whatsapp (E31.2, modo GOWA) ──
  if args[1] == "whatsapp" and args.len >= 4 and args[2] == "pair":
    let r = ctlWhatsappPair(cfg, args[3])
    if r.isErr: echo r.error; return 1
    echo r.get()
    return 0
  if args[1] == "whatsapp" and args.len >= 3 and args[2] == "status":
    let r = ctlWhatsappStatus(cfg)
    if r.isErr: echo r.error; return 1
    echo r.get()
    return 0

  # ── editors (E10.2) ──
  if args[1] == "editor" and args.len >= 3 and args[2] in ["list", "revoke", "confirm"]:
    let editors = newEditorRegistry(newFsAdapter(), cfg.home / "state" / "editors.json",
      proc(n: int): Result[seq[byte], string] {.gcsafe, raises: [].} =
        err("ctl does not pair editors"),
      proc(): int64 {.gcsafe, raises: [].} = epochMs())
    if editors.isErr: echo editors.error; return 1
    if args[2] == "list":
      echo editors.get.editorTable()
      return 0
    if args[2] == "confirm":
      ## E15.4/R6: o operador confirma um pareamento pendente sem canal;
      ## a confirmação fica no log de auditoria (quem, quando, para quem).
      if args.len < 5: echo "usage: donkey ctl editor confirm <code> <uuid>"; return 1
      let envUser = cfg.env.get("USER")
      let operator = if envUser.len > 0: envUser else: "ctl"
      let confirmed = editors.get.confirmPairingByOperator(args[3], UserId(args[4]), operator)
      if confirmed.isErr: echo confirmed.error; return 1
      echo "confirmed: " & confirmed.get & " now pairs as " & args[4]
      return 0
    if args.len < 4: echo "usage: donkey ctl editor revoke <id>"; return 1
    let revoked = editors.get.revokeEditor(args[3])
    if revoked.isErr: echo revoked.error; return 1
    echo "revoked " & args[3]
    return 0

  # ── pairing ──
  let pairingStore = newPairingStore(cfg.home / "state" / "pairings.json")
  if args[1] == "pair" and args.len >= 3 and args[2] == "list":
    let res = ctlPairList(pairingStore)
    if res.isErr: echo res.error; return 1
    return 0
  if args[1] == "pair" and args.len >= 4 and args[2] == "approve":
    let res = ctlPairApprove(cfg, memory, pairingStore, args[3])
    if res.isErr: echo res.error; return 1
    return 0
  if args[1] == "pair" and args.len >= 4 and args[2] == "reject":
    let res = ctlPairReject(pairingStore, args[3])
    if res.isErr: echo res.error; return 1
    return 0

  # ── approval ──
  let approvalStore = newApprovalStore(cfg.home / "state" / "approvals.json")
  if args[1] == "approval" and args.len >= 3 and args[2] == "standing":
    let standing = newStandingApprovals(cfg.home / "state" / StandingApprovalsFile).toStandingPort()
    let res = ctlStandingApprovals(standing, args[3 .. ^1])
    if res.isErr: echo res.error; return 1
    return 0
  if args[1] == "approval" and args.len >= 3 and args[2] == "list":
    let res = ctlApprovalList(approvalStore, if args.len >= 4: args[3] else: "")
    if res.isErr: echo res.error; return 1
    return 0
  if args[1] == "approval" and args.len >= 4 and args[2] == "approve":
    let res = ctlApprovalDecide(approvalStore, args[3], true)
    if res.isErr: echo res.error; return 1
    return 0
  if args[1] == "approval" and args.len >= 4 and args[2] == "deny":
    let res = ctlApprovalDecide(approvalStore, args[3], false)
    if res.isErr: echo res.error; return 1
    return 0

  # ── secret ──
  let secretVault = newSecretVault(cfg.home)
  if args[1] == "secret" and args.len >= 3 and args[2] == "list":
    let res = ctlSecretList(secretVault)
    if res.isErr: echo res.error; return 1
    return 0
  if args[1] == "secret" and args.len >= 4 and args[2] == "set":
    if args.len > 4:
      echo "Error: pass the secret on stdin, not as a command-line argument."
      return 1
    let res = ctlSecretSet(secretVault, args[3])
    if res.isErr: echo res.error; return 1
    return 0
  if args[1] == "secret" and args.len >= 4 and args[2] == "remove":
    let res = ctlSecretRemove(secretVault, args[3])
    if res.isErr: echo res.error; return 1
    return 0
  if args[1] == "secret" and args.len >= 3 and args[2] == "import-env":
    let path = if args.len >= 4: args[3] else: envFilePath(resolveHome(cfg.env))
    let res = ctlSecretImportEnv(secretVault, path)
    if res.isErr: echo res.error; return 1
    return 0

  # ── session ──
  if args[1] == "session" and args[2] == "prune" and args.len >= 4:
    ## Poda manual: sem política automática, com `--dry-run` e idade
    ## obrigatória. A sessão mais nova nunca sai.
    let uid = UserId(args[3])
    let dryRun = "--dry-run" in commandLineParams()
    var olderThan = 0
    let raw = commandLineParams()
    for i, a in raw:
      if a == "--older-than" and i + 1 < raw.len:
        try: olderThan = parseInt(raw[i + 1])
        except ValueError: olderThan = 0
    let dir = cfg.paddocks / $uid / SessionsDirName
    let pruned = pruneSessions(newFsAdapter(), dir, epochMs() div 1000,
                               olderThan, dryRun)
    if pruned.isErr:
      echo "prune error: " & pruned.error
      return 1
    let r = pruned.get()
    if r.candidates.len == 0:
      echo "Nothing older than " & $olderThan & " days."
      return 0
    for id in r.candidates:
      echo "  " & id & ".jsonl"
    if dryRun:
      echo "Would delete " & $r.candidates.len & " session(s) (dry run)"
    else:
      echo "Deleted " & $r.deleted & " session(s)"
    return 0
  if args[1] == "session" and args.len >= 4 and args[2] == "list":
    var sm: SessionManager
    sm.init()
    ctlSessionList(sm, args[3]); return 0

  # ── tool ──
  if args[1] == "tool" and args.len >= 4 and args[2] == "install":
    ctlToolInstall(registryPath, args[3], args[4 ..^ 1]); return 0
  if args[1] == "tool" and args.len >= 3 and args[2] == "add-http":
    return ctlToolAddHttp(cfg.home, registryPath, args[3 ..^ 1])
  if args[1] == "traces":
    return ctlTraces(cfg.paddocks, args[2 ..^ 1])
  if args[1] == "insights":
    return ctlInsights(cfg.paddocks, args[2 ..^ 1])
  if args[1] == "deliveries":
    return ctlDeliveries(cfg.home)
  if args[1] == "mcp" and args.len >= 4 and args[2] == "login":
    return ctlMcpLogin(cfg.home, args[3], cfg.env, args[4 ..^ 1])

  # ── skill ──
  let skillsPath = cfg.home / "skills.toml"
  if args[1] == "skill" and args.len >= 4 and args[2] in ["learned", "rollback", "promote"] and
      not validPaddockId(args[3]):
    echo "not a person id: " & args[3]
    return 1
  if args[1] == "skill" and args.len >= 4 and args[2] == "learned":
    ## A person's learned skills (E7.7): the journey, or one skill, or
    ## archive and restore.
    let store = newLearnedSkills(newFsAdapter(), cfg.paddocks / args[3])
    if args.len == 4:
      echo journey(store)
      return 0
    if args.len >= 6:
      let done =
        case args[4]
        of "show": store.read(args[5]).map(proc(d: SkillDoc): string = renderSkillMd(d))
        of "archive": store.archive(args[5], epochMs()).map(proc(): string = "archived " & args[5])
        of "restore": store.restore(args[5]).map(proc(): string = "restored " & args[5])
        else: err(Result[string, string], "usage: donkey ctl skill learned <uuid> [show|archive|restore <name>]")
      if done.isErr:
        echo done.error
        return 1
      echo done.get
      return 0
    echo "usage: donkey ctl skill learned <uuid> [show|archive|restore <name>]"
    return 1
  if args[1] == "skill" and args.len >= 5 and args[2] == "promote":
    ## One person's learned skill to everyone (shared, read only).
    let promoted = promoteSkill(newFsAdapter(), cfg.home, args[3], args[4], epochMs())
    if promoted.isErr:
      echo promoted.error
      return 1
    echo "promoted " & args[4] & " to every person"
    return 0
  if args[1] == "skill" and args.len >= 4 and args[2] == "rollback":
    ## The newest curator backup of a person's learned skills (E7.6).
    let rolled = rollbackSkills(newFsAdapter(), cfg.paddocks / args[3], epochMs())
    if rolled.isErr:
      echo rolled.error
      return 1
    echo rolled.get
    return 0
  if args[1] == "skill" and args[2] == "install" and args.len >= 5:
    let r = ctlSkillInstall(cfg, skillsPath, args[3], args[4], args[5 ..^ 1])
    if r.isErr: return 1
    return 0
  if args[1] == "skill" and args[2] == "install" and args.len == 4:
    ## Remote install (slug only)
    let r = ctlSkillInstallRemote(cfg.home,
                          cfg.env.get("CLAWHUB_REGISTRY", ClawhubDefaultRegistry),
                          args[3])
    if r.isErr: return 1
    return 0
  if args[1] == "skill" and args[2] == "search" and args.len >= 4:
    let r = ctlSkillSearchRemote(cfg.env.get("CLAWHUB_REGISTRY", ClawhubDefaultRegistry), args[3])
    if r.isErr: return 1
    return 0
  if args[1] == "skill" and args[2] == "list" and args.len >= 3:
    ctlSkillList(skillsPath); return 0
  if args[1] == "skill" and args[2] == "update" and args.len >= 5:
    let r = ctlSkillUpdate(cfg, skillsPath, args[3], args[4], args[5 ..^ 1])
    if r.isErr: return 1
    return 0
  if args[1] == "skill" and args[2] == "update" and args.len >= 3:
    let slug = if args.len >= 4: args[3] else: ""
    let r = ctlSkillUpdateRemote(cfg.home,
                         cfg.env.get("CLAWHUB_REGISTRY", ClawhubDefaultRegistry),
                         slug)
    if r.isErr: return 1
    return 0

  # ── provider ──
  if args[1] == "provider" and args.len >= 4 and args[2] == "test":
    let r = ctlProviderTest(args[3], buildCompleteFnRef)
    if r.isErr: return 1
    return 0

  # ── schedule ──
  if args[1] == "schedule":
    ## Same state dir the daemon uses (`{home}/state`), so read-only commands
    ## work with the daemon stopped.
    return dispatchSchedule(cfg.home / "state", args)

  # ── memory ──
  when defined(withPostgres) or defined(withSqlite):
    proc makeMagmaMemory(): MdFileAdapter =
      MdFileAdapter(
        paddocksDir: cfg.paddocks,
        magmaDsn: cfg.env.get("DONKEY_PG_DSN"),
        magmaEnv: magmaEnvironment(cfg.env),
        magmaSqlitePath:
          block:
            cfg.env.get("DONKEY_MAGMA_SQLITE_PATH", cfg.home / "state" / "magma.sqlite"),
        magmaSqliteVectorPath: cfg.env.get("DONKEY_SQLITE_VEC_PATH", cfg.env.get("DONKEY_SQLITE_VECTOR_PATH")),
      )

    if args[1] == "memory" and args[2] == "search" and args.len >= 5:
      ctlMemorySearch(makeMagmaMemory(), args[3], args[4]); return 0
    if args[1] == "memory" and args[2] == "import" and args.len >= 4:
      ctlMemoryImport(makeMagmaMemory(), args[3]); return 0
    if args[1] == "memory" and args[2] == "ingest" and args.len >= 5:
      let uid = UserId(args[3])
      let mem = makeMagmaMemory()
      let ingested = ingestMemoryFile(
        mem.toRuntimePort(), uid, mem.paddockDir(uid), args[4],
        fs = newFsAdapter())
      if ingested.isErr:
        echo "ingest error: " & ingested.error
        return 1
      let stats = ingested.get()
      echo "Ingested " & $stats.chunks & " chunks (" & $stats.bytes &
           " bytes) from " & args[4]
      return 0
    if args[1] == "memory" and args[2] == "export" and args.len >= 4:
      let outDir = if args.len >= 5: args[4] else: ""
      ctlMemoryExport(makeMagmaMemory(), args[3], outDir); return 0
    if args[1] == "memory" and args[2] == "export-ledger" and args.len >= 4:
      let uid = UserId(args[3])
      let mem = makeMagmaMemory()
      let exported = mem.exportMemoriesToLedger(uid, newFsAdapter())
      if exported.isErr:
        echo "export-ledger error: " & exported.error
        return 1
      echo "Exported " & $exported.get() & " new record(s) to " &
           ledgerPath(mem.paddockDir(uid))
      return 0
    if args[1] == "memory" and args[2] == "verify" and args.len >= 4:
      let uid = UserId(args[3])
      let mem = makeMagmaMemory()
      let ledger = ledgerPath(mem.paddockDir(uid))
      let verified = verifyMemoryChain(newFsAdapter(), ledger)
      if verified.isErr:
        echo "ledger INVALID: " & verified.error
        return 1
      echo "Ledger OK: " & $verified.get() & " record(s) in " & ledger
      return 0
    if args[1] == "memory" and args[2] == "prune-entities" and args.len >= 4:
      let uid = UserId(args[3])
      let dryRun = "--dry-run" in args
      let pruned = makeMagmaMemory().pruneEntities(uid, dryRun)
      if pruned.isErr:
        echo "prune error: " & pruned.error
        return 1
      if dryRun:
        echo "Would delete " & $pruned.get() & " entity node(s) (dry run)"
      else:
        echo "Deleted " & $pruned.get() & " entity node(s)"
      return 0
    if args[1] == "memory" and args[2] == "access" and args.len >= 4:
      let uid = UserId(args[3])
      let mem = makeMagmaMemory()
      for line in accessReportLines(mem.memoryIds(uid), mem.loadAccess(uid)):
        echo line
      return 0
    if args[1] == "memory" and args[2] == "reindex" and args.len >= 4:
      let uid = UserId(args[3])
      let dryRun = "--dry-run" in args
      let reindexed = makeMagmaMemory().reindexFromLedger(uid, newFsAdapter(), dryRun)
      if reindexed.isErr:
        echo "reindex error: " & reindexed.error
        return 1
      let r = reindexed.get()
      if dryRun:
        echo "Would reindex " & $r.records & " record(s) (dry run; nothing touched)"
      else:
        echo "Reindexed " & $r.records & " record(s): " & $r.deleted &
             " node(s) deleted, " & $r.written & " written"
      return 0
  else:
    if args[1] == "memory" and args[2] in ["search", "import", "ingest", "export", "export-ledger", "verify", "reindex", "prune-entities", "access"]:
      echo "This build disabled MAGMA support; rebuild with -d:withPostgres or -d:withSqlite"
      return 1

  # ── status ──
  if args[1] == "status" and args.len >= 2:
    let r = ctlStatus(cfg)
    if r.isErr: echo r.error; return 1
    return 0

  # ── breaker ──
  if args[1] == "breaker" and args.len >= 3 and args[2] == "reset":
    if args.len < 4:
      echo "usage: donkey ctl breaker reset <host>"
      return 1
    let r = ctlBreakerReset(cfg, args[3])
    if r.isErr: echo r.error; return 1
    return 0

  # ── unrecognized ──
  2
