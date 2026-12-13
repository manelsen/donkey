## E18.3: extração local de texto de PDF (fixtures em tests/fixtures/media,
## geradas por dev/media/gerar_pdfs.py — boleto e contrato sem dado real).

import std/[strutils, unittest]
import donkey/core/pipeops
import donkey/domain/media/pdf_pure

proc runTests*() =
  suite "pdf text extraction":
    test "boleto: valor, vencimento e linha digitável saem do stream":
      let data = readFile("tests/fixtures/media/boleto.pdf")
      let pages = pdfPageCount(data)
      check pages == 1
      let text = extractPdfText(data)
      check text.isOk
      check "R$ 312,40" in text.get
      check "05/12/2026" in text.get
      check "23793.38128" in text.get
      check "Maria Exemplo" in text.get

    test "contrato: partes e prazos saem do stream":
      let data = readFile("tests/fixtures/media/contrato.pdf")
      let text = extractPdfText(data)
      check text.isOk
      check "Ana Exemplo" in text.get
      check "12 meses" in text.get
      check "30 dias" in text.get

    test "não-PDF e PDF sem texto extraível são erro nomeado":
      check extractPdfText("isto não é um pdf").isErr
      check extractPdfText("%PDF-1.4\n1 0 obj\n<<>>\nendobj\n").isErr

when isMainModule:
  runTests()
