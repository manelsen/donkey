"""Gera as fixtures PDF de dev/media (E18.3): boleto e contrato inventados,
sem dado real. Streams comprimidos (FlateDecode) como todo PDF de verdade.
Uso: python3 dev/media/gerar_pdfs.py  (regrava tests/fixtures/media/*.pdf)
"""
import zlib
from pathlib import Path

OUT = Path(__file__).resolve().parent.parent.parent / 'tests' / 'fixtures' / 'media'

def pdf(lines: list[str]) -> bytes:
    # escapa para o operador Tj (latin-1: os acentos vão crus, como no WinAnsi)
    def esc(s: str) -> str:
        return s.replace('\\', r'\\').replace('(', r'\(').replace(')', r'\)')
    content = "BT /F1 13 Tf 56 760 Td 16 TL\n"
    for i, line in enumerate(lines):
        if i:
            content += "T*\n"
        content += f"({esc(line)}) Tj\n"
    content += "ET\n"
    stream = zlib.compress(content.encode('latin-1'))
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] "
        b"/Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
        b"<< /Length " + str(len(stream)).encode() + b" /Filter /FlateDecode >>\nstream\n" + stream + b"\nendstream",
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
    ]
    out = bytearray(b"%PDF-1.4\n")
    offsets = []
    for i, obj in enumerate(objects, start=1):
        offsets.append(len(out))
        out += f"{i} 0 obj\n".encode() + obj + b"\nendobj\n"
    xref = len(out)
    out += f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode()
    for off in offsets:
        out += f"{off:010d} 00000 n \n".encode()
    out += (f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\n"
            f"startxref\n{xref}\n%%EOF\n").encode()
    return bytes(out)

BOLETO = [
    "BANCO DE TESTE S.A.",
    "Boleto bancario - copia sem valor",
    "Beneficiario: Empresa Exemplo LTDA",
    "Valor: R$ 312,40",
    "Vencimento: 05/12/2026",
    "Linha digitavel: 23793.38128 60007.827136 95000.063305 9 10120000312440",
    "Pagador: Maria Exemplo",
]
CONTRATO = [
    "CONTRATO DE EXEMPLO ENTRE DUAS PARTES",
    "Contratante: Ana Exemplo (CPF 000.000.000-00)",
    "Contratada: Beta Servicos LTDA",
    "Objeto: servicos de consultoria mensal.",
    "Prazo: 12 meses a partir de 01/01/2027.",
    "Valor mensal: R$ 5.000,00 com reajuste anual pelo IPCA.",
    "Rescisao: qualquer parte pode rescindir com aviso de 30 dias.",
]

if __name__ == '__main__':
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / 'boleto.pdf').write_bytes(pdf(BOLETO))
    (OUT / 'contrato.pdf').write_bytes(pdf(CONTRATO))
    print('gerados:', OUT / 'boleto.pdf', OUT / 'contrato.pdf')
