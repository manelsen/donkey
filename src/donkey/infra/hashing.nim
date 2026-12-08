## SHA-256 em hexadecimal, minúsculo.
##
## Vive em `infra` porque é primitiva (o domínio decide a forma do que é
## assinado; aqui só se calcula o digest).

import std/strutils
import nimcrypto

proc sha256Hex*(data: string): string {.gcsafe, raises: [].} =
  var ctx: sha256
  ctx.init()
  ctx.update(data)
  let digest = ctx.finish()
  for b in digest.data:
    result.add(b.toHex(2).toLowerAscii())
