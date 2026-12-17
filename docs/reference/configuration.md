# Configuration Reference
Current `donkey.toml` reference for the SQLite-first runtime.

## Overview

Donkey reads a single TOML file, usually at `~/.config/donkey/donkey.toml`.
Secrets and tokens should live in `~/.config/donkey/donkey.env`.

Minimal recommended config:

```toml
[donkey]
home = "~/.donkey"
paddocks = "~/.donkey/paddocks"
log_level = "info"
log_file = "~/.donkey/donkey.log"
default_provider = "zai-coding"
default_model = "glm-4.7"

[sandbox]
mode = "oci"
runtime = "docker"
image = "alpine"
allow_host_fallback = false
allow_network = false
read_only_rootfs = true
```

## `[donkey]` - Core Settings

| Option | Type | Default | Description |
|--------|------|---------|-------------|
| `home` | string | `~/.donkey` | Base directory for Donkey state |
| `paddocks` | string | `~/.donkey/paddocks` | Per-user workspace directory |
| `log_level` | string | `info` | Logging level: `debug`, `info`, `warn`, `error` |
| `log_file` | string | empty | Log file path. Empty means stderr only |
| `default_provider` | string | empty | Instance-wide default provider before per-user preferences exist |
| `default_model` | string | empty | Instance-wide default model before per-user preferences exist |

Example:

```toml
[donkey]
home = "~/.donkey"
paddocks = "~/.donkey/paddocks"
log_level = "info"
log_file = "~/.donkey/donkey.log"
default_provider = "zai-coding"
default_model = "glm-4.7"
```

## `[sandbox]` - Shell Sandbox

Shell execution now uses a top-level `[sandbox]` section.

| Option | Type | Default | Description |
|--------|------|---------|-------------|
| `mode` | string | `oci` | Shell mode: `oci`, `none`, or `wasm` |
| `runtime` | string | `docker` | OCI runtime command, typically `docker` or `podman` |
| `image` | string | `alpine` | OCI image for shell execution |
| `allow_host_fallback` | bool | `false` | Allow fallback to host shell if the configured sandbox fails |
| `allow_network` | bool | `false` | Allow outbound network access inside the OCI sandbox |
| `read_only_rootfs` | bool | `true` | Run the OCI sandbox with a read-only root filesystem |

Recommended production config:

```toml
[sandbox]
mode = "oci"
runtime = "docker"
image = "alpine"
allow_host_fallback = false
allow_network = false
read_only_rootfs = true
```

Security notes:

- `mode = "none"` is rejected in production
- `allow_host_fallback = true` is dev-only
- `allow_network = true` is dev-only
- `read_only_rootfs = false` is dev-only
- startup validates the policy and aborts on invalid production settings

## `[github]` - Write Policy (E11.3)

What the `github` tool may write, per repository. Each write action
(`create_issue`, `comment`, `add_labels`, `close_issue`) is `allow` (runs),
`ask` (the person approves the exact text first) or `deny`. Without
`[github]`, every write asks. A repository's rule wins over `default`; `*`
covers a repository's every action. Writes go out with the token of the
person who asked (`/github token`), never the instance's.

```toml
[github]
default = "ask"

[github.repos."acme/site"]
comment = "allow"
add_labels = "allow"
close_issue = "deny"

[github.repos."acme/infra"]
"*" = "deny"
```

A policy that cannot be read is logged at startup, and every write then asks.

## Storage Model

### SQLite-first default

The normal build is SQLite-first. In that mode:

- MAGMA uses SQLite by default
- SQLite base and `sqlite-vec` are embedded in the binary
- the default database path is `~/.donkey/state/magma.sqlite`

You can override the path with `DONKEY_MAGMA_SQLITE_PATH`.

### PostgreSQL-backed MAGMA

If `DONKEY_PG_DSN` is set, Donkey can use PostgreSQL-backed MAGMA instead.
Keep this disabled unless you explicitly want the PostgreSQL runtime.

## Environment Variables

