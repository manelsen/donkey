## gowa_pure — pure rules of the WhatsApp GOWA mode (E30/W2): which mode a
## number runs in, the GOWA settings a device needs, and the JID shapes the
## GOWA webhook speaks (`<phone>@s.whatsapp.net`, `<group>@g.us`, `<id>@lid`).
## Envelope/message parsing lives below as the inbound side grows (E30.2).

import std/strutils
import ../../core/pipeops

type
  WaMode* = enum
    wamCloud  ## Meta Cloud API (default; WHATSAPP_MODE unset or "cloud")
    wamGowa   ## GOWA bridge (unofficial, opt-in per number)

  GowaConfig* = object
    baseUrl*:       string  ## WHATSAPP_GOWA_URL (loopback in W4 deployments)
    basicAuth*:     string  ## WHATSAPP_GOWA_BASIC_AUTH ("user:password")
    webhookSecret*: string  ## WHATSAPP_GOWA_WEBHOOK_SECRET (HMAC do webhook)
    deviceId*:      string  ## slot id no GOWA (header X-Device-Id); vazio = default do canário
    allowGroups*:   bool    ## WHATSAPP_ALLOW_GROUPS=1 (W5: desligado por padrão)

func parseWhatsAppMode*(raw: string): Result[WaMode, string] =
  ## `WHATSAPP_MODE` / `mode` de um bot: vazio e "cloud" são a Cloud API;
  ## "gowa" liga a ponte. Qualquer outro valor é erro nomeado.
  case raw.strip.toLowerAscii
  of "", "cloud": ok(wamCloud)
  of "gowa": ok(wamGowa)
  else: err("WhatsApp mode inválido: '" & raw.strip & "' (use cloud ou gowa)")

func isComplete*(cfg: GowaConfig): bool =
  ## O mínimo para um adapter GOWA funcionar: endpoint, credencial, segredo
  ## do webhook e o slot do device. Sem qualquer um, o modo não liga.
  cfg.baseUrl.strip.len > 0 and cfg.basicAuth.strip.len > 0 and
    cfg.webhookSecret.strip.len > 0 and cfg.deviceId.strip.len > 0

func settingsComplete*(cfg: GowaConfig): bool =
  ## As settings compartilhadas (sem o slot, que é por número/bot).
  cfg.baseUrl.strip.len > 0 and cfg.basicAuth.strip.len > 0 and
    cfg.webhookSecret.strip.len > 0

# ── JID helpers ────────────────────────────────────────────────────────────────

func jidUser*(jid: string): string =
  ## A parte do usuário de um JID ("5511" de "5511@s.whatsapp.net").
  let at = jid.strip.find('@')
  if at >= 0: jid[0 ..< at] else: jid.strip

func phoneJid*(phone: string): string =
  ## O JID de telefone de um número ("5511" ou "5511@s.whatsapp.net").
  let raw = phone.strip
  let user = jidUser(if raw.startsWith('+'): raw[1 .. ^1] else: raw)
  user & "@s.whatsapp.net"

func isGroupJid*(jid: string): bool =
  jid.strip.endsWith("@g.us")

func isLidJid*(jid: string): bool =
  jid.strip.endsWith("@lid")

func isPhoneJid*(jid: string): bool =
  jid.strip.endsWith("@s.whatsapp.net")
