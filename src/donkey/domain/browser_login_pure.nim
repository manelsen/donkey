## Browser logins in the person's vault (E29.1/C6): `/senha <origem>
## <usuário> <senha>` (text only — voice never sets a password, its
## transcript crosses an external provider), stored per origin in the
## person's encrypted vault, and filled in the browser by code so the
## password never reaches the model, the transcript or a log (C-I3).

import std/[json, strutils]
import ../core/pipeops
import ./browser_gate_pure

type
  BrowserLogin* = object
    origin*:   string  ## scheme://host[:port]
    user*:     string
    password*: string

  BrowserLoginFn* = proc(origin: string): Result[BrowserLogin, string]
      {.gcsafe, raises: [].}
    ## browser_fill_login: the login stored for an origin. Built per person
    ## by the app factory; the password leaves with it to the executor only.

  BrowserLoginFactory* = proc(userId: string): BrowserLoginFn
      {.gcsafe, raises: [].}
    ## Monta o leitor de login de uma pessoa (app/browser_login).

const
  LoginSecretPrefix* = "BROWSER_LOGIN:"

func loginSecretName*(origin: string): string =
  LoginSecretPrefix & origin

func parseLoginInput*(body: string; fromVoice = false): Result[BrowserLogin, string] =
  ## `/senha <origem> <usuário> <senha>`: the password is the rest of the
  ## line (it may contain spaces). Errors are named, never echoing the
  ## password.
  if fromVoice:
    return err("Senha não entra por voz: a transcrição passa por um " &
               "fornecedor externo. Mande o comando por texto, em mensagem direta.")
  let words = body.strip.splitWhitespace(maxsplit = 2)
  if words.len < 3:
    return err("Uso (em mensagem direta, por texto): `/senha <origem> <usuário> <senha>` " &
               "— ex.: `/senha https://loja.example alice minhasenha`.")
  let origin = originOf(words[0])
  if origin.len == 0:
    return err("A origem precisa ser http(s): ex.: `https://loja.example`.")
  if words[1].len == 0 or words[2].len == 0:
    return err("Faltou o usuário ou a senha.")
  ok(BrowserLogin(origin: origin, user: words[1], password: words[2]))

func encodeLogin*(login: BrowserLogin): string =
  ## O valor guardado no cofre: JSON com origem, usuário e senha.
  $(%*{"origin": login.origin, "user": login.user,
       "password": login.password})

proc decodeLogin*(raw: string): Result[BrowserLogin, string] =
  if raw.strip.len == 0:
    return err("senha não configurada")
  let node = try:
    parseJson(raw)
  except CatchableError:
    return err("senha guardada em formato inválido")
  let login = BrowserLogin(
    origin: node{"origin"}.getStr(""),
    user: node{"user"}.getStr(""),
    password: node{"password"}.getStr(""))
  if login.origin.len == 0 or login.password.len == 0:
    return err("senha guardada incompleta")
  ok(login)

func fillOrigin*(currentUrl, requested: string): Result[string, string] =
  ## The origin a fill may use: the current page's, always. A requested
  ## origin is accepted only when it IS the current page's origin — a
  ## login stored for one origin is never typed into another (the page
  ## the model is steering the browser on is not the credential's home).
  let current = originOf(currentUrl)
  if current.len == 0:
    return err("no page loaded - browser_navigate first")
  if requested.strip.len == 0:
    return ok(current)
  let wanted = originOf(requested)
  if wanted.len == 0:
    return err("origin must be http(s): " & requested.strip)
  if wanted != current:
    return err("requested origin " & wanted &
               " does not match the current page origin " & current)
  ok(current)

func loginStoredReply*(login: BrowserLogin): string =
  ## A resposta ao comando: diz onde e para quem, NUNCA a senha.
  "Senha guardada para " & login.origin & " (usuário " & login.user &
    "). O preenchimento acontece no navegador, sem passar pelo modelo. " &
    "Para apagar: `/senha esquecer " & login.origin & "`."

func fillLoginReply*(login: BrowserLogin): string =
  ## O resultado da ferramenta: diz o que foi preenchido, NUNCA a senha.
  "Login preenchido em " & login.origin & " (usuário " & login.user &
    "). Nada foi enviado: submeter continua pedindo autorização ao portão."

func loginUsage*(): string =
  "Uso: `/senha <origem> <usuário> <senha>` (texto, em mensagem direta), " &
  "`/senha listar` ou `/senha esquecer <origem>`."
