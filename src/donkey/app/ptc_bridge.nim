## ptc_bridge — polls the sandbox workspace for tool requests (E38.1/P1).
##
## Transport is files (the OCI sandbox has no network; the mounted
## workspace is the one surface OCI and Wasm share): the script writes
## `.ptc/requests/<id>.json`, this bridge answers `.ptc/responses/<id>.json`.
## The pipeline per request is the pure decision of domain/tools/ptc_pure
## (token → allowlist → budget) and dispatch goes through the injected
## function — in production `executeNativeTool` itself, so every gate of a
## direct call (session tools, approvals, subagent restriction) applies
## unchanged (PTC-I1). Refusals never consume budget; only dispatched
## calls are logged, with the error when dispatch itself failed.

import std/[algorithm, json, options, os, strutils, sysrand]
import chronos
import ../core/pipeops
import ../domain/message
import ../domain/tools/ptc_pure
import ../ports/fs

type
  PtcDispatchFn* = proc(req: PtcRequest): Future[PtcResponse] {.async.}

  PtcBridge* = ref object
    token*:       string
    allowed*:     seq[string]
    maxCalls*:    int
    callsUsed*:   int
    log*:         seq[PtcCallLog]
    checkpointNow*: bool                     ## algum despacho pediu checkpoint
    newHistory*:  Option[ConversationHistory] ## último newHistory dos despachos
    dispatch*:    PtcDispatchFn
    stopped*:     bool
    polling*:     bool  ## uma varredura por vez (o drain final espera ela)

const
  PtcMaxRequestBytes* = 1024 * 1024
    ## Teto de uma requisição: o script do sandbox escreve o arquivo, e um
    ## JSON gigante não pode inflar a memória do daemon.
  PtcMaxRequestsPerPoll* = 32
    ## Requisições tratadas por varredura: o resto fica na fila para a
    ## próxima, em vez de uma varredura monopolizar o laço.

proc newPtcBridge*(token: string; allowed: seq[string];
                   dispatch: PtcDispatchFn;
                   maxCalls = PtcMaxCalls): PtcBridge =
  PtcBridge(token: token, allowed: allowed, maxCalls: maxCalls, dispatch: dispatch)

proc randomPtcToken*(): string =
  ## 32 bytes do SO, hex: o token de uma execução (PTC-I3).
  var bytes: array[32, byte]
  if not urandom(bytes):
    return ""
  result = newString(bytes.len * 2)
  for i, b in bytes:
    let hx = "0123456789abcdef"
    result[i * 2] = hx[int(b) shr 4]
    result[i * 2 + 1] = hx[int(b) and 0xF]

proc preparePtcWorkspace*(fs: FsRuntimePort; workspace,
                          token: string): Result[string, string] =
  ## Cria `.ptc/{requests,responses}`, grava o token (0600, desde o primeiro
  ## byte) e o stub `donkey_tools.py`. Devolve o rpcDir.
  let rpcDir = workspace / ".ptc"
  ## O estado persistente (P6) mora FORA do rpcDir: a limpeza do run apaga
  ## o .ptc inteiro, e o state precisa sobreviver a ela.
  ? fs.createDir(workspace / ".ptc-state")
  ? fs.createDir(rpcDir / "requests")
  ? fs.createDir(rpcDir / "responses")
  ? fs.writePrivate(rpcDir / "token", token)
  ? fs.writeFile(rpcDir / "donkey_tools.py", PtcPythonStub)
  ok(rpcDir)

proc handlePtcRequest*(b: PtcBridge; req: PtcRequest): Future[PtcResponse] {.async.} =
  ## Uma requisição autenticada: decide (puro), despacha, loga.
  case decidePtcCall(req.token, b.token, req.tool, b.allowed, b.callsUsed,
                     b.maxCalls)
  of ptcBadToken:
    return PtcResponse(id: req.id, ok: false, error: "token inválido")
  of ptcNotAllowed:
    return PtcResponse(id: req.id, ok: false,
      error: "ferramenta '" & req.tool & "' não disponível no execute_code. " &
             "Disponíveis: " & b.allowed.join(", "))
  of ptcBudgetExhausted:
    return PtcResponse(id: req.id, ok: false,
      error: "limite de " & $b.maxCalls & " chamadas de ferramenta atingido")
  of ptcAllow:
    inc b.callsUsed
    var resp: PtcResponse
    try:
      resp = await b.dispatch(req)
    except CatchableError as e:
      resp = PtcResponse(id: req.id, ok: false,
                         error: "erro interno da ponte: " & e.msg)
    b.log.add PtcCallLog(tool: req.tool,
                         error: (if resp.ok: "" else: resp.error))
    return PtcResponse(id: req.id, ok: resp.ok, result: resp.result,
                       error: resp.error)

