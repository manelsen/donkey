## E29.2/C7: o serviço da tela — cria o link, serve a página/frames/entrada
## da pessoa e encerra a sessão. Frame e o que ela digita ficam entre ela
## e o navegador: nunca viram resultado de ferramenta nem histórico.

import std/[base64, sequtils, strutils, unittest]
import chronos
import donkey/core/pipeops
import donkey/app/screen_service
import donkey/domain/screen_pure

proc fakeBackend(): tuple[backend: ScreenBackend, frames: ref seq[string],
                            inputs: ref seq[string], stops: ref int] =
  let frames = new seq[string]
  let inputs = new seq[string]
  let stops = new int
  result.backend = ScreenBackend(
    frame: proc(userId: string): Future[Result[string, string]] {.async.} =
      {.cast(gcsafe).}:
        if frames[].len == 0: return ok("")
        return ok(frames[][0]),
    input: proc(userId, payloadJson: string): Future[Result[void, string]] {.async.} =
      {.cast(gcsafe).}:
        inputs[].add userId & "|" & payloadJson
      return ok(),
    stop: proc(userId: string): Future[Result[void, string]] {.async.} =
      {.cast(gcsafe).}:
        inc stops[]
      return ok())
  result.frames = frames
  result.inputs = inputs
  result.stops = stops

proc deterministicTokens(values: seq[string]): tuple[gen: proc(): string {.gcsafe, raises: [CatchableError].},
                                                    used: ref int] =
  ## Tokens em sequência: 1º o do link, 2º o cookie da sessão, e assim por diante.
  let used = new int
  result.used = used
  let vals = values
  result.gen = proc(): string {.gcsafe, raises: [CatchableError].} =
    {.cast(gcsafe).}:
      let v = vals[used[] mod vals.len]
      inc used[]
      v

proc runTests*() =
  suite "screen service (E29.2)":
    test "link opens, page claims once, frames and input flow to her browser":
      let (backend, frames, inputs, _) = fakeBackend()
      frames[].add encode("fake-jpeg-frames")
      let (gen, _) = deterministicTokens(@["tokenlinkA123456789", "cookievalA123456789", "tokenlinkB123456789", "cookievalB123456789"])
      let svc = newScreenService(backend = backend, baseUrl = "https://tela.example",
                                 newToken = gen, nowMs = proc(): int64 {.gcsafe, raises: [CatchableError].} = 5_000)
      let link = svc.createLink("u1", "https://loja.example")
      check link.isOk
      check link.get() == "https://tela.example/screen/tokenlinkA123456789"

      ## A página: reclama o link e liga o cookie da sessão dela.
      let page = waitFor svc.handle("GET", "/screen/tokenlinkA123456789", "", "")
      check page.status == 200
      check page.contentType.startsWith("text/html")
      check "frame.jpg" in page.body
      check "cookievalA123456789" in page.setCookie

      ## Outro visitante, sem o cookie, é recusado já na página.
      let stranger = waitFor svc.handle("GET", "/screen/tokenlinkA123456789", "", "")
      check stranger.status == 403

      ## O frame chega como jpeg para a tela dela — e só para ela.
      let frame = waitFor svc.handle("GET", "/screen/tokenlinkA123456789/frame.jpg",
                                     "cookievalA123456789", "")
      check frame.status == 200
      check frame.contentType == "image/jpeg"
      check frame.body == "fake-jpeg-frames"
      check (waitFor svc.handle("GET", "/screen/tokenlinkA123456789/frame.jpg", "", "")).status == 403
      check (waitFor svc.handle("GET", "/screen/tokenlinkA123456789/frame.jpg",
                                "cookie-errado", "")).status == 403

      ## A entrada dela vai ao navegador dela, com o userId certo.
      let sent = waitFor svc.handle("POST", "/screen/tokenlinkA123456789/input", "cookievalA123456789",
                                    """{"kind":"key","action":"down","key":"5"}""")
      check sent.status == 200
      check inputs[].len == 1
      check inputs[][0].startsWith("u1|")

    test "routes work under a public-base path prefix (tunnel with path)":
      let (backend, frames, _, _) = fakeBackend()
      frames[].add encode("jpeg-under-prefix")
      let (gen, _) = deterministicTokens(@["tokenlinkA123456789", "cookievalA123456789"])
      let svc = newScreenService(backend = backend, baseUrl = "https://host.example/donkey",
                                 newToken = gen, nowMs = proc(): int64 {.gcsafe, raises: [CatchableError].} = 0)
      check svc.createLink("u1", "https://loja.example").get() ==
        "https://host.example/donkey/screen/tokenlinkA123456789"
      let page = waitFor svc.handle("GET", "/donkey/screen/tokenlinkA123456789", "", "")
      check page.status == 200
      let framed = waitFor svc.handle("GET", "/donkey/screen/tokenlinkA123456789/frame.jpg",
                                      "cookievalA123456789", "")
      check framed.status == 200
      check framed.body == "jpeg-under-prefix"

    test "a token outside the URL charset never becomes a link":
      let (backend, _, _, _) = fakeBackend()
      let svc = newScreenService(backend = backend, baseUrl = "http://h",
                                 newToken = proc(): string {.gcsafe, raises: [CatchableError].} = "tok com espaco/e<barra>",
                                 nowMs = proc(): int64 {.gcsafe, raises: [CatchableError].} = 0)
      check svc.createLink("u1", "https://loja.example").isErr

    test "closing the page revokes the link and stops the screencast":
      let (backend, _, _, stops) = fakeBackend()
      let (gen, _) = deterministicTokens(@["tokenlinkA123456789", "cookievalA123456789"])
      let svc = newScreenService(backend = backend, baseUrl = "http://127.0.0.1:9312",
                                 newToken = gen, nowMs = proc(): int64 {.gcsafe, raises: [CatchableError].} = 0)
      discard svc.createLink("u1", "https://loja.example")
      discard waitFor svc.handle("GET", "/screen/tokenlinkA123456789", "", "")
      let closed = waitFor svc.handle("POST", "/screen/tokenlinkA123456789/close", "cookievalA123456789", "")
      check closed.status == 200
      check stops[] == 1
      check (waitFor svc.handle("GET", "/screen/tokenlinkA123456789/frame.jpg",
                                "cookievalA123456789", "")).status == 403

    test "a screen that never opens a browser is refused cleanly":
      let (backend, _, _, _) = fakeBackend()
      let (gen, _) = deterministicTokens(@["tokenlinkX123456789"])
      var now = 0'i64
      let svc = newScreenService(backend = backend, baseUrl = "http://h",
                                 newToken = gen,
                                 nowMs = proc(): int64 {.gcsafe, raises: [CatchableError].} = now)
      check (waitFor svc.handle("GET", "/screen/nada", "", "")).status == 403
      discard svc.createLink("u1", "https://loja.example")
      now = ScreenTtlMs + 1
      check (waitFor svc.handle("GET", "/screen/tokenlinkX123456789", "", "")).status == 403

when isMainModule:
  runTests()
