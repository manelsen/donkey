# Secrets
The encrypted vault for API keys and tokens.

Store API keys and tokens as AES-256-GCM ciphertext in `{home}/.secrets/secrets.json` (`0600`); the key lives outside that directory at `{home}/.secret_key` (`0600`):
```bash
./donkey ctl secret set OPENROUTER_API_KEY        # reads one line from stdin, no echo
printf '%s' "$TAVILY_API_KEY" | ./donkey ctl secret set TAVILY_API_KEY
./donkey ctl secret list                          # names only, never values
./donkey ctl secret import-env                    # encrypt current donkey.env
./donkey ctl secret remove TAVILY_API_KEY
```
Never pass the secret as a command-line argument: it would be visible to `ps` and shell history. At daemon startup the vault decrypts entries into the environment only for variables that are not already set. After `import-env`, remove the imported lines from `donkey.env` (plaintext precedence) and restart. Back up `{home}/.secret_key` separately from `.secrets/`: copying `.secrets/` alone does not expose the values, but losing the key makes them unrecoverable. A full-home backup includes both files and must be protected as a secret. The vault protects data at rest, not against a process running as the same Unix user.

## WhatsApp via GOWA

The GOWA bridge credentials are instance secrets like any other — store them
in the vault (never in `donkey.toml`, never as CLI arguments):

- `WHATSAPP_GOWA_BASIC_AUTH` — `user:password` of the GOWA API (same value as
  the container's `APP_BASIC_AUTH`).
- `WHATSAPP_GOWA_WEBHOOK_SECRET` — HMAC secret the GOWA signs webhooks with
  (same value as the container's `WHATSAPP_WEBHOOK_SECRET`).

`WHATSAPP_GOWA_URL`, `WHATSAPP_GOWA_DEVICE_ID`, `WHATSAPP_MODE` and
`WHATSAPP_ALLOW_GROUPS` are configuration, not secrets. See
[channels](channels.md#whatsapp-via-gowa).

## From chat (personal vault)

In a direct message, a user can manage their own encrypted vault (`{home}/paddocks/<uuid>/.secrets/secrets.json`) without terminal access:

- `/secret` or `/secret list` — lists stored secret names only (never values).
- `/secret set <NAME> <VALUE>` — stores a secret (direct messages only; rejected in groups).
- `/secret remove <NAME>` — deletes a stored secret.