proc validPtcFileId*(id: string): bool =
  ## O id vira nome de arquivo dos dois lados: só caracteres de nome seguro.
  id.len > 0 and id.allCharsInSet({'a'..'z', 'A'..'Z', '0'..'9', '-', '_'})

proc ptcWorkspaceSafe*(fs: FsRuntimePort; rpcDir: string): bool =
  ## `.ptc`, requests e responses têm de ser diretórios REAIS. O script do
  ## sandbox escreve no workspace: se um deles virar symlink, a varredura e a
  ## resposta desviariam para fora. `isSymlink` é lstat (não segue).
  for path in [rpcDir, rpcDir / "requests", rpcDir / "responses"]:
    if fs.isSymlink(path):
      return false
    let kind = fs.entryKind(path)
    ## Not created yet is not tampering: the poll loop may start before
    ## preparePtcWorkspace. A path of the wrong kind is.
    if kind != fekMissing and kind != fekDir:
      return false
  true

proc publishPtcResponse(fs: FsRuntimePort; responsesDir, id: string;
                        resp: PtcResponse): bool =
  ## `writePrivate` cria um temporário de nome imprevisível com O_EXCL|0600 e
  ## renomeia: nunca um `<id>.json.tmp` previsível que o script symlinkaria.
  fs.writePrivate(responsesDir / (id & ".json"), encodePtcResponse(resp)).isOk

proc ptcPollOnce*(b: PtcBridge; fs: FsRuntimePort;
                  rpcDir: string): Future[int] {.async.} =
  ## Uma varredura: cada requisição nova é despachada uma vez, a resposta é
  ## escrita atomicamente e a requisição sai da fila. Duas varreduras nunca
  ## se sobrepõem (o drain final do dono espera a que está em curso).
  if b.polling:
    return 0
  b.polling = true
  defer: b.polling = false
  if not ptcWorkspaceSafe(fs, rpcDir):
    return 0
  let requestsDir = rpcDir / "requests"
  let responsesDir = rpcDir / "responses"
  let entries = fs.listDir(requestsDir)
  if entries.isErr:
    return 0
  var paths: seq[string]
  for entry in entries.get():
    if entry.kind == fekFile and entry.path.endsWith(".json"):
      paths.add entry.path
  paths.sort()
  var handled = 0
  for path in paths:
    if handled >= PtcMaxRequestsPerPoll:
      break
    let name = path.extractFilename()
    let fileId = name[0 ..< name.len - 5]
    if not validPtcFileId(fileId):
      discard fs.remove(path, false)
      inc handled
      continue
    let body = fs.readCapped(path, PtcMaxRequestBytes)
    if body.isErr:
      ## Ilegível ou acima do teto: recusa nomeada e a requisição sai da
      ## fila (senão ela seria relida a cada varredura).
      let refused = PtcResponse(id: fileId, ok: false,
                                error: "requisição ptc recusada: " & body.error)
      if publishPtcResponse(fs, responsesDir, fileId, refused):
        discard fs.remove(path, false)
        inc result
      inc handled
      continue
    let req = parsePtcRequest(body.get())
    let resp = if req.isErr:
      PtcResponse(id: fileId, ok: false, error: req.error)
    else:
      await b.handlePtcRequest(req.get())
    if publishPtcResponse(fs, responsesDir, fileId, resp):
      discard fs.remove(path, false)
      inc result
    inc handled

proc ptcPollLoop*(b: PtcBridge; fs: FsRuntimePort; rpcDir: string) {.async.} =
  ## Sonda o diretório até `stopped` — o dono liga antes do sandbox e para
  ## quando ele termina.
  while not b.stopped:
    if not ptcWorkspaceSafe(fs, rpcDir):
      ## Caminho adulterado (symlink): encerra em vez de sondar para fora.
      b.stopped = true
      break
    discard await b.ptcPollOnce(fs, rpcDir)
    await sleepAsync(milliseconds(120))

proc ptcSummary*(b: PtcBridge): string =
  ## O rodapé do resultado do execute_code: erros das chamadas do script.
  ptcErrorSummary(b.log)

proc cleanupPtcWorkspace*(fs: FsRuntimePort; rpcDir: string) =
  ## Apaga requisições, respostas e o token com o run (PTC-I2).
  discard fs.remove(rpcDir, true)
