## media_pure.nim — inline image helpers shared by provider wire formats.
##
## A `ChatMessage.imageUrl` is either an `http(s)` URL or a data URL produced
## by `inspect_image`. Each provider accepts a different envelope, but the
## decoding is the same: media type plus base64 payload.
##
## No I/O, no side effects.

import std/[base64, strutils]
import ../../core/pipeops
import ../../core/providers/provider_defaults
import ../message
import ./descriptors

type
  InlineImage* = object
    mimeType*: string  ## lower-case media type, e.g. "image/png"
    data*:     string  ## base64 payload without the `data:` prefix

const
  ## The encoded data URL is what the provider sees; 5 MiB of base64 is the
  ## practical Anthropic ceiling and keeps the JSON body bounded.
  MaxInlineImageEncodedBytes* = 5 * 1024 * 1024
  MaxInlineImagesPerTurn* = 4
  ## Hard cap on attachments carried into a single turn; the extras are
  ## reported and dropped rather than expanded into messages.
  MaxAttachmentsPerTurn* = 10

  ## Anthropic, Gemini and the OpenAI-compatible vision models accept these.
  ## SVG is deliberately absent: it is a script-carrying document, not an
  ## image the providers agree to inline.
  SupportedImageMimes* = ["image/jpeg", "image/png", "image/gif", "image/webp"]

  ## Single source of the provider errors that mean "the image was refused".
  ## `genericProviderErrorText` and the inline-image retry both read this list;
  ## neither may carry a marker of its own.
  ImageRejectionMarkers* = ["image_url", "image url", "unsupported image",
                            "invalid content", "media type", "file_id",
                            "attachment"]

  ## Appended to the text turn when the inline image had to be dropped.
  InlineImageRemovedNote* = "[imagem removida: provider sem visão]"

  ## The inline-only promise written by `attachmentMarker`. Once the payload is
  ## demoted it becomes false, so the text helper below removes it.
  InlineImageAccompaniesClause* = "A imagem já acompanha esta mensagem; "

func isHttpUrl*(raw: string): bool =
  raw.startsWith("http://") or raw.startsWith("https://")

func parseDataUrl*(raw: string): Result[InlineImage, string] =
  ## `data:image/png;base64,QUJD` -> (image/png, QUJD). Anything that is not a
  ## base64 image data URL is an error; callers fall back to the text.
  if not raw.startsWith("data:"):
    return err("not a data URL")
  let comma = raw.find(',')
  if comma < 0:
    return err("data URL has no payload")
  let header = raw[5 ..< comma]
  if not header.endsWith(";base64"):
    return err("data URL is not base64")
  let mime = header[0 ..< header.len - 7].toLowerAscii()
  if mime notin SupportedImageMimes:
    return err("unsupported image media type: " & mime)
  let payload = raw[comma + 1 .. ^1]
  if payload.len == 0:
    return err("data URL has an empty payload")
  for ch in payload:
    if ch notin {'A' .. 'Z', 'a' .. 'z', '0' .. '9', '+', '/', '='}:
      return err("data URL payload is not base64")
  ok(InlineImage(mimeType: mime, data: payload))

const DataUrlFixedBytes = "data:;base64,".len

func inlineImageFits*(mime: string; rawBytes: int64;
                      maxEncodedBytes = MaxInlineImageEncodedBytes): bool =
  let prefixBytes = DataUrlFixedBytes + mime.strip.len
  rawBytes > 0 and maxEncodedBytes >= prefixBytes and
    rawBytes <= int64((maxEncodedBytes - prefixBytes) div 4) * 3

func imageDataUrl*(mime: string; data: openArray[byte];
                   maxEncodedBytes = MaxInlineImageEncodedBytes):
                     Result[string, string] =
  ## Builds an inline data URL for a supported image. The limit is measured on
  ## the encoded URL, not on the raw bytes, because that is what crosses the
  ## provider boundary.
  let mediaType = mime.strip.toLowerAscii()
  if mediaType notin SupportedImageMimes:
    return err("unsupported image media type: " & mediaType)
  if data.len == 0:
    return err("image is empty")
  if not inlineImageFits(mediaType, data.len.int64, maxEncodedBytes):
    let encodedSize = DataUrlFixedBytes + mediaType.len + ((data.len + 2) div 3) * 4
    return err("inline image too large (" & $encodedSize & " encoded bytes)")
  ok("data:" & mediaType & ";base64," & encode(data))

func inlineImagesForTurn*(urls: seq[string]): seq[string] =
  ## Keeps http(s) URLs and paths untouched, in order. Only data URLs count
  ## against MaxInlineImagesPerTurn and are dropped beyond it.
  var inlined = 0
  for url in urls:
    if url.startsWith("data:"):
      if inlined < MaxInlineImagesPerTurn:
        result.add(url)
        inc inlined
    else:
      result.add(url)

func demoteInlineImageText*(text: string): string =
  ## Removes the inline-only promise from a marker, leaving the `inspect_image`
  ## path intact. Existing removal notes are dropped too, so callers can append
  ## exactly one note without accumulating duplicates.
  result = text.replace(InlineImageAccompaniesClause, "")
  result = result.replace("a imagem já acompanha esta mensagem; ", "")
  result = result.replace(InlineImageRemovedNote, "")
  result = result.replace(". use inspect_image", ". Use inspect_image")
  result = result.strip()

func demoteInlineImages*(h: ConversationHistory): ConversationHistory =
  ## The live history after an inline turn: the photo was already sent to the
  ## provider, so `data:` payloads become text-only entries again. `http(s)`
  ## URLs and paths stay: they are cheap and may still be fetched. The marker
  ## loses the inline promise as well, because the image no longer travels
  ## with the message.
  result = newSeq[ChatMessage](h.len)
  for i, msg in h:
    result[i] = msg
    if msg.imageUrl.startsWith("data:"):
      result[i].imageUrl = ""
      result[i].text = demoteInlineImageText(result[i].text)

