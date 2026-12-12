# PRD Mídia acessível — E17.0: linha de base canal × tipo

> Conferido em 12/12/2026 no `master` `1cc342b9`, por leitura dos parsers
> puros de cada canal (`domain/channels/`), dos adapters
> (`adapters/channel/`), da tabela de capacidades
> (`ports/channel_capability.nim`) e do pipeline central de anexos
> (`app/inbound_media.nim`). Pergunta desta etapa: para cada canal e cada
> tipo que ele entrega, **o que acontece hoje** quando a pessoa manda.

## O pipeline comum hoje

Quem baixa anexo salva em `{paddock}/attachments/` e anota o texto do
turno (o modelo lê o marcador, não o arquivo):

- **imagem com mime suportado** → a imagem acompanha a mensagem (data URL,
  para modelo com visão) e o marcador diz para usar `inspect_image` só
  para detalhe;
- **demais tipos** (e imagem de formato não suportado) → **marcador**:
  `[Anexo: attachments/<nome> (<mime>, <tamanho> bytes). Use fs_read ou
  text_read para ler o conteúdo.]`

O marcador atual **não** traz nome original além do caminho salvo, nem
duração, nem páginas — e **nada é lido antes do turno**: voz, áudio,
vídeo e documento viram marcador; transcrever/ler depende de o modelo
chamar a ferramenta certa no turno. É exatamente o buraco entre o
pipeline de hoje e M1/M2 da PRD.

Legenda: **imagem*** = salva e inline para modelo com visão;
**marcador** = salva no paddock + marcador no texto; **texto** = só o
corpo/legenda chega; **nada** = o tipo é descartado (não vira turno nem
nota); **n/e** = o canal não entrega esse tipo; **?** = não conferido
nesta passagem.

## Tabela canal × tipo

| Canal | Imagem | Voz/áudio | Vídeo | Documento | Figurinha | Localização | Contato | Enquete |
|---|---|---|---|---|---|---|---|---|
| Telegram | imagem* | voz: marcador; áudio: nada | nada | marcador | nada | nada | nada | nada |
| Discord | imagem* | marcador | marcador | marcador | nada | nada | nada | nada |
| Slack | nada | nada | nada | nada | nada | nada | nada | nada |
| WhatsApp (Cloud) | imagem* | marcador | marcador | marcador | marcador | nada | nada | nada |
| Microsoft Teams | imagem* | marcador | marcador | marcador | n/e | nada | nada | nada |
| Google Chat | imagem* | marcador | marcador | marcador | n/e | n/e | nada | nada |
| Mattermost | imagem* | marcador | marcador | marcador | n/e | nada | nada | nada |
| WeCom | nada | nada | nada | nada | nada | nada | nada | nada |
| WeChat | imagem* | marcador | marcador | marcador | ? | ? | ? | n/e |
| QQ (OneBot/oficial) | nada | nada | nada | nada | nada | nada | nada | n/e |
| Feishu | imagem* | marcador | marcador | marcador | marcador | nada | nada | nada |
| DingTalk | imagem* | marcador | marcador | marcador | n/e | nada | nada | nada |
| LINE | nada | nada | nada | nada | nada | nada | nada | n/e |
| Matrix | imagem* | marcador | marcador | marcador | ? | nada | nada | nada |
| Signal | nada | nada | nada | nada | nada | nada | nada | nada |
| IRC | texto | nada | nada | nada | n/e | n/e | n/e | n/e |
| SMS (MMS) | imagem* | marcador | marcador | marcador | n/e | n/e | n/e | n/e |
| E-mail | nada | nada | nada | nada | n/e | n/e | n/e | n/e |
| ntfy | nada | nada | nada | nada | n/e | n/e | n/e | n/e |
| SimpleX | nada | nada | nada | nada | nada | nada | nada | n/e |
| iMessage (BlueBubbles) | nada | nada | nada | nada | nada | nada | nada | n/e |
| CLI | nada | nada | nada | nada | n/e | n/e | n/e | n/e |

## Evidência por canal (resumo)

- **Telegram** (`telegram_pure.extractMediaFileId`): só `photo`,
  `document` e `voice` viram mídia. `audio`, `video`, `video_note`,
  `sticker`, `animation`, `location`, `contact`, `poll` não têm campo
  lido — sem legenda, a atualização é `tukUnknown` e **some**.
