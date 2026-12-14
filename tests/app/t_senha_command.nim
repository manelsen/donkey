## E29.1/C6: `/senha` guarda o login no cofre da pessoa; o preenchimento no
## navegador acontece no código. A senha nunca aparece na resposta, no
## histórico nem no resultado de ferramenta.

import std/[sequtils, strutils, tables, unittest]
import donkey/core/pipeops
import donkey/core/types
import donkey/app/github_token
import donkey/app/senha_command
import donkey/domain/browser_login_pure

proc fakeVault(store: ref Table[string, string]): PersonSecretsPort =
  PersonSecretsPort(
    get: proc(userId: UserId; name: string): Result[string, string]
        {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        ok(store[].getOrDefault(name, "")),
    set: proc(userId: UserId; name, value: string): Result[void, string]
        {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        store[][name] = value
      ok(),
    remove: proc(userId: UserId; name: string): Result[void, string]
        {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        store[].del(name)
      ok(),
    list: proc(userId: UserId): Result[seq[string], string]
        {.gcsafe, raises: [].} =
      {.cast(gcsafe).}:
        ok(toSeq(store[].keys)))

proc runTests*() =
  suite "senha command (E29.1)":
    test "stores per origin, replies without the password, then erases":
      let store = newTable[string, string]()
      let vault = fakeVault(store)
      let stored = senhaCommand(vault, UserId("u1"),
                                "https://loja.example alice minha-senha",
                                privateChat = true)
      check stored.isOk
      check "minha-senha" notin stored.get()
      check "loja.example" in stored.get()
      let kept = store[]["BROWSER_LOGIN:https://loja.example"]
      check "minha-senha" in kept              ## no cofre, cifrado pelo adapter
      let decoded = decodeLogin(kept).get()
      check decoded.user == "alice"

      let listed = senhaCommand(vault, UserId("u1"), "", privateChat = true)
      check "https://loja.example" in listed.get()
      check "minha-senha" notin listed.get()

      let erased = senhaCommand(vault, UserId("u1"),
                                "esquecer https://loja.example",
                                privateChat = true)
      check erased.isOk
      check "BROWSER_LOGIN:https://loja.example" notin store[]

    test "esquecer takes only the origin, even with trailing words":
      let store = newTable[string, string]()
      store[]["BROWSER_LOGIN:https://loja.example"] =
        """{"origin":"https://loja.example","user":"a","password":"b"}"""
      let vault = fakeVault(store)
      check senhaCommand(vault, UserId("u1"),
                         "esquecer https://loja.example por favor",
                         privateChat = false).isOk
      check store[].len == 0

    test "a group never accepts a password; voice never either":
      let store = newTable[string, string]()
      let vault = fakeVault(store)
      let group = senhaCommand(vault, UserId("u1"),
                               "https://loja.example alice x", privateChat = false)
      check group.isErr
      check "direta" in group.error
      check store[].len == 0

      let voice = senhaCommand(vault, UserId("u1"),
                               "https://loja.example alice x",
                               privateChat = true, fromVoice = true)
      check voice.isErr
      check "voz" in voice.error
      check store[].len == 0

    test "usage errors name the shape without echoing the password":
      let store = newTable[string, string]()
      let vault = fakeVault(store)
      let bad = senhaCommand(vault, UserId("u1"), "https://loja.example alice",
                             privateChat = true)
      check bad.isErr
      check "/senha" in bad.error

when isMainModule:
  runTests()
