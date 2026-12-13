## audio_pure.nim — wire helpers for speech-to-text and text-to-speech.
##
## The transcription endpoint takes a multipart upload; the speech endpoint
## takes JSON and returns audio bytes. Both shapes are built here so the tool
## layer is only transport and file I/O.

import std/[json, math, os, strutils]
import ../../core/pipeops

const
  MaxTranscriptionBytes* = 25 * 1024 * 1024
    ## OpenAI-compatible transcription endpoints reject larger uploads.
  SpeechFormats* = ["mp3", "opus", "wav", "aac", "flac"]
  SpeechWordsPerSecond* = 2.5
    ## Rough speaking rate used for the voice/audio `duration` field.

func audioMimeType*(path: string): string =
  ## MIME type from the file extension; "" when the extension is not audio the
  ## transcription endpoints accept.
  case splitFile(path).ext.toLowerAscii()
  of ".mp3":          "audio/mpeg"
  of ".ogg", ".opus": "audio/ogg"
  of ".wav":          "audio/wav"
  of ".m4a":          "audio/mp4"
  of ".webm":         "audio/webm"
  of ".flac":         "audio/flac"
  else:               ""

func speechExtension*(format: string): Result[string, string] =
  ## Normalised audio format for the speech endpoint and the file extension.
  let value = format.strip.toLowerAscii()
  if value in SpeechFormats:
    ok(value)
  else:
    err("unsupported speech format: " & format)

const
  Ones = ["zero", "um", "dois", "três", "quatro", "cinco", "seis", "sete", "oito", "nove",
          "dez", "onze", "doze", "treze", "quatorze", "quinze", "dezesseis", "dezessete",
          "dezoito", "dezenove"]
  Tens = ["", "", "vinte", "trinta", "quarenta", "cinquenta", "sessenta", "setenta",
          "oitenta", "noventa"]
  Hundreds = ["", "cento", "duzentos", "trezentos", "quatrocentos", "quinhentos",
              "seiscentos", "setecentos", "oitocentos", "novecentos"]

func underThousandWords*(n: int): string =
  ## Português por extenso para 0..999 (o miolo de `speechText`).
  if n < 20:
    return Ones[n]
  if n < 100:
    return Tens[n div 10] &
      (if n mod 10 > 0: " e " & Ones[n mod 10] else: "")
  if n == 100:
    return "cem"
  Hundreds[n div 100] &
    (if n mod 100 > 0: " e " & underThousandWords(n mod 100) else: "")

func numberWords*(n: int64): string =
  ## Inteiro por extenso (0..999_999_999; fora disso, dígitos de um em um).
  if n < 0 or n >= 1_000_000_000:
    result = ""
    for c in $n:
      if c in '0'..'9':
        if result.len > 0: result.add ' '
        result.add Ones[int(c) - int('0')]
      elif c == '-':
        result = "menos " & result
    return
  if n < 1000:
    return underThousandWords(int(n))
  if n < 1_000_000:
    let thousands = int(n div 1000)
    let rest = int(n mod 1000)
    let head = if thousands == 1: "mil" else: underThousandWords(thousands) & " mil"
    return head & (if rest > 0:
                     if rest < 100: " e " & underThousandWords(rest)
                     else: " " & underThousandWords(rest)
                   else: "")
  let millions = int(n div 1_000_000)
  let rest = int(n mod 1_000_000)
  let head = if millions == 1: "um milhão"
             else: underThousandWords(millions) & " milhões"
  head & (if rest > 0:
             if rest < 1000: " e " & numberWords(int64(rest))
             else: " " & numberWords(int64(rest))
           else: "")

func decodeUtf8(s: string; at: int): (int32, int) =
  ## Codepoint e tamanho do rune em `at` (replacement em byte inválido).
  let b0 = int(uint8(s[at]))
  if b0 < 0x80: return (int32(b0), 1)
  if b0 in 0xC2 .. 0xDF and at + 1 < s.len:
    return (int32(((b0 and 0x1F) shl 6) or (int(uint8(s[at + 1])) and 0x3F)), 2)
  if b0 in 0xE0 .. 0xEF and at + 2 < s.len:
    return (int32(((b0 and 0x0F) shl 12) or
                  ((int(uint8(s[at + 1])) and 0x3F) shl 6) or
                  (int(uint8(s[at + 2])) and 0x3F)), 3)
  if b0 in 0xF0 .. 0xF4 and at + 3 < s.len:
    return (int32(((b0 and 0x07) shl 18) or
                  ((int(uint8(s[at + 1])) and 0x3F) shl 12) or
                  ((int(uint8(s[at + 2])) and 0x3F) shl 6) or
                  (int(uint8(s[at + 3])) and 0x3F)), 4)
  (int32(0xFFFD), 1)

func isEmojiRune(cp: int32): bool =
  cp >= 0x1F000 or (cp >= 0x2600 and cp <= 0x27BF) or cp == 0x200D or
    (cp >= 0xFE00 and cp <= 0xFE0F)

