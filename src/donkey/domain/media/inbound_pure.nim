## inbound_pure — o que chegou e a nota padrão (E17.1, M1 da PRD Mídia).
##
## "Nada some": todo tipo que um canal entrega vira texto ou nota antes do
## turno. Este módulo só classifica e redige a nota — curta, sem emoji no
## início, dizendo o tipo, o nome, o tamanho ou a duração, e por que não
## foi lido (quando não foi). Quem baixa arquivo e quem lê o conteúdo
## são outras camadas; aqui não há I/O nenhum.

import std/strutils


type
  InboundMediaKind* = enum
    imkUnknown
    imkImage
    imkVoice     ## nota de voz (áudio curto de conversa)
    imkAudio     ## áudio que não é nota de voz
    imkVideo
    imkDocument
    imkSticker      ## figurinha: imagem com outro significado
    imkLocation     ## sem arquivo: o conteúdo é o dado
    imkContact      ## idem
    imkPoll         ## idem
    imkReaction     ## reação a uma mensagem: o conteúdo é o emoji + o alvo

  InboundMedia* = object
    kind*:        InboundMediaKind
    name*:        string      ## nome original ou salvo, quando houver
    mimeType*:    string
    sizeBytes*:   int64
    durationSec*: int64       ## áudio/vídeo, 0 = desconhecido
    pages*:       int64       ## documento, 0 = desconhecido
    detail*:      string
      ## O dado nos tipos sem arquivo (endereço/coords, nome+telefone,
      ## pergunta+opções) e, nos demais, nenhum texto extra.

func mediaKindName*(kind: InboundMediaKind): string =
  ## Nome estável do tipo (payload de turno, logs): o inverso de
  ## `mediaKindFromName`.
  case kind
  of imkImage: "image"
  of imkVoice: "voice"
  of imkAudio: "audio"
  of imkVideo: "video"
  of imkDocument: "document"
  of imkSticker: "sticker"
  of imkLocation: "location"
  of imkContact: "contact"
  of imkPoll: "poll"
  of imkReaction: "reaction"
  of imkUnknown: ""

func mediaKindFromName*(name: string): InboundMediaKind =
  case name.strip.toLowerAscii
  of "image": imkImage
  of "voice": imkVoice
  of "audio": imkAudio
  of "video": imkVideo
  of "document": imkDocument
  of "sticker": imkSticker
  of "location": imkLocation
  of "contact": imkContact
  of "poll": imkPoll
  of "reaction": imkReaction
  else: imkUnknown

func mediaKindOf*(mimeType: string; fileName: string;
                  voiceNote = false): InboundMediaKind =
  ## Classifica pelo mime; sem mime, pela extensão conhecida.
  if voiceNote:
    return imkVoice
  let mime = mimeType.strip.toLowerAscii
  if mime.startsWith("image/"):
    return imkImage
  if mime.startsWith("audio/"):
    return imkAudio
  if mime.startsWith("video/"):
    return imkVideo
  if mime.len > 0 and mime != "application/octet-stream":
    return imkDocument
  let name = fileName.strip.toLowerAscii
  if name.endsWith(".jpg") or name.endsWith(".jpeg") or name.endsWith(".png") or
     name.endsWith(".gif") or name.endsWith(".webp") or name.endsWith(".bmp"):
    return imkImage
  if name.endsWith(".mp3") or name.endsWith(".ogg") or name.endsWith(".wav") or
     name.endsWith(".m4a") or name.endsWith(".opus") or name.endsWith(".flac"):
    return imkAudio
  if name.endsWith(".mp4") or name.endsWith(".mov") or name.endsWith(".webm") or
     name.endsWith(".mkv") or name.endsWith(".avi") or name.endsWith(".3gp"):
    return imkVideo
  if name.endsWith(".pdf") or name.endsWith(".doc") or name.endsWith(".docx") or
     name.endsWith(".xls") or name.endsWith(".xlsx") or
     name.endsWith(".ppt") or name.endsWith(".pptx") or
     name.endsWith(".txt") or name.endsWith(".md") or
     name.endsWith(".csv") or name.endsWith(".odt") or
     name.endsWith(".zip"):
    return imkDocument
  imkUnknown

func humanSize(bytes: int64): string =
  if bytes < 1024:
    $bytes & " B"
  elif bytes < 1024 * 1024:
    $(bytes div 1024) & " KB"
  else:
    var mb = $(float(bytes) / 1_000_000.0)
    if '.' in mb:
      mb = mb[0 ..< mb.find('.') + 2]
    mb & " MB"

func humanDuration(sec: int64): string =
  if sec < 60:
    $sec & " s"
  else:
    let mins = sec div 60
    let rest = sec mod 60
    if rest == 0: $mins & " min" else: $mins & " min " & $rest & " s"

func kindLabel(kind: InboundMediaKind): string =
  case kind
  of imkImage: "Imagem"
  of imkVoice: "Áudio de voz"
  of imkAudio: "Áudio"
  of imkVideo: "Vídeo"
  of imkDocument: "Documento"
  of imkSticker: "Figurinha"
  of imkLocation: "Localização"
  of imkContact: "Contato"
  of imkPoll: "Enquete"
  of imkReaction: "Reação"
  of imkUnknown: "Anexo"

func responseAccessInstructions*(length: string): string =
  ## E19.3 (M5): a instrução fixa para todos — a resposta nunca depende de
  ## ver — mais o tamanho pedido pela pessoa (/curto, /longo).
  result = "A sua resposta nunca pode depender de a pessoa ver a tela: refira-se a elementos pelo nome (o botão »Salvar«), pela ordem dos campos ou por atalho de teclado — nunca por cor ou posição visual, como »o botão azul à direita«)."
  case length
  of "short":
    result.add "\nSeja curto: responda no menor texto que resolve, sem rodeios nem repetições."
  of "long":
    result.add "\nSeja completo: responda com detalhe. Ao descrever imagens, descreva-as em detalhe (conteúdo, texto visível, números e layout)."
  else:
    discard

func mediaNote*(m: InboundMedia; unreadReason = ""): string =
  ## A nota padrão de M1: `[<Tipo> recebido: <nome> (<mime>, <medida>). <motivo>]`.
  ## Tipos sem arquivo (localização/contato/enquete) levam o próprio dado
  ## no lugar do motivo. `unreadReason` vazio = só descreve (o chamador já
  ## tratou de ler, ou o tipo não tem o que ler).
  let label = kindLabel(m.kind)
  if m.kind in {imkLocation, imkContact, imkPoll, imkReaction}:
    let fem = m.kind in {imkLocation, imkPoll}
    return "[" & label & (if fem: " recebida: " else: " recebido: ") & m.detail & "]"
  var parts: seq[string]
  if m.name.len > 0:
    parts.add m.name
  var specs: seq[string]
  if m.mimeType.len > 0:
    specs.add m.mimeType
  if m.durationSec > 0:
    specs.add humanDuration(m.durationSec)
  elif m.sizeBytes > 0:
    specs.add humanSize(m.sizeBytes)
  if m.pages > 0:
    specs.add $m.pages & " página" & (if m.pages == 1: "" else: "s")
  result = "[" & label & (if m.kind in {imkImage, imkSticker}: " recebida" else: " recebido")
  if parts.len > 0:
    result.add ": " & parts.join(", ")
  if specs.len > 0:
    result.add " (" & specs.join(", ") & ")"
  if unreadReason.len > 0:
    result.add " — " & unreadReason
  result.add "]"
