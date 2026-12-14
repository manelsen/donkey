## The captcha/2FA screen at runtime (E29.2/C7): mints the one-use link,
## serves the person's minimal page, frames and input, and ends the
## session. Frames travel person-browser <-> daemon <-> browser executor;
## neither frames nor typed input ever become a tool result or enter the
## conversation history. The rules live in domain/screen_pure; this is
## the stateful shell (sessions table, token minting, HTTP-shaped calls).

import std/[base64, strutils, sysrand, times]
import chronos
import ../core/pipeops
import ../domain/screen_pure

const ScreenCookieName* = "donkey_screen"

type
  ScreenBackend* = object
    ## The person's browser, reached through the executor (daemon loop).
    frame*: proc(userId: string): Future[Result[string, string]]
        {.gcsafe, raises: [CatchableError].}
      ## Latest screencast frame, base64 jpeg ("" when none arrived yet).
    input*: proc(userId, payloadJson: string): Future[Result[void, string]]
        {.gcsafe, raises: [CatchableError].}
    stop*: proc(userId: string): Future[Result[void, string]]
        {.gcsafe, raises: [CatchableError].}

  ScreenResponse* = object
    status*:      int
    contentType*: string
    body*:        string
    setCookie*:   string  ## full Set-Cookie value, "" when none

  ScreenService* = ref object
    sessions: ScreenSessions
    backend:  ScreenBackend
    baseUrl:  string
    newToken: proc(): string {.gcsafe, raises: [CatchableError].}
    nowMs:    proc(): int64 {.gcsafe, raises: [CatchableError].}
    enabled*: bool

proc randomScreenToken(): string {.gcsafe, raises: [CatchableError].} =
  ## 32 bytes from the OS, hex: the link token and the session cookie.
  var bytes: array[32, byte]
  if not urandom(bytes):
    return ""
  result = newString(bytes.len * 2)
  for i, b in bytes:
    let hx = "0123456789abcdef"
    result[i * 2] = hx[int(b) shr 4]
    result[i * 2 + 1] = hx[int(b) and 0xF]

proc wallNowMs(): int64 {.gcsafe, raises: [CatchableError].} =
  int64(epochTime() * 1000)

proc newScreenService*(backend: ScreenBackend; baseUrl: string;
                       newToken: proc(): string {.gcsafe, raises: [CatchableError].} = nil;
                       nowMs: proc(): int64 {.gcsafe, raises: [CatchableError].} = nil;
                       enabled = true): ScreenService =
  ScreenService(sessions: newScreenSessions(), backend: backend,
                baseUrl: baseUrl.strip().strip(leading = false, trailing = true, chars = {'/'}),
                newToken: (if newToken != nil: newToken else: randomScreenToken),
                nowMs: (if nowMs != nil: nowMs else: wallNowMs),
                enabled: enabled)

proc createLink*(svc: ScreenService; userId, origin: string):
    Result[string, string] =
  ## Mints a fresh one-use link for the person (previous one revoked).
  if not svc.enabled:
    return err("a tela do navegador não está configurada nesta instância")
  let token = svc.newToken()
  ## Token é credencial de URL: charset de URL, sem exceção — um token
  ## gerado fora do hex padrão nunca vira link torto nem HTML torto.
  if token.len < 16 or not token.allCharsInSet({'a'..'z', 'A'..'Z', '0'..'9', '-', '_'}):
    return err("não consegui gerar um link de tela seguro")
  discard createScreenSession(svc.sessions, token, userId, origin, svc.nowMs())
  ok(svc.baseUrl & "/screen/" & token)

proc createLinkFn*(svc: ScreenService): ScreenLinkFn {.gcsafe.} =
  ## The adapter-side face (`browser_screen`): sync, no backend call —
  ## the screencast start happens in the executor that owns the browser.
  result = proc(userId, origin: string): Result[string, string]
      {.gcsafe.} =
    try:
      svc.createLink(userId, origin)
    except CatchableError as e:
      err("link de tela indisponível: " & e.msg)

