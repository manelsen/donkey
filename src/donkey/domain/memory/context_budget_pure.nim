## Orçamento do contexto de memória que entra no prompt.
##
## O grafo guarda cada memória inteira; o prompt não pode. Sem teto em bytes,
## o `memoryMd` cresce com o uso — nesta instalação, 101 memórias somavam
## 220 KB (~55 mil tokens) num único turno. O teto por número de nós não
## resolve: um nó sozinho pode ser maior que o orçamento inteiro.

import std/strutils

const MemoryContextSeparator* = "\n\n"

func cutAtRuneBoundary*(text: string; maxBytes: int): string =
  ## Prefixo de `text` com no máximo `maxBytes`, sem partir um rune UTF-8:
  ## recua enquanto o byte final for de continuação (`10xxxxxx`).
  if maxBytes <= 0:
    return ""
  if text.len <= maxBytes:
    return text
  var cut = maxBytes
  while cut > 0 and (ord(text[cut]) and 0xC0) == 0x80:
    dec cut
  text[0 ..< cut]

func fitMemoryContext*(contents: seq[string]; maxBytes: int): string =
  ## As memórias na ordem recebida, até `maxBytes`. A que não cabe inteira é
  ## truncada (nunca no meio de um rune) e encerra o contexto: o resto não
  ## caberia de qualquer forma.
  if maxBytes <= 0:
    return ""
  var parts: seq[string] = @[]
  var used = 0
  for content in contents:
    let item = content.strip()
    if item.len == 0:
      continue
    let sep = if parts.len > 0: MemoryContextSeparator.len else: 0
    if used + sep + item.len <= maxBytes:
      parts.add item
      used += sep + item.len
      continue
    let room = maxBytes - used - sep
    if room > 0:
      let cut = cutAtRuneBoundary(item, room)
      if cut.len > 0:
        parts.add cut
    break
  parts.join(MemoryContextSeparator)
