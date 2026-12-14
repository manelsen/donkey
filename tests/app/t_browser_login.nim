## E29.1/C6 + browser_fill_login: a fábrica que o runtime do navegador usa
## para ler o login da pessoa no cofre. A senha sai daqui para o executor
## (CDP) e para mais ninguém: erro nenhum a ecoa (C-I3).

import std/[strutils, tables, unittest]
import donkey/core/pipeops
import donkey/core/types
import donkey/app/browser_login
import donkey/app/github_token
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
      ok(newSeq[string]()))

proc runTests*() =
  suite "browser login factory (E29.1)":
    test "reads the login stored for the origin, for that person":
      let store = newTable[string, string]()
      store[]["BROWSER_LOGIN:https://loja.example"] =
        """{"origin":"https://loja.example","user":"alice","password":"s3nh4"}"""
      let loginFor = browserLoginFactory(fakeVault(store))("u1")
      let got = loginFor("https://loja.example")
      check got.isOk
      check got.get().user == "alice"
      check got.get().password == "s3nh4"

    test "no login stored names the origin, never a password":
      let store = newTable[string, string]()
      let loginFor = browserLoginFactory(fakeVault(store))("u1")
      let got = loginFor("https://loja.example")
      check got.isErr
      check "https://loja.example" in got.error

    test "a corrupt stored login is refused without echoing it":
      let store = newTable[string, string]()
      store[]["BROWSER_LOGIN:https://loja.example"] = "lixo-secreto"
      let loginFor = browserLoginFactory(fakeVault(store))("u1")
      let got = loginFor("https://loja.example")
      check got.isErr
      check "lixo-secreto" notin got.error

when isMainModule:
  runTests()
