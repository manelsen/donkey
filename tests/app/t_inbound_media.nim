import std/[json, os, strutils, unittest]
import chronos
import results
import donkey/app/inbound_media
import donkey/adapters/filesystem/attachment_store
import donkey/adapters/filesystem/fs_adapter
import donkey/domain/media/inbound_pure
import donkey/domain/message
import donkey/domain/providers/media_pure
import donkey/app/tools/audio_tools
import donkey/app/provider_executor
import donkey/ports/http
import donkey/ports/attachment_store
import donkey/ports/channel

const TestRoot = "/tmp/donkey_inbound_media_tests"

proc bytesOf(text: string): seq[byte] =
  result = newSeq[byte](text.len)
  for i, ch in text:
    result[i] = byte(ch)

proc downloadOf(name, mime, text: string): FileDownload =
  FileDownload(
    fileName: name,
    fileSize: text.len.int64,
    mimeType: mime,
    data: bytesOf(text),
  )

proc runTests*() =
  suite "inbound media":

    setup:
      removeDir(TestRoot)
      createDir(TestRoot)

    teardown:
      removeDir(TestRoot)

    test "saves document inside attachments and annotates the turn":
      var msg = InboundMessage(text: "leia isso", mediaUrl: "telegram-file-id")
      let res = applyInboundAttachment(
        msg, downloadOf("file_1.md", "text/markdown", "# export\n"),
        TestRoot, newAttachmentStore(), "Memory Export.md", "text/markdown")
      check res.isOk
      let att = res.get()
      check att.relPath == "attachments/Memory Export.md"
      check att.isImage == false
      check fileExists(TestRoot / att.relPath)
      check readFile(TestRoot / att.relPath) == "# export\n"
      check msg.mediaUrl == ""
      check "attachments/Memory Export.md" in msg.text
      check "fs_read" in msg.text
      check "telegram-file-id" notin msg.text

    test "a known voice attachment gets the E17 note, not the generic marker":
      var msg = InboundMessage(text: "ouve isso", mediaUrl: "tg-voice-id",
                               mediaKind: imkVoice, mediaDurationSec: 34)
      let res = applyInboundAttachment(
        msg, downloadOf("voice.ogg", "audio/ogg", "ogg-bytes"),
        TestRoot, newAttachmentStore())
      check res.isOk
      check msg.text.contains("[Áudio de voz recebido: attachments/voice.ogg")
      check "34 s" in msg.text
      check "ainda não transcrito" in msg.text

    test "transcription replaces the note with the recorded transcript (M-I2)":
      var msg = InboundMessage(text: "ouve isso", mediaUrl: "tg-voice-id",
                               mediaKind: imkVoice, mediaDurationSec: 34)
      discard applyInboundAttachment(
        msg, downloadOf("voice.ogg", "audio/ogg", "ogg-bytes"),
        TestRoot, newAttachmentStore())
      check "ainda não transcrito" in msg.text
      let fixture = parseJson(readFile("tests/fixtures/stt/curto.ogg.json"))
      let recorded = fixture["response"]["text"].getStr
      check recorded.len > 0
      var calls = 0
      proc fakeTranscribe(path: string): Future[Result[string, string]] {.async.} =
        inc calls
        ok(recorded)
      let outText = waitFor withTranscript(msg.text, "attachments/voice.ogg",
                                           imkVoice, 34, "audio/ogg", 20,
                                           fakeTranscribe)
      check calls == 1
      check recorded in outText
      check "ainda não transcrito" notin outText   ## a nota sai, o texto fica
      check "ouve isso" in outText               ## a legenda, se houver, fica

    test "transcription failure and limit become notes, never silence (M-I4)":
      var calls = 0
      proc failingTranscribe(path: string): Future[Result[string, string]] {.async.} =
        inc calls
        err("boom detalhado do STT")
      let failed = waitFor withTranscript(
        "[Áudio de voz recebido: attachments/voice.ogg (audio/ogg, 34 s) — ainda não transcrito; use transcribe_audio para ouvir]",
        "attachments/voice.ogg", imkVoice, 34, "audio/ogg", 20, failingTranscribe)
      check calls == 1
      check "transcrição falhou" in failed and "boom detalhado" in failed
      check "ainda não transcrito" notin failed

      let limited = waitFor withTranscript(
        "[Áudio de voz recebido: attachments/voice.ogg (audio/ogg, 21 min) — ainda não transcrito]",
        "attachments/voice.ogg", imkVoice, 21 * 60, "audio/ogg", 20, failingTranscribe)
      check calls == 1   ## o limite nem chama o STT
      check "limite" in limited

    test "forwarded audio comes back as a direct transcript reply (E18.2)":
      var msg = InboundMessage(text: "", mediaUrl: "tg-voice-id", isForwarded: true,
                               mediaKind: imkVoice, mediaDurationSec: 4)
      let saved = applyInboundAttachment(
        msg, downloadOf("voice.ogg", "audio/ogg", "ogg-bytes"),
        TestRoot, newAttachmentStore()).get
      let fixture = parseJson(readFile("tests/fixtures/stt/curto.ogg.json"))
      let recorded = fixture["response"]["text"].getStr
      let fakeHttp = HttpRuntimePort(
        post: proc(url, body: string; headers: seq[HttpHeader] = @[]):
                  Result[HttpResponse, string] {.gcsafe, raises: [].} =
          ok(HttpResponse(status: 200, body: $(%* {"text": recorded}))))
      let settings = SpeechSettings(sttApiKey: "k", sttMaxMinutes: 20)
      check transcribeForwardedAudio(msg, saved, newFsAdapter(), settings, fakeHttp)
      check msg.directReply == recorded

    test "not forwarded, over the limit, or STT down: no direct reply (turn proceeds)":
      proc failingHttp(): HttpRuntimePort =
        HttpRuntimePort(
          post: proc(url, body: string; headers: seq[HttpHeader] = @[]):
                    Result[HttpResponse, string] {.gcsafe, raises: [].} =
            err("stt down"))
      var msg = InboundMessage(text: "", mediaUrl: "tg-voice-id", isForwarded: true,
                               mediaKind: imkVoice, mediaDurationSec: 4)
      let saved = applyInboundAttachment(
        msg, downloadOf("voice.ogg", "audio/ogg", "ogg-bytes"),
        TestRoot, newAttachmentStore()).get
      let settings = SpeechSettings(sttApiKey: "k", sttMaxMinutes: 20)
      check not transcribeForwardedAudio(msg, saved, newFsAdapter(), settings, failingHttp())
      check msg.directReply == ""
      var notForwarded = msg
      notForwarded.isForwarded = false
      check not transcribeForwardedAudio(notForwarded, saved, newFsAdapter(), settings, failingHttp())
      var tooLong = msg
      tooLong.mediaDurationSec = 21 * 60
      check not transcribeForwardedAudio(tooLong, saved, newFsAdapter(), settings, failingHttp())

    test "document composition: essential first, then the extracted text":
      let extracted = "BANCO DE TESTE\nValor: R$ 312,40\n" &
                      "Linha digitavel: 23793.38128 60007.827136"
      let outText = withDocumentEssential(
        "[Anexo: attachments/boleto.pdf (application/pdf, 818 bytes). Use fs_read para ler o conteúdo.]",
        "attachments/boleto.pdf", extracted,
        "Boleto de R$ 312,40. Linha digitável: 23793.38128 60007.827136 95000.063305 9 10120000312440")
      check "Essencial: Boleto de R$ 312,40" in outText
      check outText.find("Essencial:") < outText.find("BANCO DE TESTE")
      check "fs_read" notin outText   ## a nota antiga sai; o texto a substitui
      check "attachments/boleto.pdf" in outText

    test "the reader describes an image and the description joins the turn (E18.4)":
      var calls = 0
      var seenSystem = ""
      proc fakeReader(req: CompletionRequest): Future[Result[CompletionResponse, string]] {.async, gcsafe.} =
        inc calls
        {.cast(gcsafe).}: seenSystem = req.system
        ok(CompletionResponse(text: "Um boleto com valor R$ 312,40 e vencimento 05/12/2026.",
                              inputTokens: 900, outputTokens: 40))
      let resp = waitFor describeImageWithReader(fakeReader, "attachments/foto.png",
                                                 "data:image/png;base64,cG5n")
      check calls == 1
      check "Descreva" in seenSystem
      check resp.isOk and "boleto" in resp.get.text
      check resp.get.inputTokens == 900
      let joined = withReaderDescriptions("olha isso",
        @[("attachments/foto.png", resp.get.text), ("attachments/x.png", "")])
      check "[Imagem attachments/foto.png — descrição do leitor:" in joined
      check "boleto" in joined and "olha isso" in joined
      check "x.png" notin joined   ## descrição vazia não entra

    test "a streamed attachment is saved without losing its inline image":
      let source = TestRoot / "download.tmp"
      writeFile(source, "png")
      var msg = InboundMessage(mediaUrl: "file-id")
      let res = applyInboundAttachment(msg,
        FileDownload(localPath: source, fileName: "photo.png", fileSize: 3,
                     mimeType: "image/png"), TestRoot, newAttachmentStore())
      check res.isOk
      if res.isOk:
        check readFile(res.get().absPath) == "png"
        check msg.mediaUrl == "data:image/png;base64,cG5n"

    test "a streamed image above the encoded limit stays on disk without a second read":
      let rawSize = ((MaxInlineImageEncodedBytes - "data:image/png;base64,".len) div 4) * 3 + 1
      let source = TestRoot / "download.tmp"
      writeFile(source, 'x'.repeat(rawSize))
      var store = newAttachmentStore()
      var readAttempted = false
      store.readSmall = proc(attachment: SavedAttachment; limit: int64):
                           Result[string, string] {.gcsafe, raises: [].} =
        readAttempted = true
        err("unexpected inline read")
      var msg = InboundMessage(mediaUrl: "file-id")
      let res = applyInboundAttachment(msg,
        FileDownload(localPath: source, fileName: "photo.png", fileSize: rawSize.int64,
                     mimeType: "image/png"), TestRoot, store)
      check res.isOk
      check not readAttempted
      check msg.mediaUrl == ""
      if res.isOk:
        check getFileSize(res.get().absPath) == rawSize.int64

    test "sanitizes path traversal names":
      var msg = InboundMessage()
      let res = applyInboundAttachment(
        msg, downloadOf("file_1.md", "text/markdown", "x"),
        TestRoot, newAttachmentStore(), "../../etc/passwd", "text/markdown")
      check res.isOk
      let att = res.get()
      check att.relPath == "attachments/passwd"
      check fileExists(TestRoot / "attachments" / "passwd")
      check not fileExists("/etc/passwd_donkey_probe")

    test "image marker points at inspect_image":
      var msg = InboundMessage()
      let res = applyInboundAttachment(
        msg, downloadOf("file_1.png", "image/png", "png"),
        TestRoot, newAttachmentStore(), "photo.png", "image/png")
      check res.isOk
      check res.get().isImage
      check "inspect_image" in msg.text
      check "attachments/photo.png" in msg.text

    test "empty preferred name falls back to attachment":
      var msg = InboundMessage()
      let res = applyInboundAttachment(
        msg, downloadOf("", "application/octet-stream", "x"),
        TestRoot, newAttachmentStore(), "", "")
      check res.isOk
      check res.get().relPath.startsWith("attachments/")

    when defined(posix):
      test "attachments directory and files are private":
        var msg = InboundMessage()
        let res = applyInboundAttachment(
          msg, downloadOf("file.md", "text/markdown", "secret"),
          TestRoot, newAttachmentStore(), "notes.md", "text/markdown")
        check res.isOk
        check getFilePermissions(TestRoot / "attachments") ==
          {fpUserRead, fpUserWrite, fpUserExec}
        check getFilePermissions(res.get().absPath) ==
          {fpUserRead, fpUserWrite}

    when defined(posix):
      test "rejects a symlinked attachments directory":
        let outside = TestRoot / "outside"
        createDir(outside)
        createSymlink(outside, TestRoot / "attachments")
        var msg = InboundMessage()
        let res = applyInboundAttachment(
          msg, downloadOf("file.md", "text/markdown", "secret"),
          TestRoot, newAttachmentStore(), "notes.md", "text/markdown")
        check res.isErr
        check not fileExists(outside / "notes.md")

    when defined(posix):
      test "does not write through a dangling attachment filename":
        let attachments = TestRoot / "attachments"
        createDir(attachments)
        let outside = TestRoot / "outside-target.md"
        removeFile(outside)
        createSymlink(outside, attachments / "notes.md")
        var msg = InboundMessage()
        let res = applyInboundAttachment(
          msg, downloadOf("file.md", "text/markdown", "data"),
          TestRoot, newAttachmentStore(), "notes.md", "text/markdown")
        check res.isOk
        check res.get().relPath == "attachments/notes_1.md"
        check fileExists(attachments / "notes_1.md")
        check not fileExists(outside)

when isMainModule:
  runTests()
