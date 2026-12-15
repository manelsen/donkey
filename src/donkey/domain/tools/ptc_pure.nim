## ptc_pure — the programmatic tool-calling contract (E37.1/P1–P5).
##
## The script in the sandbox writes request files; the daemon bridge
## (app/ptc_bridge) polls them, runs THIS decision (token → allowlist →
## budget), dispatches through the ordinary tool path and writes response
## files. Transport is files because the OCI sandbox has no network and
## the workspace mount is the one surface OCI and Wasm share (P1).

import std/[json, strutils]
import ../../core/pipeops
import ../builtin_tools
import ../more_tools

const
  PtcMaxCalls* = 50
    ## Orçamento de chamadas despachadas por execução (o do Hermes).

  PtcAllowedTools* = [WebSearchToolName, WebFetchToolName, ReadFileToolName,
                      FindToolName, GrepToolName, InspectImageToolName,
                      CurrentTimeToolName]
    ## Fase 1 (P3): só leitura. Escrita/`terminal` entram na fase 2 (E39).

type
  PtcDecision* = enum
    ptcAllow
    ptcBadToken
    ptcNotAllowed
    ptcBudgetExhausted

  PtcRequest* = object
    id*:    string
    token*: string
    tool*:  string
    args*:  JsonNode  ## objeto de argumentos (default {})

  PtcResponse* = object
    id*:     string
    ok*:     bool
    result*: string  ## o texto da ferramenta quando ok
    error*:  string  ## a recusa/erro nomeado quando não

  PtcCallLog* = object
    tool*:  string
    error*: string  ## "" = chamou e funcionou

func ptcAllowedTools*(sessionTools: seq[string]; restrictTools: bool;
                      allowedTools: seq[string]): seq[string] =
  ## A allowlist efetiva: PtcAllowedTools ∩ ferramentas da sessão (∩ a
  ## restrição de subagente, quando há).
  for name in PtcAllowedTools:
    if name notin sessionTools: continue
    if restrictTools and name notin allowedTools: continue
    result.add name

func decidePtcCall*(reqToken, runToken, tool: string;
                    allowed: seq[string];
                    callsUsed: int; maxCalls = PtcMaxCalls): PtcDecision =
  ## O pipeline do Hermes, puro: token (vazio falha fechado) → allowlist →
  ## orçamento. Recusa não consome orçamento (quem chama só incrementa no allow).
  if runToken.len == 0 or reqToken != runToken:
    return ptcBadToken
  if tool notin allowed:
    return ptcNotAllowed
  if callsUsed >= maxCalls:
    return ptcBudgetExhausted
  ptcAllow

proc parsePtcRequest*(body: string): Result[PtcRequest, string] =
  ## Um arquivo de requisição: {id, token, tool, args{...}}.
  let node = try:
    parseJson(body)
  except CatchableError as e:
    return err("requisição ptc ilegível: " & e.msg)
  if node.kind != JObject:
    return err("requisição ptc ilegível: não é um objeto")
  let req = try:
    PtcRequest(id: node{"id"}.getStr(""),
               token: node{"token"}.getStr(""),
               tool: node{"tool"}.getStr(""),
               args: (if node{"args"} == nil: %*{} else: node{"args"}))
  except CatchableError as e:
    return err("requisição ptc inválida: " & e.msg)
  if req.id.len == 0 or req.tool.len == 0 or req.token.len == 0:
    return err("requisição ptc incompleta: faltou id, token ou tool")
  if not req.id.allCharsInSet({'a'..'z', 'A'..'Z', '0'..'9', '-', '_'}):
    return err("requisição ptc inválida: id com caracteres de caminho")
  if req.args.kind != JObject:
    return err("requisição ptc inválida: args precisa ser um objeto")
  ok(req)

func encodePtcResponse*(r: PtcResponse): string =
  ## O arquivo de resposta, em JSON de uma linha.
  $ %* {"id": r.id, "ok": r.ok, "result": r.result, "error": r.error}

proc parsePtcResponse*(body: string): Result[PtcResponse, string] =
  let node = try:
    parseJson(body)
  except CatchableError as e:
    return err("resposta ptc ilegível: " & e.msg)
  if node.kind != JObject:
    return err("resposta ptc ilegível: não é um objeto")
  try:
    ok(PtcResponse(id: node{"id"}.getStr(""),
                   ok: node{"ok"}.getBool(false),
                   result: node{"result"}.getStr(""),
                   error: node{"error"}.getStr("")))
  except CatchableError as e:
    err("resposta ptc inválida: " & e.msg)