func speechText*(text: string): string =
  ## O texto como se fala (E19.2): sem marcação, sem emoji, números por
  ## extenso. Markdown some (links ficam pelo texto visível), cercas de
  ## código perdem só as cercas, e espaços colapsam.
  var cleaned = ""
  var i = 0
  let src = text
  while i < src.len:
    let c = src[i]
    if c == '[':
      let closeText = src.find(']', i)
      if closeText > i and closeText + 1 < src.len and src[closeText + 1] == '(':
        let closeParen = src.find(')', closeText + 2)
        if closeParen > closeText:
          cleaned.add src[i + 1 ..< closeText]
          i = closeParen + 1
          continue
      cleaned.add c
      inc i
    elif c == '!' and i + 1 < src.len and src[i + 1] == '[':
      let closeText = src.find(']', i + 2)
      if closeText > i:
        cleaned.add src[i + 2 ..< closeText]
        i = closeText + 1
        continue
      cleaned.add c
      inc i
    elif c in {'*', '`'}:
      inc i   ## marcação some; o conteúdo fica
    elif c == '<':
      let close = src.find('>', i)
      if close > i:
        i = close + 1
      else:
        cleaned.add c
        inc i
    elif c in '0'..'9':
      # token numérico: dígitos com separadores internos, terminando em dígito
      var j = i
      while j < src.len and (src[j] in '0'..'9' or src[j] in {'.', ','}):
        inc j
      var token = src[i ..< j]
      while token.len > 0 and token[^1] notin '0'..'9':
        token.setLen(token.len - 1)
        dec j
      # pt-BR: '.' separa milhar, ',' é a vírgula decimal; sem vírgula,
      # '.' com grupos de 3 é milhar, senão é ponto decimal.
      if ',' in token:
        let parts = token.split(',')
        let intPart = parseInt(parts[0].replace(".", ""))
        var frac = ""
        for p in parts[1 .. ^1]: frac.add p
        cleaned.add numberWords(int64(intPart)) & " vírgula " &
          (if frac.len > 0: numberWords(parseInt(frac)) else: "zero")
      elif token.count('.') > 1 or (token.count('.') == 1 and
          token.len - token.find('.') - 1 == 3 and token.find('.') <= 3):
        cleaned.add numberWords(int64(parseInt(token.replace(".", ""))))
      elif '.' in token:
        let parts = token.split('.')
        cleaned.add numberWords(int64(parseInt(parts[0]))) & " vírgula " &
          numberWords(int64(parseInt(parts[1])))
      else:
        cleaned.add numberWords(int64(parseInt(token)))
      i = j
    elif c == '#':
      inc i   ## marcador de título some; o texto fica
    elif c < '\x80':
      cleaned.add c
      inc i
    else:
      # rune UTF-8: decodifica o codepoint para descartar emoji
      let (cp, size) = decodeUtf8(src, i)
      if cp >= 0 and not isEmojiRune(cp):
        cleaned.add src[i ..< i + size]
      i += size
  # linhas de lista e citação viram linhas simples; espaços colapsam
  var lines: seq[string]
  for line in cleaned.splitLines():
    var l = line.strip
    while l.startsWith("> "):
      l = l[2 .. ^1].strip
    if l.startsWith("- ") or l.startsWith("* "):
      l = l[2 .. ^1].strip
    if l.len > 0:
      lines.add l.splitWhitespace().join(" ")
  lines.join(" ")

func estimateSpeechSeconds*(text: string): int =
  ## Spoken duration of `text` at the approximate reading rate, never below
  ## one second. Used for the `duration` field of voice/audio messages.
  let words = text.splitWhitespace().len
  if words == 0:
    return 1
  max(1, int(ceil(words.float / SpeechWordsPerSecond)))

proc buildMultipartBody*(boundary, fileField, fileName, mimeType, data: string;
                         fields: seq[(string, string)] = @[]): string =
  ## Multipart/form-data body. Fields first, then the file; CRLF framing as
  ## required by the endpoint. The payload is copied byte for byte.
  for (name, value) in fields:
    result.add("--" & boundary & "\r\n")
    result.add("Content-Disposition: form-data; name=\"" & name & "\"\r\n\r\n")
    result.add(value & "\r\n")
  result.add("--" & boundary & "\r\n")
  result.add("Content-Disposition: form-data; name=\"" & fileField &
             "\"; filename=\"" & fileName & "\"\r\n")
  result.add("Content-Type: " & mimeType & "\r\n\r\n")
  result.add(data)
  result.add("\r\n--" & boundary & "--\r\n")

proc parseTranscript*(raw: string): Result[string, string] =
  ## `{"text": "..."}` on success; an `error.message` object becomes the error.
  let node = try:
    parseJson(raw)
  except CatchableError:
    return err("transcription response is not valid JSON")
  if node.kind == JObject:
    let errorNode = node.getOrDefault("error")
    if not errorNode.isNil:
      let message =
        if errorNode.kind == JObject: errorNode.getOrDefault("message").getStr("")
        elif errorNode.kind == JString: errorNode.getStr("")
        else: ""
      return err(if message.len > 0: message else: "transcription failed")
  let text = node.getOrDefault("text").getStr("").strip
  if text.len == 0:
    return err("transcription response has no text")
  ok(text)

func buildSpeechPayload*(model, text, voice, format: string): string =
  ## OpenAI-compatible `/audio/speech` body. `format` is already normalised by
  ## `speechExtension`.
  $(%* {
    "model": model,
    "input": text,
    "voice": voice,
    "response_format": format,
  })
