## Ajustes de alocador que a unit instalada precisa carregar.
##
## Contrato: o daemon roda com muitas threads (8 workers HTTP, cada um com o
## seu laço Chronos) e o glibc cria uma arena por thread — o heap residente
## infla e nunca devolve as páginas ao kernel. Medido nesta instalação: ~124
## MiB de heap tocado num daemon ocioso, com o pico em ~198 MiB. As variáveis
## abaixo limitam as arenas e devolvem as páginas livres.
##
## Os dois caminhos de instalação geram a unit de formas diferentes — o
## `donkey service install` em código e o `deploy/install.sh` a partir do
## template — então o teste cobre os dois e falha se eles divergirem.

import std/[os, strutils, unittest]

import donkey/app/service_handler

const Root = currentSourcePath().parentDir.parentDir.parentDir
const Template = Root / "deploy" / "app.service.template"

const AllocatorKeys = ["MALLOC_ARENA_MAX=2", "MALLOC_TRIM_THRESHOLD_=131072"]

proc serviceSection(content: string): string =
  ## Só a seção `[Service]`: uma chave `Environment=` em `[Unit]` ou
  ## `[Install]` seria ignorada pelo systemd.
  let head = content.find("[Service]")
  doAssert head >= 0, "unit sem seção [Service]"
  let tail = content.find("[Install]", head)
  content[head ..< (if tail >= 0: tail else: content.len)]

proc environmentKeys(section: string): seq[string] =
  ## As chaves de `Environment=` da seção, na forma `K=V`.
  for line in section.splitLines:
    let trimmed = line.strip
    if not trimmed.startsWith("Environment="):
      continue
    var value = trimmed["Environment=".len .. ^1].strip
    if value.len >= 2 and value[0] == '"' and value[^1] == '"':
      value = value[1 ..< value.len - 1]
    result.add value

proc runTests*() =
  suite "unit do serviço: ajustes de alocador":
    test "buildServiceFileContent limita as arenas do glibc":
      let keys = environmentKeys(serviceSection(buildServiceFileContent("/x/donkey")))
      check "MALLOC_ARENA_MAX=2" in keys

    test "buildServiceFileContent devolve as páginas livres ao kernel":
      let keys = environmentKeys(serviceSection(buildServiceFileContent("/x/donkey")))
      check "MALLOC_TRIM_THRESHOLD_=131072" in keys

    test "o template do deploy carrega as mesmas chaves":
      ## Drift guard: `deploy/install.sh` renderiza este arquivo em vez de
      ## chamar o gerador em código.
      let section = serviceSection(readFile(Template))
      let keys = environmentKeys(section)
      for key in AllocatorKeys:
        check key in keys

    test "as chaves de alocador não quebram o resto da unit":
      let content = buildServiceFileContent("/x/donkey")
      check content.contains("Type=simple")
      check content.contains("ExecStart=/x/donkey start")
      check content.contains("Restart=on-failure")
      check content.contains("WantedBy=default.target")

when isMainModule:
  runTests()
