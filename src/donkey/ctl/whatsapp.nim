## ctl/whatsapp.nim — `donkey ctl whatsapp pair|status` (E31.2/W6).
##
## Pairing asks the GOWA for a fresh code for the configured device slot and
## prints it for the operator to type on the phone; status reads the slot's
## connection flags. Both return the rendered text (dispatchCtl echoes it),
## like the schedule family.

import std/[base64, strutils]
import ../core/pipeops
import ../config/types
import ../config/environment
import ../domain/channels/gowa_pure
import ../adapters/http/std_http

proc gowaSettingsOf(cfg: DonkeyConfig): GowaConfig =
  GowaConfig(baseUrl: cfg.env.get("WHATSAPP_GOWA_URL"),
             basicAuth: cfg.env.get("WHATSAPP_GOWA_BASIC_AUTH"),
             webhookSecret: cfg.env.get("WHATSAPP_GOWA_WEBHOOK_SECRET"),
             deviceId: cfg.env.get("WHATSAPP_GOWA_DEVICE_ID"))

proc gowaHeaders(secret: string): seq[(string, string)] =
  @[("Authorization", "Basic " & encode(secret))]

proc phoneDigits(phone: string): string =
  ## Só os dígitos do número digitado pelo operador ("+55 11 99999-0011").
  for c in jidUser(phone.strip):
    if c in {'0'..'9'}: result.add c

proc ctlWhatsappPair*(cfg: DonkeyConfig; phone: string): Result[string, string] =
  ## `ctl whatsapp pair <telefone>`: pede um código novo ao GOWA para o slot
  ## configurado e o mostra para digitar no celular.
  let g = gowaSettingsOf(cfg)
  var missing: seq[string]
  if g.baseUrl.len == 0: missing.add "WHATSAPP_GOWA_URL"
  if g.basicAuth.len == 0: missing.add "WHATSAPP_GOWA_BASIC_AUTH"
  if g.deviceId.len == 0: missing.add "WHATSAPP_GOWA_DEVICE_ID"
  if missing.len > 0:
    return err("WhatsApp GOWA não configurado: falta " & missing.join(", "))
  let digits = phoneDigits(phone)
  if digits.len == 0:
    return err("telefone inválido: " & phone)
  let http = newStdHttpAdapter()
  let resp = ? http.post(g.baseUrl.strip(leading = false, trailing = true,
                                         chars = {'/'}) &
                         "/devices/" & g.deviceId & "/login/code?phone=" & digits,
                         "", gowaHeaders(g.basicAuth))
  if resp.status < 200 or resp.status >= 300:
    return err("GOWA HTTP " & $resp.status & ": " & resp.body)
  let code = ? parseGowaPairCode(resp.body)
  ok("Código de pareamento para " & jidUser(phone.strip) & " (slot " &
     g.deviceId & "): " & code & "\n" &
     "No celular: Configurações > Aparelhos conectados > Conectar aparelho > " &
     "Conectar com número de telefone — digite o código (vale poucos minutos).")

proc ctlWhatsappStatus*(cfg: DonkeyConfig): Result[string, string] =
  ## `ctl whatsapp status`: o slot está conectado e logado?
  let g = gowaSettingsOf(cfg)
  var missing: seq[string]
  if g.baseUrl.len == 0: missing.add "WHATSAPP_GOWA_URL"
  if g.basicAuth.len == 0: missing.add "WHATSAPP_GOWA_BASIC_AUTH"
  if g.deviceId.len == 0: missing.add "WHATSAPP_GOWA_DEVICE_ID"
  if missing.len > 0:
    return err("WhatsApp GOWA não configurado: falta " & missing.join(", "))
  let http = newStdHttpAdapter()
  var headers = gowaHeaders(g.basicAuth)
  headers.add ("X-Device-Id", g.deviceId)
  let resp = ? http.get(g.baseUrl.strip(leading = false, trailing = true,
                                        chars = {'/'}) &
                       "/devices/" & g.deviceId & "/status", headers)
  if resp.status < 200 or resp.status >= 300:
    return err("GOWA HTTP " & $resp.status & ": " & resp.body)
  let st = ? parseGowaDeviceStatus(resp.body)
  ok("WhatsApp GOWA (slot " & g.deviceId & "): " &
     (if st.connected: "connected" else: "disconnected") & ", " &
     (if st.loggedIn: "logged in" else: "logged out"))