| Variable | Description |
|----------|-------------|
| `DONKEY_CONFIG` | Override config file path |
| `DONKEY_HOME` | Override `donkey.home` |
| `DONKEY_LOG_LEVEL` | Override `donkey.log_level` |
| `DONKEY_MAGMA_SQLITE_PATH` | Override SQLite MAGMA path |
| `DONKEY_PG_DSN` | Enable PostgreSQL-backed MAGMA runtime |
| `DONKEY_HTTP_PORT` | HTTP gateway port. Set to `0` to disable it |
| `DONKEY_DM_POLICY` | DM authorization: `open`, `pairing` or `allowlist` (default `open`) |
| `DONKEY_TELEGRAM_ALLOWED_GROUPS` | Comma-separated Telegram chat ids allowed to use the bot; empty allows every group |
| `DONKEY_STT_API_KEY` | Speech-to-text key; falls back to `OPENAI_API_KEY` |
| `DONKEY_STT_URL` | Transcription endpoint (default: OpenAI `/v1/audio/transcriptions`) |
| `DONKEY_STT_MODEL` | Transcription model (default: `whisper-1`) |
| `DONKEY_STT_MAX_MINUTES` | Inbound voice/audio longer than this (declared duration) is noted, not transcribed (default: 20) |
| `[media] reader` (TOML) | Multimodal reader `"<provider>/<model>"` that describes images, scanned pages and video frames into the turn (E18.4). Unset = reader off |
| `DONKEY_TTS_API_KEY` | Text-to-speech key; falls back to `OPENAI_API_KEY` |
| `DONKEY_TTS_URL` | Speech endpoint (default: OpenAI `/v1/audio/speech`) |
| `DONKEY_TTS_MODEL` | Speech model (default: `tts-1`) |
| `DONKEY_TTS_VOICE` | Default voice (default: `alloy`) |
| `DONKEY_ATTACHMENT_RETENTION_DAYS` | Remove files in each paddock's `attachments/` older than this many days, checked hourly. Unset or `0` keeps everything |
| `IRC_TLS_CA` | Extra CA file for the IRC connection, in addition to the system CAs (e.g. a self-hosted server's own CA). Unset keeps the current behaviour exactly |
| `DONKEY_COMPUTER_IMAGE` | Image for each person's persistent computer (E27.2; empty = throwaway sandbox per call, as before). With it, `bash` runs inside the person's own container so files and sessions persist between turns; requires `DONKEY_DISPATCH_SOCKET` |
| `DONKEY_COMPUTER_MAX_RUNNING` | Most computers running at once (default 4). At the limit the oldest **idle** computer yields its slot; a use with every computer busy waits |
| `DONKEY_BROWSER_IMAGE` | Browser image to run in its own container (E25.1; empty = browser subprocess inside the daemon, as before). The container receives no instance environment and publishes CDP on loopback only |
| `DONKEY_BROWSER_RUNTIME` | Container runtime for the browser (default `docker`) |
| `DONKEY_SCREEN_PORT` / `DONKEY_SCREEN_BIND` | Where the captcha/2FA screen server listens (E29.2; defaults `9312` on loopback, only with the browser on). The page is served only behind a one-use link (15 min, one session) minted by the `browser_screen` tool |
| `DONKEY_SCREEN_BASE_URL` | Public base URL put in the screen link (e.g. the operator's tunnel forwarding the screen port). Empty = the bind address above |
| `DONKEY_BROWSER_CHECKED_PROXY` | Set to `1` to route the browser's egress through the checked-address proxy even without a container image (with an image it is always on). Chromium/Edge honour it via `--proxy-server`; Lightpanda currently does not honour `--http-proxy` on navigation (the navigate result carries a warning) |
| `DONKEY_PROACTIVE_MODEL` | `provider/model` for the fluid proactivity decider (empty = the person's own route) |
| `DONKEY_PROACTIVE_COST_CAP_USD` | Daily fluid-proactivity spend cap per person in USD (default 0.05); closes the fluid window before any model call |
| `DONKEY_PROACTIVE_COST_PER_1M_USD` | Estimated decider cost per 1M tokens in USD (default 2.0) |
| `DONKEY_SESSION_RETENTION_DAYS` | Remove session transcripts in each paddock's `sessions/` older than this many days, checked hourly (the newest session of each person is never removed). Unset or `0` keeps everything; `ctl session prune` remains the manual path |
| `TELEGRAM_BOT_TOKEN` | Telegram channel token |
| `WHATSAPP_MODE` | `cloud` (default) or `gowa` for the default number (E30.1; see [WhatsApp via GOWA](../topics/channels.md#whatsapp-via-gowa)) |
| `WHATSAPP_GOWA_URL` / `WHATSAPP_GOWA_DEVICE_ID` | GOWA endpoint and device slot for the default number |
| `WHATSAPP_GOWA_BASIC_AUTH` / `WHATSAPP_GOWA_WEBHOOK_SECRET` | GOWA credentials — vault secrets, see [Secrets](../topics/secrets.md#whatsapp-via-gowa) |
| `WHATSAPP_ALLOW_GROUPS` | `1` admits GOWA group messages to turns; off by default (W5) |
| `DONKEY_OPERATOR_USER_ID` | User notified on another channel when the GOWA device falls (E31.3) |
| `DISCORD_BOT_TOKEN` | Discord channel token |
| `DONKEY_DISCORD_ALLOWED_CHANNELS` | Comma-separated Discord server or channel ids the bot serves (`*` = all). Other servers are ignored before any identity is created. DMs follow the DM policy. Empty serves every server |
| `DONKEY_DISCORD_REQUIRE_MENTION` | `1`/`true`/`yes`/`on`: in a server, answer only messages that mention the bot or reply to it. DMs are unaffected. Off by default |
| `ZAI_API_KEY` | ZAI generic provider key |
| `ZAI_CODING_API_KEY` | ZAI Coding provider key |
| `ZAI_ANTHROPIC_API_KEY` | ZAI Anthropic provider key |
| `OPENROUTER_API_KEY` | OpenRouter provider key |
| `OPENAI_API_KEY` | OpenAI provider key |
| `DEEPSEEK_API_KEY` | DeepSeek provider key |
| `ANTHROPIC_API_KEY` | Anthropic provider key |
| `GEMINI_API_KEY` | Gemini provider key |
| `MINIMAX_API_KEY` | MiniMax provider key |
| `MISTRAL_API_KEY` | Mistral AI provider key |
| `AWS_BEARER_TOKEN_BEDROCK` | AWS Bedrock API key (sent as a bearer) |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` | AWS Bedrock IAM credentials, signed with SigV4 (used when no Bedrock API key is set) |
| `AWS_REGION` / `AWS_DEFAULT_REGION` | Bedrock region (default `us-east-1`) |
| `BEDROCK_BASE_URL` | Override the Bedrock runtime endpoint |
| `MISTRAL_BASE_URL` | Override the Mistral endpoint (base URL; `/chat/completions` is appended) |
| `TAVILY_API_KEY` | Enables `web_search` via Tavily Search |

Example:

```bash
export DONKEY_CONFIG="$HOME/.config/donkey/donkey.toml"
export DONKEY_HTTP_PORT=0
export TELEGRAM_BOT_TOKEN=...
export ZAI_CODING_API_KEY=...
```

## OpenAI-Compatible API

When the HTTP gateway is enabled, it exposes two OpenAI-shaped endpoints on the
same port and Bearer auth:

| Endpoint | Method | Behavior |
|---|---|---|
| `/v1/models` | GET | Lists the configured model as `owned_by: donkey` |
| `/v1/chat/completions` | POST | Runs a real agent turn (tools, memory, session) and returns a `chat.completion`; `stream: true` returns SSE chunks |
| `/api/sessions`, `/api/providers` | GET | Dashboard read endpoints (Bearer): session detail and provider health |
| `/api/sessions/{userId}/task` | POST | Dashboard action: `{"action":"new"}` starts a fresh task for an existing session |
| `/dashboard` | GET | Public HTML shell for the status/logs page; the page asks for the Bearer token and keeps it in `sessionStorage` |

```bash
curl -s http://127.0.0.1:8080/v1/chat/completions \
  -H "Authorization: Bearer $DONKEY_HTTP_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"model":"donkey/default","messages":[{"role":"user","content":"oi"}]}'
```

This is the agent loop, not a provider proxy: the same tools, memory and
session a channel turn uses. `user` is the identity and must be present; the
`api:` namespace is applied automatically, and programmatic users never enter
channel onboarding. `model` is advisory and the instance routing decides the
provider. `stream: false` returns one `chat.completion`; `stream: true` returns
`text/event-stream` with `chat.completion.chunk` frames and `data: [DONE]`.

Errors follow the OpenAI shape: `400` parse/unsupported, `401` missing token,
`403` revoked or not allowed (before dispatch), `413` body over the cap, `429`
one turn per user or capacity, `502` redacted provider error, `503` wiring
missing, `504` turn deadline (`DONKEY_HTTP_AGENT_TIMEOUT_SEC`, default 120 s,
cap 600 s).

`GET /api/sessions` takes `limit` (default 50, max 200) and `offset`; invalid
values are clamped, never a 500. Without `DONKEY_HTTP_TOKEN`, every `/api/*`
route answers `401` (even on loopback); only `/`, `/health` and the
`/dashboard` shell stay open, and the `/v1/*` routes keep their local-only
behavior.

## Happy Path

`~/.config/donkey/donkey.toml`:

```toml
[donkey]
home = "~/.donkey"
paddocks = "~/.donkey/paddocks"
log_level = "info"
log_file = "~/.donkey/donkey.log"
default_provider = "zai-coding"
default_model = "glm-4.7"

[sandbox]
mode = "oci"
runtime = "docker"
image = "alpine"
allow_host_fallback = false
allow_network = false
read_only_rootfs = true
```

`~/.config/donkey/donkey.env`:

```bash
TELEGRAM_BOT_TOKEN=...
ZAI_CODING_API_KEY=...
TAVILY_API_KEY=...   # optional
```

Validation and startup:

```bash
./donkey doctor --config ~/.config/donkey/donkey.toml
./donkey start --config ~/.config/donkey/donkey.toml
```

## Related Docs

- [Quickstart](../quickstart.md)
- [Installation](../getting_started/installation.md)
- [Architecture](../ARCHITECTURE.md)
