# Gravador de fixtures de STT (E18.0)

Grava respostas reais de transcrição para os testes do E18.1 consumirem
contra um servidor STT falso — nenhum teste Nim chama provider de
verdade (quality gate da PRD Mídia).

## O que está em `audio/`

Fala sintetizada de verdade (edge-tts, voz `pt-BR-FranciscaNeural`),
não tons:

| Arquivo | O que é |
|---|---|
| `curto.mp3` | "Olá! Esta é uma nota de voz curta de teste." (~4s) |
| `curto.ogg` | a mesma fala em Opus/OGG (formato de nota de voz) |
| `longo.mp3` | a frase longa repetida, ~108s |
| `vazio.mp3` | 1s de silêncio |

Regenerar os áudios (precisa de rede para o edge-tts e de `ffmpeg`):

```sh
python3 -c "import asyncio, edge_tts; asyncio.run(edge_tts.Communicate(
  'Olá! Esta é uma nota de voz curta de teste.', 'pt-BR-FranciscaNeural'
).save('dev/stt/audio/curto.mp3'))"
ffmpeg -y -i dev/stt/audio/curto.mp3 -c:a libopus -b:a 32k dev/stt/audio/curto.ogg
ffmpeg -y -f lavfi -i anullsrc=cl=mono:r=16000 -t 1 -c:a libmp3lame -b:a 32k dev/stt/audio/vazio.mp3
# longo.mp3: gere uma fala longa com edge-tts e repita com -stream_loop
```

## Como regravar as respostas

```sh
# venv isolado (o pin do av importa: >=17 removeu o kwarg que o
# faster-whisper usa — ver requirements.txt)
uv venv dev/stt/.venv
uv pip install --python dev/stt/.venv/bin/python -r dev/stt/requirements.txt
# ou: python3 -m venv dev/stt/.venv && dev/stt/.venv/bin/pip install -r dev/stt/requirements.txt

dev/stt/.venv/bin/python dev/stt/gravar.py
```

Modo padrão é **local** (faster-whisper `tiny` em CPU/int8; baixa o
modelo na primeira vez) — é um STT real gravando a forma da resposta
(`{"text": ...}`) que o adaptador lê, com a proveniência no cabeçalho
(`via: local/faster-whisper-tiny`). Com `STT_REMOTO=1` e
`DONKEY_STT_API_KEY`/`OPENAI_API_KEY`, o mesmo script posta multipart ao
endpoint configurado (`DONKEY_STT_URL`, padrão OpenAI) e grava a resposta
do fio.

Cada fixture `tests/fixtures/stt/<áudio>.json` carrega `recorded_at`,
`via`, `audio` e a `response` crua. Regravar muda ids de tempo e,
eventualmente, a pontuação conforme o modelo — os testes do E18.1 leem o
texto gravado, então regravar é seguro.
