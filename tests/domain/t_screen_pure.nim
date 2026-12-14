## E29.2/C7: a tela do captcha/2FA. O link é de uso único, dura 15 minutos
## e aceita uma sessão só — depois do primeiro claim, só o cookie dessa
## sessão enxerga a tela; frames e entrada nunca entram no histórico.

import std/[json, strutils, tables, unittest]
import donkey/core/pipeops
import donkey/domain/screen_pure

proc runTests*() =
  suite "screen link sessions (E29.2)":
    test "the first claim binds the session cookie; a second visitor is refused":
      var sessions = newScreenSessions()
      let created = createScreenSession(sessions, "tok123", "u1",
                                        "https://loja.example", nowMs = 1_000)
      check created.expiresMs == 1_000 + ScreenTtlMs
      check ScreenTtlMs == 15 * 60 * 1000

      let first = claimScreen(sessions, "tok123", presentedCookie = "",
                              bindCookie = "sessao-A", nowMs = 2_000)
      check first.isOk
      check first.get().userId == "u1"

      ## Quem abre o mesmo link depois (sem o cookie) não entra.
      let second = claimScreen(sessions, "tok123", presentedCookie = "",
                               bindCookie = "sessao-B", nowMs = 3_000)
      check second.isErr
      let stranger = claimScreen(sessions, "tok123", presentedCookie = "outro",
                                 bindCookie = "sessao-B", nowMs = 3_000)
      check stranger.isErr

      ## A própria sessão segue trabalhando com o cookie dela.
      let again = claimScreen(sessions, "tok123", presentedCookie = "sessao-A",
                              bindCookie = "sessao-A", nowMs = 4_000)
      check again.isOk

    test "expired, unknown and revoked links are all refused":
      var sessions = newScreenSessions()
      discard createScreenSession(sessions, "tok123", "u1", "https://x.example",
                                  nowMs = 0)
      check claimScreen(sessions, "tok123", "", "c1",
                        nowMs = ScreenTtlMs + 1).isErr
      check claimScreen(sessions, "inexistente", "", "c1", nowMs = 1).isErr

      discard createScreenSession(sessions, "tok456", "u1", "https://x.example",
                                  nowMs = 0)
      revokeScreen(sessions, "tok456")
      check claimScreen(sessions, "tok456", "", "c1", nowMs = 1).isErr

    test "a new screen for the same person revokes the previous link":
      var sessions = newScreenSessions()
      discard createScreenSession(sessions, "tok-old", "u1", "https://x.example",
                                  nowMs = 0)
      discard createScreenSession(sessions, "tok-new", "u1", "https://x.example",
                                  nowMs = 1)
      check claimScreen(sessions, "tok-old", "", "c1", nowMs = 2).isErr
      check claimScreen(sessions, "tok-new", "", "c1", nowMs = 2).isOk
      ## E a de outra pessoa não é tocada.
      discard createScreenSession(sessions, "tok-other", "u2", "https://y.example",
                                  nowMs = 3)
      check screenFor(sessions, "tok-other", "c9", nowMs = 4).isErr  # unclaimed: frame shows nothing

    test "frame/input access needs the bound cookie and a live link":
      var sessions = newScreenSessions()
      discard createScreenSession(sessions, "tok123", "u1", "https://x.example",
                                  nowMs = 0)
      check screenFor(sessions, "tok123", "qualquer", nowMs = 1).isErr
      discard claimScreen(sessions, "tok123", "", "sessao-A", nowMs = 1)
      check screenFor(sessions, "tok123", "sessao-A", nowMs = 2).isOk
      check screenFor(sessions, "tok123", "sessao-B", nowMs = 2).isErr
      check screenFor(sessions, "tok123", "sessao-A",
                      nowMs = ScreenTtlMs + 1).isErr

  suite "screen input → CDP (E29.2)":
    test "mouse events map to Input.dispatchMouseEvent":
      let inp = parseScreenInput("""{"kind":"mouse","action":"down","x":10,"y":20}""")
      check inp.isOk
      let (cdpMethod, params) = cdpInput(inp.get())
      check cdpMethod == "Input.dispatchMouseEvent"
      check params{"type"}.getStr() == "mousePressed"
      check params{"x"}.getFloat() == 10
      check params{"y"}.getFloat() == 20

      let up = parseScreenInput("""{"kind":"mouse","action":"up","x":1,"y":2}""").get()
      check cdpInput(up).params{"type"}.getStr() == "mouseReleased"
      let mv = parseScreenInput("""{"kind":"mouse","action":"move","x":1,"y":2}""").get()
      check cdpInput(mv).params{"type"}.getStr() == "mouseMoved"

    test "keys map to Input.dispatchKeyEvent, characters carry text":
      let ch = parseScreenInput("""{"kind":"key","action":"down","key":"a"}""").get()
      let (cdpMethod, params) = cdpInput(ch)
      check cdpMethod == "Input.dispatchKeyEvent"
      check params{"type"}.getStr() == "keyDown"
      check params{"key"}.getStr() == "a"
      check params{"text"}.getStr() == "a"

      ## No keyUp o texto some: repetir o caractere no up duplicaria a digitação.
      let up = parseScreenInput("""{"kind":"key","action":"up","key":"a"}""").get()
      check cdpInput(up).params{"type"}.getStr() == "keyUp"
      check cdpInput(up).params{"text"}.getStr() == ""

      let enter = parseScreenInput("""{"kind":"key","action":"down","key":"Enter"}""").get()
      check cdpInput(enter).params{"windowsVirtualKeyCode"}.getInt() == 13
      check cdpInput(enter).params{"text"}.getStr() == ""

    test "garbage input is refused by name":
      check parseScreenInput("não é json").isErr
      check parseScreenInput("""{"kind":"mouse"}""").isErr
      check parseScreenInput("""{"kind":"key","action":"down"}""").isErr
      check parseScreenInput("""{"kind":"outra","action":"down"}""").isErr

when isMainModule:
  runTests()
