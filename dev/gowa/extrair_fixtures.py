#!/usr/bin/env python3
"""Extrai as fixtures do GOWA para os testes, da spec oficial da tag pinada.

Gate emendado pelo mantenedor (14/12/2026): em vez de tráfego gravado de um
número pareado, as fixtures nascem dos exemplos oficiais do GOWA v9.10.0 —
docs/openapi.yaml (spec) e docs/webhook-payload.md (exemplos de webhook) do
repositório upstream, na tag fixada. São PROVISÓRIAS: quando houver um número
de teste pareado, regravá-las de tráfego real (mesmos nomes de arquivo).

Uso: python3 dev/gowa/extrair_fixtures.py [--spec openapi.yaml] [--webhook webhook-payload.md]
Sem os arquivos locais, baixa-os da tag pinada (requer rede)."""
import argparse
import json
import pathlib
import re
import urllib.request

TAG = "v9.10.0"
BASE = f"https://raw.githubusercontent.com/aldinokemal/go-whatsapp-web-multidevice/{TAG}"
OUT = pathlib.Path(__file__).resolve().parents[2] / "tests" / "fixtures" / "gowa" / TAG


def fetch(url: str) -> str:
    with urllib.request.urlopen(url, timeout=60) as r:  # noqa: S310 (URL fixa da tag)
        return r.read().decode("utf-8")


def json_blocks(md: str) -> list[str]:
    return re.findall(r"```json\n(.*?)```", md, re.S)


def find(blocks: list[str], pred) -> str:
    for b in blocks:
        try:
            obj = json.loads(b)
        except json.JSONDecodeError:
            continue
        if pred(obj):
            return b.strip() + "\n"
    raise SystemExit("exemplo não encontrado")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--spec", help="caminho local do openapi.yaml (default: baixar da tag)")
    ap.add_argument("--webhook", help="caminho local do webhook-payload.md (default: baixar da tag)")
    args = ap.parse_args()
    spec = pathlib.Path(args.spec).read_text() if args.spec else fetch(f"{BASE}/docs/openapi.yaml")
    webhook_md = pathlib.Path(args.webhook).read_text() if args.webhook else fetch(f"{BASE}/docs/webhook-payload.md")
    blocks = json_blocks(webhook_md)

    def is_msg(obj):
        return obj.get("event") == "message" and isinstance(obj.get("payload"), dict)

    def has(obj, field):
        return is_msg(obj) and field in obj["payload"]

    fixtures = {
        "message-text.json": find(blocks, lambda o: is_msg(o) and "body" in o["payload"] and "replied_to_id" not in o["payload"] and "image" not in o["payload"] and "audio" not in o["payload"] and "document" not in o["payload"] and "video" not in o["payload"] and "poll" not in o["payload"] and "@g.us" not in o["payload"].get("chat_id", "")),
        "message-reply.json": find(blocks, lambda o: is_msg(o) and "replied_to_id" in o["payload"]),
        "message-group.json": find(blocks, lambda o: is_msg(o) and o["payload"].get("chat_id", "").endswith("@g.us") and "poll" not in o["payload"]),
        "message-image.json": find(blocks, lambda o: has(o, "image")),
        "message-audio.json": find(blocks, lambda o: has(o, "audio")),
        "message-document.json": find(blocks, lambda o: has(o, "document")),
        "device-logged-out.json": find(blocks, lambda o: o.get("event") == "device.logged_out"),
        "device-temporary-ban.json": find(blocks, lambda o: o.get("event") == "device.temporary_ban"),
    }
    # is_from_me: variante do exemplo de texto com a marca ligada (mesma spec).
    own = json.loads(fixtures["message-text.json"])
    own["payload"]["is_from_me"] = True
    fixtures["message-from-me.json"] = json.dumps(own, indent=2, ensure_ascii=False) + "\n"

    OUT.mkdir(parents=True, exist_ok=True)
    for name, content in fixtures.items():
        (OUT / name).write_text(content)
    (OUT / "README.md").write_text(
        "# Fixtures GOWA v9.10.0 — PROVISÓRIAS (derivadas de spec)\n\n"
        "Geradas por `dev/gowa/extrair_fixtures.py` dos exemplos oficiais do upstream\n"
        f"({TAG}): `docs/webhook-payload.md` (webhooks) e `docs/openapi.yaml` (spec).\n"
        "Não são tráfego gravado: quando houver número de teste pareado, regravar\n"
        "mantendo os nomes. Ver `docs/relatorios/PRD-whatsapp-gowa-base.md`.\n")
    assert "/send/message:" in spec and "X-Device-Id" in spec
    print(f"{len(fixtures)} fixtures em {OUT}")


if __name__ == "__main__":
    main()
