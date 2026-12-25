## OpenCode affinity: a non-credential installation namespace, plus the
## persisted Donkey conversation identity. Standalone calls get an independent
## random identity. The namespace is published atomically on first use.

import std/[os, strutils, sysrand, tempfiles]
import nimcrypto/sha2
import ./durable_file
import ../../core/pipeops

const OpenCodeSessionFile* = "opencode-session"

proc randomId(): string {.gcsafe, raises: [].} =
  var bytes: array[16, byte]
  if not urandom(bytes): return ""
  result = "donkey-"
  for b in bytes:
    result.add b.toHex(2).toLowerAscii()

proc readNamespace(path: string): string {.gcsafe, raises: [].} =
  try: readFile(path).strip()
  except CatchableError: ""

proc readOrCreateNamespace(root: string): string {.gcsafe, raises: [].} =
  let path = root / OpenCodeSessionFile
  result = readNamespace(path)
  if result.len > 0: return
  let generated = randomId()
  if generated.len == 0: return ""
  try:
    createDir(root)
    # Write to a unique sibling and publish with a no-replace hard link.
    # Readers see the whole file; the loser adopts the winner's namespace.
    let (f, tmp) = createTempFile("opencode-session-", ".tmp", root)
    defer: removeQuietly(tmp)
    try:
      f.write(generated & "\n")
      let synced = syncFile(f, tmp)
      if synced.isErr: return ""
    finally:
      f.close()
    try:
      createHardlink(tmp, path)
      discard syncDir(root)
    except OSError:
      discard
    result = readNamespace(path)
  except CatchableError:
    result = ""

var namespaceCache {.threadvar.}: tuple[root, value: string]

proc installationNamespace(root, pinned: string): string {.gcsafe, raises: [].} =
  ## The loop resolves the namespace once per installation. Cache only
  ## successful reads/publications, scoped to this thread and the root.
  ## A failed first read/write is retryable, and an explicit pin wins.
  ## No unbounded per-conversation cache or shared mutable cross-thread state.
  if pinned.len > 0: return pinned
  if root.len == 0: return ""
  if namespaceCache.root == root and namespaceCache.value.len > 0:
    return namespaceCache.value
  result = readOrCreateNamespace(root)
  if result.len > 0:
    namespaceCache = (root: root, value: result)

proc opencodeSessionIdAt*(root, pinned, conversationId: string): string
                         {.gcsafe, raises: [].} =
  ## The gateway needs one stable value per conversation, not per machine.
  ## A namespace prevents collisions with other installations. Neither the
  ## API key nor the raw internal conversation ID goes on the wire.
  ## An empty conversationId is a standalone request: never pool those.
  if conversationId.len == 0: return randomId()
  let namespace = installationNamespace(root, pinned)
  if namespace.len == 0: return ""
  var ctx: sha256
  ctx.init()
  ctx.update($namespace.len & ":" & namespace & conversationId)
  let digest = ctx.finish()
  ctx.clear()
  result = "donkey-"
  for b in digest.data:
    result.add b.toHex(2).toLowerAscii()
