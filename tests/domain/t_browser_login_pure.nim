## E29.1/C6: a senha entra por comando de texto (nunca por voz), fica no
## cofre da pessoa e o preenchimento no navegador não a mostra a ninguém:
## nem ao modelo, nem ao histórico, nem ao registro.

import std/[json, strutils, unittest]
import donkey/core/pipeops
import donkey/domain/browser_login_pure

proc runTests*() =
  suite "browser login vault (E29.1)":
    test "parse: origem, usuário e senha; a senha vem por último":
      let ok = parseLoginInput("https://loja.example alice s3nh4 com espaco")
      check ok.isOk
      check ok.get().origin == "https://loja.example"
      check ok.get().user == "alice"
      check ok.get().password == "s3nh4 com espaco"

    test "an origin must be http(s) and is normalized to the origin":
      let normalized = parseLoginInput("https://loja.example/pagar alice x")
      check normalized.isOk
      check normalized.get().origin == "https://loja.example"
      check parseLoginInput("ftp://x.example alice x").isErr
      check parseLoginInput("loja.example alice x").isErr
      check parseLoginInput("https://loja.example alice").isErr
      check parseLoginInput("").isErr

    test "voice never sets a password (the transcript reaches a provider)":
      let refused = parseLoginInput("https://loja.example alice x", fromVoice = true)
      check refused.isErr
      check "texto" in refused.error or "text" in refused.error.toLowerAscii

    test "the secret name is per origin and stable":
      check loginSecretName("https://loja.example") ==
        "BROWSER_LOGIN:https://loja.example"
      check loginSecretName("https://loja.example") !=
        loginSecretName("https://outra.example")

    test "encode/decode round trip; decode of garbage is refused":
      let login = BrowserLogin(origin: "https://loja.example", user: "alice",
                               password: "p@ss|word")
      let encoded = encodeLogin(login)
      let decoded = decodeLogin(encoded)
      check decoded.isOk
      check decoded.get().user == "alice"
      check decoded.get().password == "p@ss|word"
      check decodeLogin("não é json").isErr
      check decodeLogin("").isErr

    test "fill origin: the current page wins; a named origin must match it":
      let current = "https://loja.example/pagar?total=10"
      check fillOrigin(current, "").get() == "https://loja.example"
      check fillOrigin(current, "https://loja.example/entrar").get() ==
        "https://loja.example"
      ## Outra origem nunca recebe o login guardado (anti-phishing).
      check fillOrigin(current, "https://outra.example").isErr
      check fillOrigin(current, "ftp://loja.example").isErr
      check fillOrigin("", "").isErr
      check fillOrigin("about:blank", "").isErr

    test "the filled reply names origin and user, never the password":
      let login = BrowserLogin(origin: "https://loja.example", user: "alice",
                               password: "segredo-do-mundo")
      let reply = fillLoginReply(login)
      check "segredo-do-mundo" notin reply
      check "https://loja.example" in reply
      check "alice" in reply

    test "the reply never contains the password":
      let login = BrowserLogin(origin: "https://loja.example", user: "alice",
                               password: "segredo-do-mundo")
      let reply = loginStoredReply(login)
      check "segredo-do-mundo" notin reply
      check "loja.example" in reply
      check "alice" in reply

when isMainModule:
  runTests()
