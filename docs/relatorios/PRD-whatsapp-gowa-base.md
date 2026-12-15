# PRD WhatsApp via GOWA — linha de base (E30.0)

> Conferência em 14/12/2026, sobre o master pós-#377. Versão fixada do GOWA:
> **v9.10.0**, imagem `ghcr.io/aldinokemal/go-whatsapp-web-multidevice:v9.10.0`,
> digest `sha256:026f31c4d2e3fb448a7cc1abbb3319a7ddc25d51ed9136f2ea7ae0b03219a53c`.
>
> **Emenda do mantenedor (14/12/2026):** sem número pareado por ora — as
> fixtures de teste derivam dos exemplos oficiais da tag (abaixo), marcadas
> PROVISÓRIAS; a re-gravação de tráfego real é dívida rastreada.

## O que foi conferido

### 1. Spec oficial da tag (`docs/openapi.yaml`, 230 KB, 611 exemplos)

Baixada do repositório upstream na tag `v9.10.0`. Confere a seção 2 do PRD
com estes acréscimos/ajustes:

- **Devices são slots nomeados.** A API REST é por device: header
  `X-Device-Id: <slot_id>` (ou `device_id` na query/path) em toda chamada
  device-scoped, mais basic auth (`APP_BASIC_AUTH`). Criação/listagem em
  `GET|POST /devices` e `/devices/{device_id}/…` (login, login/code,
  logout, reconnect, status, webhook).
- **Envio**: `POST /send/message` (JSON: `phone` como JID
  `6289…@s.whatsapp.net`, `message`, `reply_message_id`), `/send/image`,
  `/send/file`, `/send/audio` (multipart: campo binário `audio` **ou**
  `audio_url`; `ptt: true` = nota de voz — exige ffmpeg no container para
  transcodificar), `/send/video`, `/send/sticker`, etc. Resposta 200
  `SendResponse`.
- **Pareamento por código**: `GET /app/login-with-code?phone=…` (default
  device) e `POST /devices/{device_id}/login/code?phone=…` (slot), resposta
  com o código a digitar no celular. QR em `GET /app/login`.
- **Mídia na entrada**: `GET /message/{message_id}/download?phone=<jid>`
  (header do device) baixa a mídia no servidor do GOWA e responde com
  `file_url` sob `/statics/…` + `filename`/`file_size`/`media_type`.
- **Status de device**: `GET /devices/{device_id}/status` e `/app/status`.

### 2. Webhooks oficiais (`docs/webhook-payload.md` da tag)

- Envelope `{event, device_id, session_id, payload}`; `device_id` é o JID do
  número do device; `session_id` é o slot (sempre presente em device events).
- Assinatura: `X-Hub-Signature-256: sha256=<hex>` — HMAC-SHA256 do corpo com
  `WHATSAPP_WEBHOOK_SECRET` (o default publicado antigo não é mais chave; sem
  segredo o GOWA gera um aleatório por processo e avisa no log).
- `payload` de mensagem: `id`, `chat_id` (JID; grupo termina `@g.us`),
  `from` (JID do remetente), `from_lid` (`<n>@lid` quando há), `from_name`,
  `timestamp`, `is_from_me`, `body` (texto ou legenda), mídia em
  `image`/`video`/`audio`/`document`/`sticker` — string (path local) com
  auto-download ligado, ou objeto `{path|caption}` / `{url|filename}` sem.
  Resposta a outra: `replied_to_id` + `quoted_body`. Encaminhada:
  `forwarding_score > 0` (campo de contexto). Interativa: `selection`
  (+ `interactive_reply`). Reação chega como evento separado
  `message.reaction`.
- Device events com a mesma assinatura: `device.logged_out`
  (`payload.code` 401/403/406 + `reason`), `device.temporary_ban`
  (101–106 + `expires_in_seconds`/`expires_at`) e
  `device.reachout_timelock`.

### 3. Container real sem parear (13–14/12/2026, nesta máquina)

- A imagem sobe; **recusa servir sem `APP_BASIC_AUTH` quando o host não é
  loopback** (fatal no log) — a config de exemplo deve sempre definir o basic
  auth e publicar a porta só no loopback (W3/W4).
- Com basic auth: `GET /` serve o dashboard; `GET /devices` lista
  (`results: null` sem devices); chamadas device-scoped sem device criado
  respondem `404 DEVICE_NOT_FOUND` no envelope `{code, message, results}` —
  o mesmo envelope de sucesso (`code: "SUCCESS"`).
- O pareamento (código/QR) exige o celular do número: **não executado**
  (emenda acima). A criação de device via API não foi exercitada até o fim
  (os endpoints `/devices/*` exigem o slot); o fluxo suportado pela spec é
  `POST /devices` + `POST /devices/{id}/login/code?phone=`.

## Divergências com a seção 2 do PRD

1. **Device id ≠ número.** O PRD tratava o device como o número; na prática o
   `X-Device-Id` é o **slot** criado via `POST /devices`, e o JID do número
   vem nos eventos (`device_id` JID) e no payload. W2 (modo por número) se
   implementa como: slot do GOWA ↔ entrada `[[bots]]` com `mode="gowa"` +
   `device_id` do slot; o número do slot é o telefone do device.
2. **Mídia**: com `WHATSAPP_AUTO_DOWNLOAD_MEDIA` ligado, o payload traz path
   do servidor (não baixável pelo daemon); desligado, traz URL `mmg.whatsapp.net`
   (que o daemon não deve buscar — egress conferido não conhece o host e a URL
   pode ter expiração). O caminho único suportado na implementação é o
   endpoint de download (`/message/{id}/download` → `file_url` local ao GOWA),
   buscado pelo daemon com basic auth, loopback (W4).
3. **Assinatura**: o formato é o mesmo do Cloud (`sha256=hex`), segredo
   próprio (`WHATSAPP_GOWA_WEBHOOK_SECRET`); sem segredo configurado no
   Donkey, o modo GOWA **não aceita webhook nenhum** (espelha a Cloud).

## Fixtures

`tests/fixtures/gowa/v9.10.0/` (provisórias, derivadas): extraídas de
`docs/webhook-payload.md` por `dev/gowa/extrair_fixtures.py` — texto, resposta,
grupo, imagem, áudio, documento, `is_from_me`, `device.logged_out`,
`device.temporary_ban`. Re-gravar de tráfego real quando houver número pareado.
