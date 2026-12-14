## The captcha/2FA screen link (E29.2/C7): pure session rules and the
## remote-input mapping. A screen session is born with an opaque token,
## lives 15 minutes, and is claimed by exactly one browser session: the
## first claim binds a cookie, and frames/input afterwards require it. A
## new screen for the same person revokes the previous link. Nothing here
## touches the conversation: frames and typed input never enter it.

import std/[json, tables]
import ../core/pipeops

const ScreenTtlMs* = 15 * 60 * 1000

type
  ScreenSession* = object
    token*:     string
    userId*:    string
    origin*:    string
    createdMs*: int64
    expiresMs*: int64
    cookie*:    string  ## "" until claimed; the claiming session's cookie

  ScreenSessions* = object
    entries*: Table[string, ScreenSession]  ## token -> session

func newScreenSessions*(): ScreenSessions =
  ScreenSessions(entries: initTable[string, ScreenSession]())

func createScreenSession*(sessions: var ScreenSessions; token, userId,
                          origin: string; nowMs: int64): ScreenSession =
  ## Opens a link for a person, revoking any previous one of theirs: a
  ## person has at most one live screen.
  var stale: seq[string]
  for key, session in sessions.entries:
    if session.userId == userId:
      stale.add(key)
  for key in stale:
    sessions.entries.del(key)
  result = ScreenSession(token: token, userId: userId, origin: origin,
                         createdMs: nowMs, expiresMs: nowMs + ScreenTtlMs)
  sessions.entries[token] = result

func revokeScreen*(sessions: var ScreenSessions; token: string) =
  sessions.entries.del(token)

func liveSession(sessions: var ScreenSessions; token: string;
                 nowMs: int64): Result[ScreenSession, string] =
  ## The session behind a token, if the link is known and unexpired.
  ## Expired links are dropped here, so every check prunes as it goes.
  if token.len == 0 or token notin sessions.entries:
    return err("link de tela desconhecido ou já encerrado")
  let session = sessions.entries[token]
  if nowMs > session.expiresMs:
    sessions.entries.del(token)
    return err("link de tela expirado (15 minutos); peça um novo à agente")
  ok(session)

func claimScreen*(sessions: var ScreenSessions; token, presentedCookie,
                  bindCookie: string; nowMs: int64): Result[ScreenSession, string] =
  ## The one-session claim: an unclaimed link binds the presented session
  ## to `bindCookie`; a claimed link only answers to that same cookie.
  ## Another browser opening the link is refused, never queued in.
  let session = ? liveSession(sessions, token, nowMs)
  if session.cookie.len == 0:
    if bindCookie.len == 0:
      return err("sessão de tela sem cookie")
    var bound = session
    bound.cookie = bindCookie
    sessions.entries[token] = bound
    return ok(bound)
  if presentedCookie.len == 0 or presentedCookie != session.cookie:
    return err("este link de tela já está em uso em outra sessão")
  ok(session)

func screenFor*(sessions: var ScreenSessions; token, cookie: string;
                nowMs: int64): Result[ScreenSession, string] =
  ## Frame/input access: live link, claimed by this very cookie.
  let session = ? liveSession(sessions, token, nowMs)
  if session.cookie.len == 0:
    return err("link de tela ainda não aberto no navegador")
  if cookie.len == 0 or cookie != session.cookie:
    return err("sessão de tela inválida para este link")
  ok(session)

type
  ScreenLinkFn* = proc(userId, origin: string): Result[string, string]
      {.gcsafe.}
    ## browser_screen: opens a link for that person at that origin and
    ## returns its URL. Built by the app service; the adapter only calls.

func screenOpenedReply*(url, origin: string): string =
  ## O resultado da ferramenta para o modelo repassar à pessoa: o link e
  ## o prazo — nunca um frame, nunca o que ela digitar.
  "Tela aberta em " & origin & ": " & url &
    " (15 minutos, uma sessão). Avise a pessoa para abrir o link e " &
    "resolver o captcha/2FA ali; o que ela digitar não passa por você."

# ── Remote input (person -> page) ─────────────────────────────────────────────

type
  ScreenInput* = object
    kind*:   string  ## "mouse" | "key"
    action*: string  ## mouse: move/down/up; key: down/up
    x*, y*:  float
    key*:    string

proc parseScreenInput*(raw: string): Result[ScreenInput, string] =
  ## One input event from the person's browser, as strict JSON. Anything
  ## off-shape is refused by name; the text itself never reaches a log.
  let node = try:
    parseJson(raw)
  except CatchableError:
    return err("entrada da tela em formato inválido")
  if node.kind != JObject:
    return err("entrada da tela em formato inválido")
  var inp = ScreenInput(kind: node{"kind"}.getStr(""),
                        action: node{"action"}.getStr(""),
                        key: node{"key"}.getStr(""))
  inp.x = node{"x"}.getFloat(0)
  inp.y = node{"y"}.getFloat(0)
  case inp.kind
  of "mouse":
    if inp.action notin ["move", "down", "up"]:
      return err("ação de mouse desconhecida: " & inp.action)
    if inp.x < 0 or inp.y < 0:
      return err("coordenada de mouse inválida")
  of "key":
    if inp.action notin ["down", "up"]:
      return err("ação de tecla desconhecida: " & inp.action)
    if inp.key.len == 0:
      return err("tecla faltando")
  else:
    return err("tipo de entrada da tela desconhecido: " & inp.kind)
  ok(inp)

func virtualKeyCode(key: string): int =
  ## The common special keys; characters ride on `text` instead.
  case key
  of "Enter": 13
  of "Backspace": 8
  of "Tab": 9
  of "Escape": 27
  of "Delete": 46
  of "ArrowLeft": 37
  of "ArrowUp": 38
  of "ArrowRight": 39
  of "ArrowDown": 40
  else: 0

proc cdpInput*(inp: ScreenInput): tuple[cdpMethod: string, params: JsonNode] =
  ## The CDP command (method, params) for one remote-input event.
  if inp.kind == "mouse":
    let cdpType = case inp.action
      of "down": "mousePressed"
      of "up": "mouseReleased"
      else: "mouseMoved"
    return ("Input.dispatchMouseEvent", %*{
      "type": cdpType, "x": inp.x, "y": inp.y, "button": "left",
      "clickCount": (if inp.action == "down": 1 else: 0)})
  ## Texto só no keyDown: no keyUp ele não digita nada e, em algumas
  ## páginas, o caractere repetido entra duas vezes.
  let text = if inp.action != "up" and inp.key.len == 1: inp.key else: ""
  ("Input.dispatchKeyEvent", %*{
    "type": (if inp.action == "up": "keyUp" else: "keyDown"),
    "key": inp.key, "text": text,
    "windowsVirtualKeyCode": virtualKeyCode(inp.key)})