func isImageRejection*(error: string): bool =
  ## True when the provider blamed the image payload. Case-insensitive; the
  ## markers are the only place this classification lives.
  let lower = error.toLowerAscii()
  for marker in ImageRejectionMarkers:
    if lower.contains(marker):
      return true

func hasInlineImages*(req: CompletionRequest): bool =
  ## True when the request still carries at least one `data:` image.
  for msg in req.messages:
    if msg.imageUrl.startsWith("data:"):
      return true

func withoutInlineImages*(req: CompletionRequest): CompletionRequest =
  ## The text-only twin of a request: drops `data:` images (http(s) URLs stay),
  ## notes the last user turn that still has text, and removes user turns left
  ## with neither text nor image. A request without inline images is returned
  ## unchanged. Tool-call turns are preserved even when their text is empty.
  if not hasInlineImages(req):
    return req
  result = req
  result.messages = @[]
  var lastImageTurn = -1
  for msg in req.messages:
    var stripped = msg
    let hadInline = stripped.imageUrl.startsWith("data:")
    if hadInline:
      stripped.imageUrl = ""
      stripped.text = demoteInlineImageText(stripped.text)
    if stripped.role == roleUser and stripped.text.strip.len == 0 and
       stripped.imageUrl.len == 0:
      ## An image-only turn loses its reason to exist. The note goes in its
      ## place, not on an earlier user turn.
      continue
    if hadInline and stripped.role == roleUser and stripped.text.strip.len > 0:
      lastImageTurn = result.messages.len
    result.messages.add(stripped)
  ## The note belongs to the turn that carried the image. Attaching it to the
  ## last user turn with text put it on an earlier question when the image
  ## arrived alone (image-only album entry).
  if lastImageTurn >= 0:
    let current = result.messages[lastImageTurn].text
    if not current.contains(InlineImageRemovedNote):
      result.messages[lastImageTurn].text =
        current & "\n\n" & InlineImageRemovedNote
  else:
    ## An album of image-only turns would otherwise leave the request empty.
    result.messages.add(ChatMessage(role: roleUser, text: InlineImageRemovedNote))

func demoteInlineImagesForTurn*(h: ConversationHistory): ConversationHistory =
  ## The persistent history after the provider refused the inline payload.
  ## Normally it carries no removal note: only the retry request does, so later
  ## tool rounds do not repeat it. An album of image-only turns keeps one note,
  ## otherwise the request would have no user turn at all.
  let demoted = withoutInlineImages(CompletionRequest(messages: h)).messages
  var hasDescriptiveUserText = false
  for msg in demoted:
    if msg.role == roleUser and
       msg.text.replace(InlineImageRemovedNote, "").strip.len > 0:
      hasDescriptiveUserText = true
      break
  for msg in demoted:
    var stripped = msg
    if hasDescriptiveUserText and stripped.role == roleUser:
      stripped.text = stripped.text.replace(InlineImageRemovedNote, "").strip()
    result.add(stripped)

type
  VisionSupport* = enum
    vsUnknown  ## not verified: send the image; a refusal falls back to text
    vsYes      ## the family reads images
    vsNo       ## known text only: drop inline images before the call

func visionSupport*(providerName, model: string): VisionSupport =
  ## Whether the model a turn is routed to reads images (review E3). Only a
  ## model known to be text only answers `vsNo`; anything not verified is
  ## `vsUnknown`, which keeps sending the image and relies on the turn's
  ## single text retry if the provider refuses it.
  let id = descriptorOr(providerName).id
  let m = model.toLowerAscii
  case id
  of "anthropic":
    if m.startsWith("claude-"): vsYes else: vsUnknown
  of "gemini", "nvidia":
    vsYes
  of "deepseek":
    ## The legacy names of DeepSeek's own API are text only.
    if m in ["deepseek-chat", "deepseek-reasoner"]: vsNo else: vsUnknown
  of "zai", "zai-coding", "zai-anthropic":
    ## GLM's vision models carry a `v` right after the version (glm-4v,
    ## glm-4.5v, glm-4v-plus). Only the bare version name (glm-4.7, the
    ## default) is known to be text only; any other suffix is not verified.
    if not m.startsWith("glm-"): vsUnknown
    else:
      var i = 4
      while i < m.len and m[i] in {'0' .. '9', '.'}: inc i
      if i == 4: vsUnknown
      elif i < m.len and m[i] == 'v': vsYes
      elif i == m.len: vsNo
      else: vsUnknown
  of "alibaba":
    if "-vl" in m or m.startsWith("qvq"): vsYes else: vsUnknown
  of "mistral":
    if m.startsWith("pixtral"): vsYes else: vsUnknown
  of "bedrock":
    ## Model ids may carry a regional inference-profile prefix (us., eu., …).
    if "anthropic.claude" in m: vsYes
    elif "amazon.nova-micro" in m: vsNo
    elif "amazon.nova-pro" in m or "amazon.nova-lite" in m or
        "amazon.nova-premier" in m: vsYes
    else: vsUnknown
  else:
    vsUnknown

func requestForVision*(req: CompletionRequest;
                       support: VisionSupport): CompletionRequest =
  ## The request a provider with this support receives: unchanged unless it is
  ## known to be text only, in which case the inline images go and the turn
  ## says so (`withoutInlineImages` rewrites the marker and adds the note).
  if support == vsNo: withoutInlineImages(req) else: req