func ptcErrorSummary*(calls: seq[PtcCallLog]): string =
  ## O resumo que o resultado do execute_code carrega: um script que ignora
  ## o erro de uma chamada não pode reportar sucesso limpo (como no Hermes).
  var failed: seq[PtcCallLog]
  for entry in calls:
    if entry.error.len > 0:
      failed.add entry
  if failed.len == 0:
    return ""
  result = "[ptc: " & $calls.len & " chamadas de ferramenta, " &
           $failed.len & " com erro:"
  for i, entry in failed:
    if i >= 5: break
    result.add " " & entry.tool & ": " & entry.error & ";"
  result.add "]"

const PtcPythonStub* = """# donkey_tools — stub gerado pelo Donkey para execute_code com ferramentas (E38).
# Transporte por arquivos (P1): requisição em .ptc/requests/<id>.json, resposta
# em .ptc/responses/<id>.json. Só stdlib. O token vive em .ptc/token (0600).
import atexit
import json
import os
import time
import uuid


class ToolError(Exception):
    pass


def _state_path():
    env = os.environ.get("DONKEY_PTC_STATE")
    if env:
        return env
    return os.path.join(os.getcwd(), ".ptc-state", "state.json")


def _load_state():
    try:
        with open(_state_path()) as fh:
            data = json.load(fh)
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


state = _load_state()


def _save_state():
    try:
        payload = json.dumps(state)
        if len(payload) > 1000000:
            return
        os.makedirs(os.path.dirname(_state_path()), exist_ok=True)
        tmp = _state_path() + ".tmp"
        with open(tmp, "w") as fh:
            fh.write(payload)
        os.replace(tmp, _state_path())
    except (OSError, TypeError, ValueError):
        pass


atexit.register(_save_state)


def _ptc_dir():
    env = os.environ.get("DONKEY_PTC_DIR")
    if env:
        return env
    return os.path.join(os.getcwd(), ".ptc")


def _load_token():
    with open(os.path.join(_ptc_dir(), "token")) as fh:
        return fh.read().strip()


def call_tool(name, **kwargs):
    rpc = _ptc_dir()
    req_dir = os.path.join(rpc, "requests")
    resp_dir = os.path.join(rpc, "responses")
    os.makedirs(req_dir, exist_ok=True)
    os.makedirs(resp_dir, exist_ok=True)
    req_id = uuid.uuid4().hex
    req_path = os.path.join(req_dir, req_id + ".json")
    tmp_path = req_path + ".tmp"
    with open(tmp_path, "w") as fh:
        json.dump({"id": req_id, "token": _load_token(), "tool": name,
                   "args": kwargs}, fh)
    os.replace(tmp_path, req_path)
    resp_path = os.path.join(resp_dir, req_id + ".json")
    deadline = time.time() + float(os.environ.get("DONKEY_PTC_TIMEOUT_S", "900"))
    while time.time() < deadline:
        if os.path.exists(resp_path):
            try:
                with open(resp_path) as fh:
                    resp = json.load(fh)
            except (OSError, ValueError):
                time.sleep(0.05)
                continue
            if resp.get("ok"):
                _save_state()
                return resp.get("result", "")
            raise ToolError(resp.get("error", "erro da ferramenta"))
        time.sleep(0.05)
    raise ToolError("tempo esgotado esperando a ferramenta " + name)


class _Tools:
    @property
    def state(self):
        return state

    def __getattr__(self, name):
        def _call(**kwargs):
            return call_tool(name, **kwargs)
        return _call


tools = _Tools()
"""

func ptcStubPreamble*(script: string): string =
  ## O preâmbulo que o daemon cola antes do script do modelo quando
  ## `with_tools` está ligado: `tools` vira o objeto de chamadas. O daemon
  ## grava `PtcPythonStub` em `.ptc/donkey_tools.py` antes de rodar
  ## (preparePtcWorkspace); sem esse arquivo o import falha nomeado.
  "import sys\n" &
    "sys.path.insert(0, '.ptc')\n" &
    "from donkey_tools import tools, call_tool, ToolError\n" & script
