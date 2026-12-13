## E17.1: o tipo e a nota (M1) — toda mídia recebida vira texto ou nota.
## Notas curtas, sem emoji no início: o turno lê o tipo, o tamanho ou a
## duração, e por que não foi lido (quando não foi).

import std/[strutils, unittest]
import donkey/domain/media/inbound_pure

proc checkNote(note: string): bool =
  ## Curta, marcadora e sem emoji abrindo: é texto para o turno/modelo.
  note.startsWith("[") and note.len <= 220 and
    not (note.len > 0 and ord(note[0]) > 0x2500)

proc runTests*() =
  suite "response access instructions (E19.3)":
    test "fixed for everyone; length only changes the size line":
      let normal = responseAccessInstructions("normal")
      check "nunca pode depender de a pessoa ver" in normal
      check "Salvar" in normal
      check "curto" notin normal and "completo" notin normal
      check "Seja curto" in responseAccessInstructions("short")
      let long = responseAccessInstructions("long")
      check "completo" in long and "imagens" in long and "detalhe" in long
      check responseAccessInstructions("bogus") == normal

  suite "media kind names":
    test "round-trip kind <-> name":
      for kind in [imkImage, imkVoice, imkAudio, imkVideo, imkDocument,
                   imkSticker, imkLocation, imkContact, imkPoll, imkReaction]:
        check mediaKindFromName(mediaKindName(kind)) == kind
      check mediaKindFromName("whatever") == imkUnknown
      check mediaKindFromName("") == imkUnknown
  suite "media kind":
    test "mime decide o tipo; voiceNote separa voz de áudio":
      check mediaKindOf("image/png", "foto.png") == imkImage
      check mediaKindOf("audio/ogg", "voice.ogg", voiceNote = true) == imkVoice
      check mediaKindOf("audio/ogg", "gravacao.ogg") == imkAudio
      check mediaKindOf("audio/mpeg", "musica.mp3") == imkAudio
      check mediaKindOf("video/mp4", "clip.mp4") == imkVideo
      check mediaKindOf("application/pdf", "boleto.pdf") == imkDocument
      check mediaKindOf("", "planilha.xlsx") == imkDocument
      check mediaKindOf("application/octet-stream", "arquivo.bin") == imkUnknown

  suite "media note (M1)":
    test "image unread: type, size and why":
      let n = mediaNote(InboundMedia(kind: imkImage, name: "foto.webp",
                                     mimeType: "image/webp", sizeBytes: 12_288),
                        "formato sem leitura por visão")
      check checkNote(n)
      check "Imagem" in n and "foto.webp" in n and "12" in n
      check "formato sem leitura por visão" in n

    test "voice and audio: duration when known, reason when unread":
      let v = mediaNote(InboundMedia(kind: imkVoice, name: "voice.ogg",
                                     mimeType: "audio/ogg", durationSec: 34),
                        "transcrição indisponível")
      check checkNote(v)
      check "voz" in v.toLowerAscii and "34 s" in v
      check "transcrição indisponível" in v
      let a = mediaNote(InboundMedia(kind: imkAudio, name: "reuniao.mp3",
                                     mimeType: "audio/mpeg", durationSec: 200))
      check checkNote(a)
      check "Áudio" in a and "3 min" in a

    test "video: says it cannot watch, with duration":
      let n = mediaNote(InboundMedia(kind: imkVideo, name: "clip.mp4",
                                     mimeType: "video/mp4", durationSec: 180))
      check checkNote(n)
      check "Vídeo" in n and "3 min" in n

    test "document: pages when known":
      let n = mediaNote(InboundMedia(kind: imkDocument, name: "boleto.pdf",
                                     mimeType: "application/pdf",
                                     sizeBytes: 2_100_000, pages: 3))
      check checkNote(n)
      check "Documento" in n and "boleto.pdf" in n and "3 páginas" in n

    test "sticker, location, contact and poll carry their own content":
      let s = mediaNote(InboundMedia(kind: imkSticker, name: "sticker.webp",
                                     mimeType: "image/webp", sizeBytes: 8_000))
      check checkNote(s) and "Figurinha" in s
      let loc = mediaNote(InboundMedia(kind: imkLocation,
                                       detail: "-23,5505, -46,6333 (Av. Paulista, São Paulo)"))
      check checkNote(loc) and "Localização" in loc and "Av. Paulista" in loc
      let con = mediaNote(InboundMedia(kind: imkContact,
                                       detail: "Maria Silva, +55 11 99999-0000"))
      check checkNote(con) and "Contato" in con and "Maria Silva" in con
      let pol = mediaNote(InboundMedia(kind: imkPoll,
                                       detail: "Almoço amanhã? (pizza, sushi, salada)"))
      check checkNote(pol) and "Enquete" in pol and "pizza" in pol

    test "unknown: named and unread, never silent":
      let n = mediaNote(InboundMedia(kind: imkUnknown, name: "arquivo.bin",
                                     mimeType: "application/octet-stream",
                                     sizeBytes: 500))
      check checkNote(n) and "arquivo.bin" in n

when isMainModule:
  runTests()
