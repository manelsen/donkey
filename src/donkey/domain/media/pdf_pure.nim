## pdf_pure — extração local de texto de PDF (E18.3, M4).
##
## Escopo honesto: streams de conteúdo com texto em operadores Tj/TJ/'/"
## (literal ou hex), FlateDecode via zippy ou sem compressão. Não é um
## leitor de PDF completo: fonte sem ToUnicode, texto como curvas e
## streams cifrados ficam de fora — sem camada de texto extraível o
## resultado é erro nomeado (o turno mantém a nota; o leitor com visão
## do E18.4 é quem lê escaneado). Puro: nenhum I/O.

import std/strutils
import zippy
import zippy/common
import ../../core/pipeops

const MaxExtractedChars* = 200_000

func pdfPageCount*(data: string): int =
  ## Contagem de `/Type /Page` (nunca `/Pages`): páginas declaradas.
  var i = 0
  while true:
    let at = data.find("/Page", i)
    if at < 0: return result
    if at + 5 >= data.len or data[at + 5] != 's':
      inc result
    i = at + 5

func parseLiteral(s: string; at: int): (string, int) =
  ## String literal PDF `( ... )` a partir de `at`: escapes, octal e
  ## parênteses aninhados. Devolve (texto, posição após o `)`).
  var depth = 1
  var i = at + 1
  var outText = ""
  while i < s.len and depth > 0:
    let c = s[i]
    if c == '\\' and i + 1 < s.len:
      let n = s[i + 1]
      case n
      of 'n': outText.add '\n'; i += 2
      of 'r': outText.add '\r'; i += 2
      of 't': outText.add '\t'; i += 2
      of 'b': outText.add '\b'; i += 2
      of 'f': outText.add '\f'; i += 2
      of '(', ')', '\\':
        outText.add n; i += 2
      of '\r':
        i += 2
        if i < s.len and s[i] == '\n': inc i
      of '\n':
        i += 2
      of '0'..'7':
        var value = int(n) - int('0')
        var digits = 1
        while digits < 3 and i + 1 + digits < s.len and
              s[i + 1 + digits] in '0'..'7':
          value = value * 8 + (int(s[i + 1 + digits]) - int('0'))
          inc digits
        outText.add char(value mod 256)
        i += 1 + digits
      else:
        outText.add n; i += 2
    elif c == '(': 
      inc depth
      outText.add c
      inc i
    elif c == ')':
      dec depth
      if depth > 0: outText.add c
      inc i
    else:
      outText.add c
      inc i
  (outText, i)

func parseHex(bare: string): string =
  ## Hex string `<...>` já sem os colchetes: bytes; FEFF vira UTF-16BE.
  var bytes: seq[byte]
  var nibble = -1
  for c in bare:
    if c in {' ', '\t', '\r', '\n'}: continue
    let v = case c
            of '0'..'9': int(c) - int('0')
            of 'a'..'f': int(c) - int('a') + 10
            of 'A'..'F': int(c) - int('A') + 10
            else: -1
    if v < 0: continue
    if nibble < 0:
      nibble = v
    else:
      bytes.add byte(nibble * 16 + v)
      nibble = -1
  if nibble >= 0:
    bytes.add byte(nibble * 16)
  if bytes.len >= 2 and bytes[0] == 0xFE and bytes[1] == 0xFF:
    var i = 2
    while i + 1 < bytes.len:
      let cp = int(bytes[i]) * 256 + int(bytes[i + 1])
      if cp < 0x80:
        result.add char(cp)
      elif cp <= 0x7FF:
        result.add char(0xC0 or (cp shr 6))
        result.add char(0x80 or (cp and 0x3F))
      else:
        result.add char(0xE0 or (cp shr 12))
        result.add char(0x80 or ((cp shr 6) and 0x3F))
        result.add char(0x80 or (cp and 0x3F))
      i += 2
  else:
    for b in bytes:
      result.add char(b)

