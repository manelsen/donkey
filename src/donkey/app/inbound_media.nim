## inbound_media.nim — orchestrate inbound attachment metadata and turn markers.
##
## Filesystem writes live in `adapters/filesystem/attachment_store`; this module only
## chooses the marker, updates the message and clears the channel file_id.

import std/[os, strutils]
import chronos
import ../core/pipeops
import ../domain/media/inbound_pure
import ./provider_executor
import ./tools/audio_tools
import ../domain/message
import ../domain/providers/media_pure
import ../ports/channel
import ../ports/attachment_store
import ../ports/fs
import ../ports/http

type
  InboundAttachment* = object
    relPath*:  string
    absPath*:  string
    mimeType*: string
    size*:     int64
    isImage*:  bool

const ImageMarkerPrefix* = "[Imagem anexada: "

func isImageMime(mime: string): bool =
  mime.toLowerAscii().startsWith("image/")

func imageAttachmentMarker*(relPath: string; inline: bool;
                            mime = ""; size = 0'i64): string =
  ## The one image marker format. `inline` is decided at turn assembly, when
  ## the final inline cap is known; saving an image to disk only knows the
  ## path and must not claim that the bytes accompany the message.
  let head = ImageMarkerPrefix & relPath &
    (if mime.len > 0: " (" & mime & ", " & $size & " bytes)" else: "") & ". "
  if inline:
    head & "A imagem já acompanha esta mensagem; use inspect_image com path=\"" &
      relPath & "\" apenas para ver detalhe (recorte/zoom).]"
  else:
    head & "Use inspect_image com path=\"" & relPath & "\".]"

func stripImageMarkersForPaths*(text: string; paths: openArray[string]): string =
  ## Removes the save-time path markers that the turn builder is about to
  ## replace with markers describing what actually travelled inline. Markers
  ## for paths outside `paths` (for example a non-inlined image) stay.
  var kept: seq[string] = @[]
  for line in text.splitLines():
    var removed = false
    if line.startsWith(ImageMarkerPrefix):
      for path in paths:
        if path.len == 0: continue
        let prefix = ImageMarkerPrefix & path
        if line.startsWith(prefix):
          let after = prefix.len
          if after == line.len or line[after] in {' ', '.'}:
            removed = true
            break
    if not removed:
      kept.add(line)
  while kept.len > 0 and kept[^1].strip.len == 0:
    kept.setLen(kept.len - 1)
  result = kept.join("\n")

func attachmentMarker(relPath, mime: string; size: int64;
                      isImage, visionSupported: bool): string =
  if isImage and visionSupported:
    imageAttachmentMarker(relPath, false, mime, size)
  elif isImage:
    ## `inspect_image` rejects these formats, so the marker must not send the
    ## model to a tool that is guaranteed to fail.
    "[Anexo: " & relPath & " (" & mime & ", " & $size &
      " bytes). Formato de imagem não suportado para visão; use fs_read ou " &
      "text_read para ler o conteúdo.]"
  else:
    "[Anexo: " & relPath & " (" & mime & ", " & $size &
      " bytes). Use fs_read ou text_read para ler o conteúdo.]"

func unreadReasonFor(kind: InboundMediaKind): string =
  ## Por que a nota do E17.1 diz que não foi lido — e o caminho de leitura
  ## que existe hoje (a transcrição pré-turno é o E18).
  case kind
  of imkVoice, imkAudio: "ainda não transcrito; use transcribe_audio para ouvir"
  of imkVideo: "ainda não consigo assistir ao vídeo"
  of imkDocument: "conteúdo não lido ainda; use fs_read para ler"
  of imkSticker: "não lida como imagem"
  else: ""

proc stripAttachmentNotes*(text: string; relPath: string): string =
  ## Tira as linhas-nota/marcador deste anexo (formato `[....: <path> ...]`),
  ## para o turno reescrevê-las com o que foi lido — sem apagar a legenda.
  var kept: seq[string]
  for line in text.splitLines():
    if line.startsWith("[") and relPath in line and line.endsWith("]"):
      continue
    kept.add line
  while kept.len > 0 and kept[^1].strip.len == 0:
    kept.setLen(kept.len - 1)
  kept.join("\n")

type TranscribeFn* = proc(path: string): Future[Result[string, string]] {.async.}
  ## Transcreve o arquivo salvo (caminho relativo ao paddock, já resolvido
  ## pelo chamador): ok(texto) ou err(motivo curto). Nil = STT não configurado.

proc withTranscript*(text: string; audioPath: string; kind: InboundMediaKind;
                     durationSec: int64; mimeType: string; maxMinutes: int;
                     transcribe: TranscribeFn): Future[string] {.async.} =
  ## E18.1 (M-I2/M-I4/M7): voz/áudio vira texto antes do turno. Sucesso troca
  ## a nota pela transcrição (a legenda da pessoa fica); limite, falha e
  ## transcrição vazia viram nota com o motivo — nunca silêncio. Sem STT
  ## configurado (`transcribe` nil) ou sem ser áudio, o texto não muda.
  if kind notin {imkVoice, imkAudio} or audioPath.len == 0:
    return text
  let stripped = stripAttachmentNotes(text, audioPath)
  proc noted(reason: string): string =
    var t = stripped
    if t.len > 0: t.add "\n\n"
    t & mediaNote(InboundMedia(kind: kind, name: audioPath, mimeType: mimeType,
                               durationSec: durationSec), reason)
  if maxMinutes > 0 and durationSec > int64(maxMinutes) * 60:
    return noted("áudio passou do limite de transcrição de " & $maxMinutes & " minutos")
  if transcribe == nil:
    return text
  let heard = await transcribe(audioPath)
  if heard.isOk:
    let transcript = heard.get.strip
    if transcript.len == 0:
      return noted("nenhuma fala reconhecida na transcrição")
    return (if stripped.len > 0: stripped & "\n\n" & transcript else: transcript)
  noted("transcrição falhou: " & heard.error)

proc transcribeForwardedAudio*(msg: var InboundMessage; att: InboundAttachment;
                               fs: FsRuntimePort; settings: SpeechSettings;
                               http: HttpRuntimePort): bool =
  ## E18.2 (M6): áudio encaminhado volta como transcrição, sem turno.
  ## True = `msg.directReply` pronto (o chamador envia e não abre turno);
  ## False = turno normal segue com a nota. Sem chave/limite/falha, False.
  if not msg.isForwarded or msg.mediaKind notin {imkVoice, imkAudio}:
    return false
  if settings.sttApiKey.len == 0:
    return false
  if settings.sttMaxMinutes > 0 and
     msg.mediaDurationSec > int64(settings.sttMaxMinutes) * 60:
    return false
  let heard = performTranscribe(fs, att.absPath, http,
                                apiKey = settings.sttApiKey,
                                endpoint = settings.sttEndpoint,
                                model = settings.sttModel)
  if heard.startsWith("Error:") or heard.strip.len == 0:
    return false
  msg.directReply = heard.strip
  true

const
  EssentialSystemPrompt* = "Você lê documentos para a pessoa. Extraia o essencial do texto em poucas linhas, nesta ordem quando existir: o que é o documento; valores; datas e prazos; partes envolvidas; e qualquer código completo (como uma linha digitável inteira). Não invente nada que não esteja no texto. Sem títulos nem comentários seus."
    ## Prompt fixo do E18.3/M4: o essencial é pedido ao modelo da agente,
    ## não inventado pelo código.
  DocumentExcerptChars* = 12_000  ## quanto do texto extraído vai ao modelo do essencial
  DocumentTurnChars* = 6_000      ## quanto do texto extraído entra no turno, depois do essencial

proc withDocumentEssential*(text: string; docPath: string; extracted: string;
                            essential: string): string =
  ## E18.3 (M4): o essencial primeiro, depois o texto. A nota/marcador do
  ## anexo sai (o caminho continua visível no cabeçalho do bloco).
  let stripped = stripAttachmentNotes(text, docPath)
  var docBlock = "[Documento: " & docPath & "]"
  if essential.strip.len > 0:
    docBlock.add "\nEssencial: " & essential.strip
  let excerpt = extracted.strip
  if excerpt.len > DocumentTurnChars:
    docBlock.add "\n\n" & excerpt[0 ..< DocumentTurnChars] & "…"
  elif excerpt.len > 0:
    docBlock.add "\n\n" & excerpt
  if stripped.len > 0: stripped & "\n\n" & docBlock else: docBlock

const ReaderSystemPrompt* =
  "Descreva a imagem para alguém que não pode vê-la: o conteúdo, todo o texto visível (transcreva-o), números, cores e o layout relevante. Não invente nada que não esteja na imagem. Responda só com a descrição."
    ## Prompt fixo do leitor multimodal (E18.4/M3).

proc describeImageWithReader*(reader: AsyncCompleteFn; label: string;
                              dataUrl: string): Future[Result[CompletionResponse, string]] {.async.} =
  ## Uma chamada ao leitor sobre uma imagem já em data URL. O chamador
  ## decide o que fazer da resposta (e soma o custo dela ao turno).
  if reader == nil or dataUrl.len == 0:
    return err("reader unavailable")
  var history: ConversationHistory = @[]
  history.addUserWithImage(label, dataUrl)
  try:
    return await reader(buildPrompt(ReaderSystemPrompt, history, ""))
  except Exception as e:  ## effect boundary: callee raises are unannotated
    return err(Result[CompletionResponse, string], "reader failed: " & e.msg)

func withReaderDescriptions*(text: string;
                             descriptions: seq[(string, string)]): string =
  ## As descrições do leitor entram no texto do turno (memória as guarda
  ## junto): `[Imagem <path> — descrição do leitor: <texto>]`.
  result = text
  for (label, desc) in descriptions:
    if desc.strip.len == 0: continue
    if result.len > 0 and not result.endsWith("\n"): result.add "\n\n"
    result.add "[Imagem " & label & " — descrição do leitor: " & desc.strip & "]"

proc applyInboundAttachment*(msg: var InboundMessage;
                             download: FileDownload;
                             paddockDir: string;
                             store: AttachmentStorePort;
                             preferredName = "";
                             preferredMime = ""): Result[InboundAttachment, string] =
  ## Persists `download` under `{paddockDir}/attachments` via the store,
  ## annotates `msg.text`, and inlines a supported image as a data URL.
  ## Anything else (non-image, unsupported mime, oversize) keeps
  ## `msg.mediaUrl` empty and the marker points at the disk copy.
  let attachmentsDir = paddockDir / AttachmentDirName
  let chosenName =
    if preferredName.strip.len > 0: preferredName
    else: download.fileName
  let saved =
    if download.localPath.len == 0:
      ? store.save(attachmentsDir, chosenName, download.data)
    else:
      if store.saveFromFile == nil:
        return err("attachment store cannot save a downloaded file")
      ? store.saveFromFile(attachmentsDir, chosenName, download.localPath)

  let relPath = AttachmentDirName / saved.fileName
  let mimeType =
    if preferredMime.strip.len > 0: preferredMime.strip
    elif download.mimeType.strip.len > 0: download.mimeType.strip
    else: "application/octet-stream"
  let size =
    if download.fileSize > 0: download.fileSize
    else: download.data.len.int64
  let image = isImageMime(mimeType)
  let visionSupported =
    image and (mimeType.strip.toLowerAscii() in SupportedImageMimes)

  var mediaUrl = ""
  if visionSupported:
    if download.data.len != 0:
      mediaUrl = imageDataUrl(mimeType, download.data).valueOr("")
    elif download.localPath.len > 0 and store.readSmall != nil and inlineImageFits(mimeType, size):
      let raw = store.readSmall(saved, size).valueOr("")
      mediaUrl = imageDataUrl(mimeType, raw.toOpenArrayByte(0, raw.high)).valueOr("")

  if msg.text.len > 0:
    if not msg.text.endsWith("\n"):
      msg.text.add("\n")
    msg.text.add("\n")
  ## Saving knows the path, not the final turn composition. The inline claim is
  ## written by the turn builder for the images it actually inlines.
  ## Tipo classificado pelo canal (E17.2+): a nota padrão do inbound_pure
  ## substitui o marcador genérico — exceto imagem, que mantém o marcador
  ## de visão (inline ou formato não suportado) de antes.
  let marker =
    if msg.mediaKind notin {imkUnknown, imkImage}:
      mediaNote(InboundMedia(kind: msg.mediaKind, name: relPath,
                             mimeType: mimeType, sizeBytes: size,
                             durationSec: msg.mediaDurationSec),
                unreadReasonFor(msg.mediaKind))
    else:
      attachmentMarker(relPath, mimeType, size, image, visionSupported)
  msg.text.add(marker)
  msg.mediaUrl = mediaUrl
  if image and mediaUrl.len > 0:
    ## The payload needs the disk path next to the inline data URL. The original
    ## name was already consumed as the preferred save name above, so reuse the
    ## field as the relative-path carrier from save time to turn assembly.
    msg.mediaFileName = relPath

  ok(InboundAttachment(
    relPath: relPath,
    absPath: saved.absPath,
    mimeType: mimeType,
    size: size,
    isImage: image,
  ))
