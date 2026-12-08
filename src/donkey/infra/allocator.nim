## Devolver ao kernel as páginas que o alocador já liberou.
##
## O glibc mantém um heap por thread — uma arena para cada worker HTTP, e cada
## worker tem o seu laço Chronos. As páginas que ficam livres não voltam ao
## sistema: medido em produção, ~124 MiB de heap tocado num daemon ocioso e
## pico de ~198 MiB. `malloc_trim(0)` faz o processo voltar ao tamanho do
## conjunto vivo.
##
## O mesmo fonte também é compilado contra a musl (a imagem Docker), que não
## tem `malloc_trim`. Uma referência **fraca** resolve para 0 lá — a chamada
## devolve 0 em vez de quebrar o link — e no glibc continua sendo
## `malloc_trim@GLIBC_2.2.5`, abaixo do piso de 2.28 que o CI verifica.
## `dlsym` daria conta, mas exigiria `GLIBC_2.34`.

when defined(posix):
  {.emit: """
  #include <stddef.h>

  extern int malloc_trim(size_t) __attribute__((weak));

  int donkey_malloc_trim(size_t pad) {
    if (!malloc_trim) {
      return 0;
    }
    return malloc_trim(pad);
  }
  """.}

  proc cDonkeyMallocTrim(pad: csize_t): cint {.
      importc: "donkey_malloc_trim", gcsafe, raises: [].}

proc trimHeap*(): bool {.gcsafe, raises: [].} =
  ## `true` quando alguma página voltou para o sistema. Silencioso (`false`)
  ## quando o alocador não oferece `malloc_trim`.
  when defined(posix):
    cDonkeyMallocTrim(csize_t(0)) != 0
  else:
    false