- **Discord** (`discord_pure`): o array `attachments` (qualquer tipo, até
  25 MB; acima disso é nomeado, não baixado) baixa. Stickers do Discord
  (`sticker_items`) e polls não são lidos.
- **Slack**: uploads saem (`files.getUploadURLExternal`), mas inbound de
  arquivo não é baixado (`downloadFile: false` na tabela de capacidades);
  a mensagem com arquivo chega como texto (o comentário, se houver).
- **WhatsApp** (`whatsapp_pure.parseMessage`): `image/audio/video/
  document/sticker` viram mídia; `location`, `contact`, `poll`,
  `reaction`, `order` caem em `wmkUnknown` e somem.
- **Teams** (`teams_pure.attachmentsOf`): anexos de arquivo/imagem com
  `contentUrl`/`downloadUrl` baixam (E9.4).
- **Google Chat** (`google_chat_pure.attachmentsOf`): anexos com
  `resourceName` baixam via `media.download`; arquivo do Drive idem.
- **Mattermost** (`mattermost_runtime`): `file_ids`/`metadata.files` — só o
  **primeiro arquivo que cabe** no limite é baixado para o turno; os demais
  (ou um grande demais) ficam de fora sem nota.
- **WeCom**: o runtime só entrega `msgType == "text"`; o resto é ignorado.
- **WeChat** (`wechat_pure`): `image/voice/video/file` por `MediaId`
  baixam (`downloadFile: true` corrigido na tabela em 26/11).
- **QQ**: o parser oficial declara que v1 não suporta mídia inbound; o
  adapter OneBot é centrado em texto/segmentos sem download de mídia
  conferido nesta passagem (**?** nos tipos de mídia do OneBot).
- **Feishu** (`feishu_pure`): `image/file/audio/video/sticker` com
  `file_key` baixam; card interativo não tem mídia para buscar.
- **DingTalk** (`dingtalk_pure`): `picture/audio/video/file` com
  `downloadCode` baixam.
- **LINE** (`line_policy`): evento não-texto é **descartado por desenho**
  (`ledDropNonText`: "sticker/image/…: no text to answer").
- **Matrix** (`matrix_pure`): `m.image/m.audio/m.video/m.file` com
  `mxc://` baixam.
- **Signal** (`signal_pure`): o parser já separa `smkAttachment`, mas o
  adapter não baixa (`downloadFile: false`, drift registrado na tabela
  em 26/11) — só a legenda, se houver, chega.
- **IRC**: texto; links são texto (o protocolo não carrega arquivo).
- **SMS** (`sms_pure`): MMS com `NumMedia`/URLs baixa qualquer mime.
- **E-mail** (`email_pure.hasAttachment`): anexo MIME "not currently
  parsed" — o corpo texto chega; anexo sozinho não.
- **ntfy / SimpleX / BlueBubbles / CLI**: parsers de texto; o que não é
  texto não é entregue ao turno (BlueBubbles conta anexos, não baixa).
  No SimpleX, itens que não são mensagem de texto para um contato não são
  convertidos.

## Onde o hoje fica contra M1/M2 (o que o E17 tem de fechar)

1. **Tipos que somem em silêncio** (nem nota): localização, contato e
   enquete em todos os canais conferidos; no Telegram também
   áudio/vídeo/figurinha/animation; no LINE, tudo que não é texto; no
   Signal e no Slack, os anexos que o parser vê mas ninguém baixa.
2. **Voz e áudio sem transcrição**: viram marcador; a transcrição só
   acontece se o modelo chamar a ferramenta no turno (M2 pede antes, e
   guardada na memória — M-I2).
3. **Marcador pobre**: mime + tamanho, sem duração (áudio/vídeo), sem
   páginas (PDF), sem nome original garantido — é o que o E17.1 define
   como `domain/media/inbound_pure`.
4. **Imagem sem visão** já tem nota honesta (formato não suportado, usar
   `fs_read`) — o padrão a estender para os demais tipos (M-I4).
5. **Precedente bom**: o Discord já nomeia o anexo grande demais em vez
   de baixá-lo em silêncio; e o Telegram agrupa álbum (`mediaGroupId`).
