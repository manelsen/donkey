## browser_fill_login's vault reader (E29.1/C6): builds, per person, the
## function the browser executor calls to fetch the login stored for an
## origin. The password travels from the person's encrypted vault to the
## executor (CDP) and nowhere else — no reply, error or log here carries
## it (C-I3; the corrupt-entry tests pin that).

import ../core/pipeops
import ../core/types
import ../domain/browser_login_pure
import ./github_token

proc browserLoginFactory*(secrets: PersonSecretsPort): BrowserLoginFactory {.gcsafe, raises: [].} =
  ## A fábrica que o runtime do navegador usa para montar o leitor de
  ## login de cada pessoa. O cofre é capturado já montado (nada de
  ## threadvar lido da thread do navegador).
  result = proc(userId: string): BrowserLoginFn {.gcsafe, raises: [].} =
    proc(origin: string): Result[BrowserLogin, string] {.gcsafe, raises: [].} =
      if secrets.get == nil:
        return err("cofre pessoal indisponível nesta instância")
      let raw = ? secrets.get(UserId(userId), loginSecretName(origin))
      if raw.len == 0:
        return err("nenhuma senha guardada para " & origin &
                   "; a pessoa guarda com `/senha <origem> <usuário> <senha>` " &
                   "em mensagem direta")
      decodeLogin(raw)
