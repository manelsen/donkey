## E28.1/C5: o portão do navegador — o que muda estado pede autorização.
## Puro: decide a partir do método e da origem, e escreve a linha do
## registro (C-I6: o que a pessoa ouve vem do registro, não do relato).

import std/[strutils, unittest]
import donkey/domain/browser_gate_pure

proc runTests*() =
  suite "browser gate decisions (E28.1)":
    test "safe methods pass; state-changing ones ask":
      check gateDecision("GET", "https://loja.example/carrinho") == gdAllow
      check gateDecision("head", "https://loja.example/") == gdAllow
      check gateDecision("OPTIONS", "https://loja.example/") == gdAllow
      for verb in ["POST", "PUT", "PATCH", "DELETE"]:
        check gateDecision(verb, "https://loja.example/pagar") == gdAsk

    test "the standing key is the origin, per scheme and host":
      check gateKey("https://loja.example/pagar?x=1") == "browser:https://loja.example"
      check gateKey("https://loja.example:8443/a") == "browser:https://loja.example:8443"
      check gateKey("http://loja.example/a") == "browser:http://loja.example"
      ## Origem diferente = chave diferente (autorizar uma não autoriza outra).
      check gateKey("https://outra.example/") != gateKey("https://loja.example/")
      check gateKey("não-é-url").len == 0

    test "userinfo never leaks into the key or the log":
      ## Uma senha com `/` é inválida na RFC e vem percent-encodada
      ## (%2F); com ela a autoridade é lida certo e a credencial sai.
      check originOf("https://user:pa%2Fss@host.example/path") ==
        "https://host.example"
      check gateKey("https://user:pa%2Fss@host.example/path") ==
        "browser:https://host.example"
      check "pa%2Fss" notin gateKey("https://user:pa%2Fss@host.example/p")
      let line = gateLogLine(1, "alice", "POST",
                             "https://user:segredo@host.example/a",
                             goBlocked, "sem autorização")
      check "segredo" notin line
      check "host.example" in line
      ## E a porta entra na origem (autorizar :443 não vale para :8443).
      check originOf("https://host.example:8443/x") == "https://host.example:8443"

    test "safe-method requests never need a key":
      check gateKey("https://loja.example/") != ""
      check gateDecision("GET", "https://loja.example/") == gdAllow

    test "the gate log line names the real destination (A-I2)":
      let line = gateLogLine(nowMs = 1_700_000_000_000,
                             userId = "alice",
                             verb = "POST",
                             url = "https://loja.example/pagar?cartao=1234",
                             outcome = goBlocked, reason = "sem autorização")
      check "POST" in line
      check "https://loja.example" in line
      check "blocked" in line
      check "alice" in line
      ## A query string (que pode carregar dados) não vai para o registro.
      check "cartao=1234" notin line
      check line.endsWith("\n") == false

    test "the same line shape for allowed and asked outcomes":
      let asked = gateLogLine(1, "b", "POST", "https://x.example/a", goAsked, "3h")
      let allowed = gateLogLine(1, "b", "PUT", "https://x.example/a", goAllowed, "sempre")
      check "asked" in asked
      check "allowed" in allowed
      check asked.count("|") == allowed.count("|")

when isMainModule:
  runTests()
