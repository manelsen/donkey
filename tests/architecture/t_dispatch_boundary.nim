## E26.2/C-I5: o runtime de containers só é executado pelo despachante.
## Este teste varre o source e recusa quem monta argv de `docker`/`podman`
## fora dos lugares permitidos (o próprio despachante, os construtores
## puros que ele usa e as sondas de presença do operador).

import std/[os, strutils, unittest]

const
  Allowed = [
    "src/donkey/adapters/tools/dispatch_server.nim",   ## executa o runtime
    "src/donkey/domain/dispatch_pure.nim",             ## monta os argv
    "src/donkey/domain/tools/code_pure.nim",           ## construtor do sandbox
    "src/donkey/app/sandbox.nim",                      ## plano do `bash` (caminho direto de dev)
    "src/donkey/infra/sandbox/code_runner.nim",        ## caminho direto de dev
    "src/donkey/adapters/tools/browser.nim",           ## caminho direto de dev (E25.1)
    "src/donkey/app/doctor.nim",                       ## sonda de presença
    "src/donkey/app/setup_wizard.nim",                 ## sonda de presença
    "src/donkey/adapters/process/process_adapter.nim", ## executor genérico
    "src/donkey/config/types.nim",                     ## defaults/nomes
    "src/donkey/config/loader.nim",                    ## parsing do modo
    "src/donkey/app/tools/code_tools.nim",             ## config do execute_code
    "src/donkey/core/diagnostics.nim",                 ## formatação de diagnóstico
    "src/donkey/adapters/tools/browser_executor.nim",  ## default do runtime (repassado)
    "src/donkey/app/orchestrator.nim",                 ## default do parâmetro (repassado)
    "src/donkey/app/service_handler.nim",              ## comentário de configuração
    "src/donkey/bootstrap/wiring.nim",                 ## default do runtime repassado ao executor (E26.2; porta de 236b10b9)
  ]

proc sourceFiles(root: string): seq[string] =
  for path in walkDirRec(root):
    if path.endsWith(".nim"):
      result.add path

proc runTests*() =
  suite "dispatch boundary (E26.2)":
    test "only the dispatcher (and the documented dev paths) runs containers":
      var offenders: seq[string]
      for path in sourceFiles("src/donkey"):
        let normalized = path.replace('\\', '/')
        if normalized in Allowed:
          continue
        let text = readFile(normalized)
        for needle in ["\"docker\"", "\"podman\"", "'docker'", "'podman'"]:
          if needle in text:
            offenders.add normalized & " mentions " & needle
            break
      check offenders.len == 0

when isMainModule:
  runTests()
