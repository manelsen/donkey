import std/[algorithm, strutils, tables, unittest]
import donkey/core/pipeops
import donkey/core/types
import donkey/app/github_token
import donkey/app/secret_command

proc fakeSecrets(): PersonSecretsPort =
  var store = newTable[string, string]()
  PersonSecretsPort(
    get: proc(userId: UserId; name: string): Result[string, string] {.gcsafe, raises: [].} =
      ok(store.getOrDefault($userId & ":" & name, "")),
    set: proc(userId: UserId; name, value: string): Result[void, string] {.gcsafe, raises: [].} =
      store[$userId & ":" & name] = value
      ok(),
    remove: proc(userId: UserId; name: string): Result[void, string] {.gcsafe, raises: [].} =
      store.del($userId & ":" & name)
      ok(),
    list: proc(userId: UserId): Result[seq[string], string] {.gcsafe, raises: [].} =
      let prefix = $userId & ":"
      var names: seq[string]
      for k in store.keys:
        if k.startsWith(prefix):
          names.add(k[prefix.len .. ^1])
      names.sort()
      ok(names))

proc runTests*() =
  suite "/secret — personal encrypted vault command":

    test "lists empty vault and stored names without exposing values":
      let s = fakeSecrets()
      check "vazio" in secretCommand(s, UserId("ana"), "", privateChat = true).get
      check secretCommand(s, UserId("ana"), "set REDDIT_TOKEN super-secret-val", privateChat = true).isOk
      let listed = secretCommand(s, UserId("ana"), "list", privateChat = true).get
      check "REDDIT_TOKEN" in listed
      check "super-secret-val" notin listed

    test "set requires private chat and warns when used in a group":
      let s = fakeSecrets()
      let r = secretCommand(s, UserId("ana"), "set MY_KEY super-secret-val", privateChat = false)
      check r.isErr
      check "revogue" in r.error
      check s.get(UserId("ana"), "MY_KEY").get == ""

    test "set validates secret name and stores value silently":
      let s = fakeSecrets()
      check secretCommand(s, UserId("ana"), "set 123BAD val", privateChat = true).isErr
      check secretCommand(s, UserId("ana"), "set BAD-NAME val", privateChat = true).isErr
      let okRes = secretCommand(s, UserId("ana"), "set MY_API_KEY value123", privateChat = true)
      check okRes.isOk
      check "MY_API_KEY" in okRes.get
      check "value123" notin okRes.get
      check s.get(UserId("ana"), "MY_API_KEY").get == "value123"

    test "remove deletes stored secret":
      let s = fakeSecrets()
      discard secretCommand(s, UserId("ana"), "set MY_KEY value123", privateChat = true)
      check secretCommand(s, UserId("ana"), "remove MY_KEY", privateChat = false).isOk
      check s.get(UserId("ana"), "MY_KEY").get == ""

when isMainModule:
  runTests()
