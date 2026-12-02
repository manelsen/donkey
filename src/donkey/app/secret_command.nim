## secret_command — chat interface to each person's encrypted personal vault.
##
## `/secret` (or `/secret list`) lists secret names only (never values).
## `/secret set <NAME> <VALUE>` stores an encrypted secret in the person's own
## vault; accepted only in a private chat (in a group the secret has already
## been exposed, so the user is told to revoke/rotate it).
## `/secret remove <NAME>` removes a stored secret by name.
##
## Handled locally in `command_dispatch`: never reaches the session, LLM,
## transcript, or long-term memory.

import std/strutils
import ../core/pipeops
import ../core/types
import ../core/security/secret_names
import ./github_token

const SecretUsage =
  "Uso: `/secret` (listar nomes), `/secret set <NOME> <VALOR>` " &
  "(em mensagem direta), `/secret remove <NOME>`."

proc secretCommand*(secrets: PersonSecretsPort; userId: UserId; value: string;
                    privateChat: bool): Result[string, string] =
  let words = value.strip.splitWhitespace(maxsplit = 2)
  if words.len == 0 or words[0].toLowerAscii in ["list", "listar", "ls"]:
    if secrets.list == nil:
      return err("Listagem do cofre pessoal indisponível nesta instância.")
    let names = ? secrets.list(userId)
    if names.len == 0:
      return ok("Seu cofre pessoal está vazio. Em mensagem direta, guarde um segredo com: " &
                "`/secret set <NOME> <VALOR>`.")
    return ok("Segredos no seu cofre (apenas nomes):\n- " & names.join("\n- ") &
              "\n\nPara apagar: `/secret remove <NOME>`.")

  case words[0].toLowerAscii
  of "set", "guardar", "salvar":
    if not privateChat:
      return err("Por segurança, só aceito segredos em mensagem direta comigo. Como ele " &
                 "apareceu nesta conversa, revogue ou troque esse segredo imediatamente.")
    if words.len < 3:
      return err("Uso: `/secret set <NOME> <VALOR>` (em mensagem direta).")
    let name = words[1].strip
    let secretVal = words[2].strip
    if not isValidSecretName(name):
      return err("Nome inválido: '" & name & "'. Use letras, dígitos e '_' (sem começar com dígito).")
    if secretVal.len == 0:
      return err("O valor do segredo não pode ser vazio.")
    if secrets.set == nil:
      return err("Cofre pessoal indisponível nesta instância.")
    ? secrets.set(userId, name, secretVal)
    ok("Segredo `" & name & "` guardado, cifrado, só para você. Apague daqui a mensagem em que " &
       "você o mandou: ela continua no histórico do aplicativo.")
  of "remove", "rm", "apagar", "esquecer", "delete":
    if words.len < 2:
      return err("Uso: `/secret remove <NOME>`.")
    let name = words[1].strip
    if not isValidSecretName(name):
      return err("Nome inválido: '" & name & "'.")
    if secrets.remove == nil:
      return err("Cofre pessoal indisponível nesta instância.")
    ? secrets.remove(userId, name)
    ok("Segredo `" & name & "` apagado do seu cofre.")
  else:
    err(SecretUsage)
