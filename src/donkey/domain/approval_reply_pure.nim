## approval_reply_pure — reconhecer a resposta da pessoa (E20.1, A1/A2/A7).
##
## Um texto que é SÓ um sim ou SÓ um não decide (com um pendente; com
## vários, o número decide). Qualquer outra palavra — inclusive "ok" e
## "isso", que muitas vezes querem dizer "entendi" — não é resposta: a
## mensagem segue para a agente e o pedido continua pendente. Puro:
## nenhum I/O, nenhum relógio.

import std/strutils

const
  YesWords* = ["sim", "s", "pode", "aprovo", "yes", "y"]
  NoWords* = ["não", "nao", "n", "recuso", "cancela", "no"]

type
  ApprovalReplyKind* = enum
    arkNone
    arkYes
    arkNo

  ApprovalReply* = object
    kind*:   ApprovalReplyKind
    number*: int    ## 0 = sem número (A2: com vários pendentes, exige)
    always*: bool   ## "sim sempre" (A7)
    hours*:  int    ## 0 = sem prazo nomeado; 1 ou 24 ("sim 1 hora")

func parsePositiveInt(word: string): int =
  ## Inteiro > 0 de um token só de dígitos; 0 quando não é.
  if word.len == 0: return 0
  for c in word:
    if c notin '0'..'9': return 0
  try:
    let value = parseInt(word)
    if value > 0: value else: 0
  except ValueError:
    0

func parseApprovalReply*(text: string): ApprovalReply =
  ## A decisão A1/A2/A7 sobre um texto: caixa e pontuação finais ignoradas;
  ## qualquer palavra além do sim/não (e seu número/prazo) anula.
  var cleaned = text.strip
  for (upper, lower) in [("Ã", "ã"), ("Á", "á"), ("É", "é"), ("Í", "í"),
                         ("Ó", "ó"), ("Ú", "ú"), ("Ç", "ç")]:
    cleaned = cleaned.replace(upper, lower)
  cleaned = cleaned.toLowerAscii
  while cleaned.len > 0 and cleaned[^1] in {'.', '!', '?', ',', ';', ':'}:
    cleaned.setLen(cleaned.len - 1)
    cleaned = cleaned.strip
  let words = cleaned.splitWhitespace
  if words.len == 0:
    return ApprovalReply(kind: arkNone)
  let first = words[0]
  let kind =
    if first in YesWords: arkYes
    elif first in NoWords: arkNo
    else: arkNone
  if kind == arkNone:
    return ApprovalReply(kind: arkNone)
  result = ApprovalReply(kind: kind)
  case words.len
  of 1:
    discard
  of 2:
    if words[1] == "sempre" and kind == arkYes:
      result.always = true
    elif words[1] == "1h" and kind == arkYes:
      result.hours = 1
    elif words[1] == "24h" and kind == arkYes:
      result.hours = 24
    else:
      let n = parsePositiveInt(words[1])
      if n == 0:
        return ApprovalReply(kind: arkNone)
      result.number = n
  of 3:
    if kind == arkYes and words[2] in ["hora", "horas"]:
      case words[1]
      of "1": result.hours = 1
      of "24": result.hours = 24
      else: return ApprovalReply(kind: arkNone)
    else:
      return ApprovalReply(kind: arkNone)
  else:
    return ApprovalReply(kind: arkNone)