func operatorAfter(s: string; at: int): string =
  ## O operador logo após o operando (espaços ignorados): "Tj", "TJ", "'", "\"".
  var i = at
  while i < s.len and s[i] in {' ', '\t', '\r', '\n'}:
    inc i
  if i >= s.len: return ""
  if s[i] in {'\'', '\"'}:
    return $s[i]
  var op = ""
  while i < s.len and s[i] notin {' ', '\t', '\r', '\n', '[', ']', '<', '>', '/', '%'}:
    op.add s[i]
    inc i
  op

func contentText(content: string): string =
  ## Texto dos operadores de exibição de um stream de conteúdo.
  var i = 0
  while i < content.len:
    let c = content[i]
    if c == '(':
      let (value, after) = parseLiteral(content, i)
      let op = operatorAfter(content, after)
      if op in ["Tj", "'", "\""]:
        result.add value
        if op != "Tj": result.add '\n'
      i = after
    elif c == '[':
      # TJ: array de strings/números — junta, com espaço onde o kerning é grande.
      var line = ""
      var j = i + 1
      var number = ""
      proc flushNumber() =
        if number.len > 0:
          if parseInt(number) < -250:
            line.add ' '
          number = ""
      while j < content.len and content[j] != ']':
        if content[j] == '(':
          flushNumber()
          let (value, after) = parseLiteral(content, j)
          line.add value
          j = after
        elif content[j] == '<' and j + 1 < content.len and content[j + 1] != '<':
          flushNumber()
          let close = content.find('>', j)
          if close < 0: break
          line.add parseHex(content[j + 1 ..< close])
          j = close + 1
        elif content[j] in {'-', '0'..'9'}:
          number.add content[j]
          inc j
        else:
          inc j
      if operatorAfter(content, j + 1) == "TJ":
        result.add line
      i = j + 1
    elif c == '<' and i + 1 < content.len and content[i + 1] != '<':
      let close = content.find('>', i)
      if close < 0: break
      let op = operatorAfter(content, close + 1)
      if op in ["Tj", "'", "\""]:
        result.add parseHex(content[i + 1 ..< close])
        if op != "Tj": result.add '\n'
      i = close + 1
    elif c == 'T' and i + 1 < content.len and content[i + 1] == '*':
      result.add '\n'
      i += 2
    else:
      inc i

proc extractPdfText*(data: string): Result[string, string] =
  ## O texto das páginas, linha por operador. Streams FlateDecode são
  ## inflados (zippy); os demais são lidos crus. Sem texto extraível,
  ## `err("no extractable text layer")` — escaneado é para o E18.4.
  if not data.startsWith("%PDF-"):
    return err("not a PDF document")
  var textParts: seq[string]
  var searchFrom = 0
  while true:
    let streamAt = data.find("stream", searchFrom)
    if streamAt < 0: break
    var bodyStart = streamAt + len("stream")
    if bodyStart < data.len and data[bodyStart] == '\r': inc bodyStart
    if bodyStart < data.len and data[bodyStart] == '\n': inc bodyStart
    let streamEnd = data.find("endstream", bodyStart)
    if streamEnd < 0: break
    var raw = data[bodyStart ..< streamEnd]
    while raw.endsWith("\r") or raw.endsWith("\n"):
      raw.setLen(raw.len - 1)
    let dictStart = max(0, streamAt - 1024)
    let dict = data[dictStart ..< streamAt]
    var content = raw
    if "FlateDecode" in dict:
      try:
        content = uncompress(raw, dfZlib)
      except ZippyError:
        searchFrom = streamEnd + len("endstream")
        continue
    let extracted = contentText(content)
    if extracted.strip.len > 0:
      textParts.add extracted
    searchFrom = streamEnd + len("endstream")
  let joined = textParts.join("\n").strip
  if joined.len == 0:
    return err("no extractable text layer")
  if joined.len > MaxExtractedChars:
    ok(joined[0 ..< MaxExtractedChars])
  else:
    ok(joined)
