# Installation
How to install and configure Donkey with the current SQLite-first runtime.

## Requirements

### System Requirements

| Requirement | Minimum | Recommended |
|-------------|---------|-------------|
| Nim | 2.2 | 2.2+ |
| RAM | 512 MB | 1 GB |
| Disk | 1 GB | 5 GB |
| OS | Linux/macOS/Windows | Linux |

### Runtime Dependencies

| Dependency | Purpose | Install |
|------------|---------|---------|
| OCI runtime | Hardened shell sandbox | `docker` or `podman` |

SQLite base and `sqlite-vec` are embedded in the Donkey binary. You do not need
`libsqlite3-dev` or a separate vector extension.

## Installation Methods

### Method 1: Build from Source

```bash
git clone https://github.com/manelsen/donkey.git
cd donkey

# Standard build
nimble build

# Production build
nim c -d:release --mm:orc --warningAsError:on src/donkey.nim
```

### Method 2: Nimble

```bash
nimble install donkey
```

### Method 3: Pre-built Binary

Download a release artifact from GitHub and place the binary somewhere in your
`PATH`.

## Directory Layout

```text
~/.config/donkey/
├── donkey.toml
└── donkey.env

~/.donkey/
├── paddocks/
├── state/
└── donkey.log
```

## Configuration

The most ergonomic path is:

```bash
./donkey setup
```

That command now:

- writes `~/.config/donkey/donkey.toml`
- writes `~/.config/donkey/donkey.env`
- creates local state directories under `~/.donkey/`
- auto-selects a usable OCI runtime when available
- keeps the hardened sandbox defaults
- asks for the instance-wide default provider/model
- offers optional Tavily Search setup for `web_search`

If you prefer a manual setup, copy the example files:

```bash
mkdir -p ~/.config/donkey
mkdir -p ~/.donkey/paddocks
cp deploy/donkey.toml.example ~/.config/donkey/donkey.toml
cp deploy/donkey.env.example ~/.config/donkey/donkey.env
chmod 600 ~/.config/donkey/donkey.env
```

`deploy/donkey.toml.example`:

```toml
[donkey]
home = "~/.donkey"
paddocks = "~/.donkey/paddocks"
log_level = "info"
log_file = "~/.donkey/donkey.log"

[sandbox]
mode = "oci"
runtime = "docker"
image = "alpine"
allow_host_fallback = false
allow_network = false
read_only_rootfs = true
```

`deploy/donkey.env.example` starts like this:

```bash
TELEGRAM_BOT_TOKEN=YOUR_TELEGRAM_BOT_TOKEN
ZAI_CODING_API_KEY=YOUR_PROVIDER_KEY
TAVILY_API_KEY=YOUR_TAVILY_SEARCH_KEY   # optional, enables web_search
```

Fill in only the tokens and keys you actually use.

## Important Environment Variables

| Variable | Description | Default |
|----------|-------------|---------|
| `DONKEY_HOME` | Override home directory | `~/.donkey` |
| `DONKEY_CONFIG` | Override config path | `~/.config/donkey/donkey.toml` |
| `DONKEY_LOG_LEVEL` | Override log level | from config |
| `DONKEY_MAGMA_SQLITE_PATH` | Override SQLite MAGMA path | `~/.donkey/state/magma.sqlite` |
| `DONKEY_HTTP_PORT` | HTTP gateway port. `0` disables it | `8080` |

## Verification

```bash
./donkey --version
./donkey doctor
```

`doctor` verifies config parsing, storage wiring, sandbox policy, runtime
availability, the effective default provider/model, and optional credentials
such as `TAVILY_API_KEY` when you want the `web_search` tool to work.

## Running

### Daemon

```bash
./donkey start
```

Disable the HTTP gateway if you do not need it:

```bash
DONKEY_HTTP_PORT=0 ./donkey start
```

### Systemd User Service

```bash
./donkey service install
./donkey service start
```

## OCI Container

The supported container setup is the compose file at the root of the
repository:

```bash
docker compose up -d --build
```

Running on the host (the methods above) is still the recommended setup. Read
the two notes below before choosing the container.

### The state path is the same inside and outside

The compose file mounts `${HOME}/.donkey` at the same absolute path inside the
container and sets `DONKEY_HOME` to it. This is required, not cosmetic. The
sandboxed tools (`bash`, code execution) start sibling containers through the
host's runtime socket, and the host resolves the paths they bind-mount. A state
directory mounted at a different path inside the container makes the host mount
a directory that is not the paddock.

Donkey checks this when a session starts: it writes a value into the paddock
and reads it back from inside the sandbox. When the two do not match, the log
shows `bash sandbox mount mismatch` and the sandboxed tools refuse to run until
the paths agree.

If you write your own `docker run`, keep both sides equal:

```bash
docker run -d \
  --name donkey \
  -v "$HOME/.donkey:$HOME/.donkey" \
  -v /var/run/docker.sock:/var/run/docker.sock \
  -e DONKEY_HOME="$HOME/.donkey" \
  -p 8080:8080 \
  donkey
```

### The runtime socket is root on the host

The container needs `/var/run/docker.sock` to start the sandbox containers.
Whoever controls that socket can start a container that mounts the host's
filesystem, so a compromised Donkey process in this setup is root on the host.
The sandbox containers themselves do not receive the socket.

The process in the image runs as root, and the entrypoint takes ownership of
the state directory: files under `~/.donkey` become `root`-owned on the host.

To avoid both, run Donkey on the host as a dedicated user, with rootless Podman
as the sandbox runtime:

```toml
[sandbox]
mode = "oci"
runtime = "podman"
```

Rootless Podman has no privileged daemon: a sandbox container is a process of
the user that runs Donkey.

## Troubleshooting

### `nim` not found

Install Nim from https://nim-lang.org/install.html

### Sandbox runtime missing

Install `docker` or `podman`, then align `[sandbox].runtime` with what is
actually available.

### Config not found

Check `~/.config/donkey/donkey.toml` or pass `--config`.

### Permission denied

Fix permissions on config and env:

```bash
chmod 600 ~/.config/donkey/donkey.toml ~/.config/donkey/donkey.env
```

## Next Steps

- [Quickstart](../quickstart.md)
- [Configuration Reference](../reference/configuration.md)
- [Architecture](../ARCHITECTURE.md)
