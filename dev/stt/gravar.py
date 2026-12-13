"""Gravador de fixtures de STT (PRD Mídia, E18.0).

Transcreve os áudios de ``dev/stt/audio/`` e grava as respostas em
``tests/fixtures/stt/<nome>.json`` (forma da resposta da API:
``{"text": ...}``, com proveniência no cabeçalho). Os testes do E18.1
consomem estas gravações contra um servidor STT falso — nenhum teste
chama provider de verdade.

Dois caminhos:

- **local** (padrão): faster-whisper na máquina (modelo de
  ``STT_LOCAL_MODEL``, padrão ``tiny``; baixa o modelo na primeira vez).
  É um STT real, só não é o endpoint configurado do Donkey — a forma da
  resposta é a mesma que o adaptador lê.
- **remoto** (``STT_REMOTO=1``): POST multipart ao endpoint configurado
  (`DONKEY_STT_URL`, chave em `DONKEY_STT_API_KEY`/`OPENAI_API_KEY`),
  a gravação do fio de verdade contra o provider.

Áudio de verdade nas fixtures: fala sintetizada (edge-tts, voz pt-BR)
codificada em MP3 e em Opus/OGG, um longo (frase repetida) e um vazio
(1s de silêncio). Como regenerar está no README.md.
"""

import argparse
import json
import os
import sys
import urllib.request
import uuid
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parent.parent
FIXTURES = REPO / 'tests' / 'fixtures' / 'stt'
AUDIOS = ['curto.mp3', 'curto.ogg', 'longo.mp3', 'vazio.mp3']


def record_local(audio_path: Path, model_name: str) -> dict:
    from faster_whisper import WhisperModel

    model = WhisperModel(model_name, device='cpu', compute_type='int8')
    segments, info = model.transcribe(str(audio_path))
    text = ''.join(seg.text for seg in segments).strip()
    return {
        'text': text,
        'language': info.language,
        'duration': info.duration,
    }


def record_remote(audio_path: Path) -> dict:
    endpoint = os.environ.get('DONKEY_STT_URL', 'https://api.openai.com/v1/audio/transcriptions')
    key = os.environ.get('DONKEY_STT_API_KEY') or os.environ.get('OPENAI_API_KEY', '')
    model = os.environ.get('DONKEY_STT_MODEL', 'whisper-1')
    if not key:
        raise RuntimeError('STT_REMOTO=1 sem DONKEY_STT_API_KEY/OPENAI_API_KEY')
    boundary = 'donkey-stt-' + uuid.uuid4().hex
    data = audio_path.read_bytes()
    body = b''.join([
        f'--{boundary}\r\n'.encode(),
        f'Content-Disposition: form-data; name="file"; filename="{audio_path.name}"\r\n'.encode(),
        b'Content-Type: application/octet-stream\r\n\r\n',
        data,
        b'\r\n',
        f'--{boundary}\r\n'.encode(),
        b'Content-Disposition: form-data; name="model"\r\n\r\n',
        model.encode(),
        b'\r\n',
        f'--{boundary}--\r\n'.encode(),
    ])
    req = urllib.request.Request(
        endpoint, data=body, method='POST',
        headers={
            'Authorization': f'Bearer {key}',
            'Content-Type': f'multipart/form-data; boundary={boundary}',
        },
    )
    with urllib.request.urlopen(req, timeout=120) as resp:
        return json.loads(resp.read().decode('utf-8'))


def main() -> int:
    parser = argparse.ArgumentParser(description='Grava fixtures de STT')
    parser.add_argument('--local-model', default=os.environ.get('STT_LOCAL_MODEL', 'tiny'))
    args = parser.parse_args()
    remote = os.environ.get('STT_REMOTO') == '1'
    FIXTURES.mkdir(parents=True, exist_ok=True)
    via = 'local/faster-whisper-' + args.local_model if not remote else 'remoto'
    for name in AUDIOS:
        audio_path = ROOT / 'audio' / name
        if not audio_path.exists():
            print(f'pulando {name}: áudio ausente em dev/stt/audio/')
            continue
        response = record_remote(audio_path) if remote else record_local(audio_path, args.local_model)
        fixture = {
            'recorded_at': datetime.now(timezone.utc).isoformat(),
            'via': via,
            'audio': name,
            'response': response,
        }
        out = FIXTURES / (audio_path.name + '.json')
        out.write_text(json.dumps(fixture, indent=2, ensure_ascii=False) + '\n', encoding='utf-8')
        print(f'gravado {out} via={via} texto={response.get("text", "")[:60]!r}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
