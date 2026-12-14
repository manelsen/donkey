## `/senha` — logins do navegador no cofre da pessoa (E29.1/C6).
##
## Texto, mensagem direta: em grupo a senha já teria sido vista; por voz a
## transcrição passa por um fornecedor externo — os dois casos recusam com
## explicação, sem ecoar valor nenhum. A resposta ao comando nunca contém a
## senha (C-I3).

import std/[strutils]
import ../core/pipeops
import ../core/types
import ../domain/browser_login_pure
import ../domain/browser_gate_pure
import ./github_token

proc senhaCommand*(secrets: PersonSecretsPort; userId: UserId; value: string;
                   privateChat: bool; fromVoice = false): Result[string, string] =
  ## `/senha <origem> <usuário> <senha>`, `/senha listar`, `/senha esquecer <origem>`.
  if fromVoice:
    return err("Senha não entra por voz: a transcrição passa por um fornecedor " &
               "externo. Mande `/senha` por texto, em mensagem direta comigo.")
  let body = value.strip
  if body.len == 0 or body.toLowerAscii in ["listar", "lista", "list"]:
    if secrets.list == nil:
      return err("Cofre pessoal indisponível nesta instância.")
    let names = ? secrets.list(userId)
    var logins: seq[string]
    for name in names:
      if name.startsWith(LoginSecretPrefix):
        logins.add "- " & name[LoginSecretPrefix.len .. ^1]
    if logins.len == 0:
      return ok("Nenhuma senha guardada. " & loginUsage())
    return ok("Senhas guardadas (só as origens):\n" & logins.join("\n") &
              "\n\nPara apagar: `/senha esquecer <origem>`.")
  let words = body.splitWhitespace(maxsplit = 1)
  if words[0].toLowerAscii in ["esquecer", "remover", "apagar"]:
    if words.len < 2:
      return err("Diga a origem: `/senha esquecer https://loja.example`.")
    ## Com maxsplit=1, `words[1]` traz o resto da linha; só o primeiro
    ## token é a origem (PR-Agent no #375).
    let rest = words[1].splitWhitespace
    let origin = if rest.len > 0: originOf(rest[0]) else: ""
    if origin.len == 0:
      return err("A origem precisa ser http(s).")
    ? secrets.remove(userId, loginSecretName(origin))
    return ok("Senha de " & origin & " apagada do seu cofre.")
  if not privateChat:
    return err("Por segurança, senha só em mensagem direta comigo. Como ela pode ter " &
               "aparecido nesta conversa, troque-a no site.")
  let login = ? parseLoginInput(body)
  ? secrets.set(userId, loginSecretName(login.origin), encodeLogin(login))
  ok(loginStoredReply(login))