const ScreenPageHtml* = """<!doctype html>
<meta charset="utf-8">
<title>Tela do Donkey</title>
<style>body{font-family:sans-serif;margin:1rem}img{max-width:100%;border:1px solid #888}</style>
<p>Sua tela no navegador do Donkey — resolva o captcha ou o código aqui:</p>
<img id="f" alt="tela do navegador">
<p><button id="close">Terminar</button></p>
<script>
const here = location.pathname, img = document.getElementById('f');
async function tick(){
  try{
    const r = await fetch(here + '/frame.jpg');
    if(r.status == 200){ const b = await r.blob(); img.src = URL.createObjectURL(b); }
    else if(r.status == 403){ document.body.innerHTML = 'A tela expirou ou foi encerrada.'; return; }
  }catch(e){}
  setTimeout(tick, 400);
}
tick();
function send(o){ fetch(here + '/input', {method:'POST', headers:{'Content-Type':'application/json'}, body:JSON.stringify(o)}).catch(()=>{}); }
function pos(e){
  const r = img.getBoundingClientRect();
  const sx = img.naturalWidth / Math.max(r.width, 1), sy = img.naturalHeight / Math.max(r.height, 1);
  return {x: Math.round((e.clientX - r.left) * sx), y: Math.round((e.clientY - r.top) * sy)};
}
img.addEventListener('pointermove', e=>{ const p = pos(e); send({kind:'mouse', action:'move', x:p.x, y:p.y}); });
img.addEventListener('pointerdown', e=>{ const p = pos(e); send({kind:'mouse', action:'down', x:p.x, y:p.y}); });
img.addEventListener('pointerup', e=>{ const p = pos(e); send({kind:'mouse', action:'up', x:p.x, y:p.y}); });
document.addEventListener('keydown', e=>{ send({kind:'key', action:'down', key:e.key}); if(['Backspace','Tab',' '].includes(e.key)) e.preventDefault(); });
document.addEventListener('keyup', e=>{ send({kind:'key', action:'up', key:e.key}); });
document.getElementById('close').onclick = async()=>{
  await fetch(here + '/close', {method:'POST'});
  document.body.innerHTML = 'Tela encerrada. Volte à conversa com o Donkey.';
};
</script>
"""

func textResponse(status: int; body: string): ScreenResponse =
  ScreenResponse(status: status, contentType: "text/plain; charset=utf-8", body: body)

proc handle*(svc: ScreenService; httpMethod, path, cookie, body: string):
    Future[ScreenResponse] {.async: (raises: [CatchableError]).} =
  ## One HTTP-shaped request on the screen routes. The socket side
  ## (adapters/http/screen_server) is a thin reader/writer around this.
  let cleanPath = path.split('?')[0]
  let parts = cleanPath.strip(leading = true, trailing = true, chars = {'/'}).split('/')
  ## O segmento "screen" pode vir sob um prefixo (base pública com path,
  ## ex.: túnel em https://host/donkey/screen/…): procura-se ele, em vez
  ## de exigir a raiz. A página busca frame/input por path relativo ao
  ## seu próprio URL, pelo mesmo motivo.
  var screenIdx = -1
  for i, part in parts:
    if part == "screen":
      screenIdx = i
      break
  if screenIdx < 0 or screenIdx + 1 >= parts.len or parts[screenIdx + 1].len == 0:
    return textResponse(404, "não encontrado")
  let token = parts[screenIdx + 1]
  let rest = if screenIdx + 2 < parts.len: parts[screenIdx + 2] else: ""
  let now = svc.nowMs()
  let verb = httpMethod.strip().toUpperAscii

  if verb == "GET" and rest.len == 0:
    ## Opening the page claims the link (one session, bound by cookie).
    var bindCookie = ""
    var presented = cookie
    if presented.len == 0:
      bindCookie = svc.newToken()
      presented = bindCookie
    let claimed = claimScreen(svc.sessions, token, presentedCookie = cookie,
                              bindCookie = bindCookie, nowMs = now)
    if claimed.isErr:
      return textResponse(403, claimed.error)
    var resp = ScreenResponse(status: 200,
                              contentType: "text/html; charset=utf-8",
                              body: ScreenPageHtml)
    if bindCookie.len > 0:
      ## Path=/ (não /screen/<token>): com base pública com prefixo, o
      ## navegador não mandaria o cookie de volta. O valor é aleatório
      ## por sessão — escopo de path aqui não compra segurança.
      resp.setCookie = ScreenCookieName & "=" & bindCookie &
        "; HttpOnly; Path=/; Max-Age=900; SameSite=Strict"
    return resp

  if verb == "GET" and rest == "frame.jpg":
    let session = screenFor(svc.sessions, token, cookie, now)
    if session.isErr:
      return textResponse(403, session.error)
    if svc.backend.frame == nil:
      return textResponse(502, "tela indisponível")
    let framed = await svc.backend.frame(session.get().userId)
    if framed.isErr or framed.get().len == 0:
      return ScreenResponse(status: 204, contentType: "image/jpeg")
    let decoded = try:
      decode(framed.get())
    except CatchableError:
      return textResponse(502, "frame inválido")
    return ScreenResponse(status: 200, contentType: "image/jpeg", body: decoded)

  if verb == "POST" and rest == "input":
    let session = screenFor(svc.sessions, token, cookie, now)
    if session.isErr:
      return textResponse(403, session.error)
    if svc.backend.input == nil:
      return textResponse(502, "tela indisponível")
    let sent = await svc.backend.input(session.get().userId, body)
    if sent.isErr:
      return textResponse(502, sent.error)
    return textResponse(200, "ok")

  if verb == "POST" and rest == "close":
    let session = screenFor(svc.sessions, token, cookie, now)
    if session.isErr:
      return textResponse(403, session.error)
    revokeScreen(svc.sessions, token)
    if svc.backend.stop != nil:
      discard await svc.backend.stop(session.get().userId)
    return textResponse(200, "ok")

  textResponse(404, "não encontrado")
